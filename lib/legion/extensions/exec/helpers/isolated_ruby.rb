# frozen_string_literal: true

require 'digest/sha2'
require 'English'
require 'rbconfig'
require 'tmpdir'
require 'etc'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Launches a one-shot candidate Ruby process under an OS-level seatbelt
        # policy. Only scratch, the entry file, the runtime and explicitly
        # supplied libraries are readable. Protected paths take precedence.
        # Only scratch is writable; networking and forking are denied.
        class IsolatedRuby
          RUBY = RbConfig.ruby
          SEATBELT = '/usr/bin/sandbox-exec'
          PROTECTED_PATHS_MAX = 32
          STDERR_LIMIT = 8192

          RUBY_PREFIX = File.realpath(RbConfig::CONFIG['prefix']).freeze

          # Canonical temp roots accepted as scratch parents (Dir.tmpdir follows
          # TMPDIR which callers may override; Etc.systmpdir is the OS default).
          CANONICAL_TMPDIRS = [Dir.tmpdir, Etc.systmpdir, '/tmp', '/private/tmp'].filter_map do |d|
            rp = File.realpath(d)
            rp if File.directory?(rp)
          rescue SystemCallError => e
            warn "operation=isolated_ruby reason=temporary_root_unavailable error=#{e.class}"
            nil
          end.uniq.freeze

          # dyld reads its shared cache from the mounted OS Cryptex, not only /usr/lib.
          SYSTEM_READ_PATHS = [
            '/usr/lib', '/System/Library', '/dev', '/private/var/db/timezone',
            '/System/Volumes/Preboot/Cryptexes/OS/usr/lib',
            '/System/Volumes/Preboot/Cryptexes/OS/System/Library',
            '/System/Cryptexes/OS/usr/lib', '/System/Cryptexes/OS/System/Library'
          ].select { |path| File.exist?(path) }.freeze

          # Requiring Ruby's resolver initializes its OS configuration even
          # with DNS bootstrap disabled. Grant this file, never its directory.
          SYSTEM_READ_FILES = ['/etc/resolv.conf'].filter_map do |path|
            File.realpath(path) if File.file?(path)
          end.freeze

          # Shared libraries from Ruby's configure-time dependencies (e.g. Homebrew openssl, gmp, libyaml).
          LIBRARY_DEPS = RbConfig::CONFIG.fetch('configure_args', '').scan(%r{-dir=(/[^\s']+)}).flatten.filter_map do |p|
            rp = File.realpath(p)
            rp if File.directory?(rp)
          rescue SystemCallError => e
            warn "operation=isolated_ruby reason=runtime_dependency_unavailable error=#{e.class}"
            nil
          end.uniq.freeze

          def self.available?
            File.file?(RUBY) && File.executable?(RUBY)
          end

          def self.sandbox_available?
            File.file?(SEATBELT) && File.executable?(SEATBELT)
          end

          def launch(dir:, entry:, input:, load_paths:, timeout:, output_bytes:, protected_paths: [])
            return { success: false, reason: :isolation_unavailable } unless self.class.available?
            return { success: false, reason: :isolation_unavailable } unless self.class.sandbox_available?

            scratch = canonical_path(dir)
            entry = canonical_path(entry)
            load_paths = canonical_paths(load_paths)
            denied_paths = canonical_paths(protected_paths) if protected_paths.is_a?(Array) && protected_paths.size <= PROTECTED_PATHS_MAX
            return { success: false, reason: :invalid_boundary } unless valid_boundary?(
              dir: scratch, entry: entry, input: input, load_paths: load_paths,
              timeout: timeout, output_bytes: output_bytes, protected_paths: denied_paths
            )

            profile = build_profile(scratch: scratch, entry: entry, libraries: load_paths, denied: denied_paths)
            stdin, stdout, stderr = nil
            pid = nil
            stdin, stdout, stderr, pid = spawn_child(dir: scratch, entry: entry, load_paths: load_paths,
                                                     timeout: timeout, profile: profile)
            stdin.write(input)
            stdin.close
            output = drain(stdout: stdout, stderr: stderr, pid: pid, timeout: timeout, output_bytes: output_bytes)
            status = wait_for(pid: pid, timeout: timeout)
            unless output[:success]
              warn "operation=isolated_ruby reason=#{output[:reason]} stderr=#{output[:stderr]}" if output[:stderr]
              return { success: false, reason: output[:reason] }
            end
            unless status&.success?
              warn "operation=isolated_ruby reason=child_failed exit_code=#{status&.exitstatus} signal=#{status&.termsig} stderr=#{output[:stderr]}"
              return { success: false, reason: :child_failed }
            end

            { success: true, boundary: :seatbelt, pid: pid, uid: ::Process.euid,
              profile_sha256: Digest::SHA256.hexdigest(profile),
              protected_paths: denied_paths, output: output[:output] }
          rescue IOError, SystemCallError => e
            warn "operation=isolated_ruby reason=isolation_failed error=#{e.class}"
            { success: false, reason: :isolation_failed }
          ensure
            [stdin, stdout, stderr].compact.each { |io| io.close unless io.closed? }
            stop(pid: pid) if pid && !status
          end

          private

          def valid_boundary?(dir:, entry:, input:, load_paths:, timeout:, output_bytes:, protected_paths:)
            valid_scratch?(dir) && entry && File.file?(entry) && valid_input?(input) &&
              valid_load_paths?(paths: load_paths, scratch: dir) && valid_timeout?(timeout) &&
              valid_output_limit?(output_bytes) && protected_paths
          end

          def canonical_path(path)
            return unless path.is_a?(String) && path.valid_encoding? && path.start_with?('/')
            return if path.match?(/[\x00-\x1f\x7f"\\]/) || File.absolute_path(path) != path
            return unless File.exist?(path) && !File.symlink?(path)

            resolved = File.realpath(path)
            return unless resolved == path || resolved == "/private#{path}"

            resolved
          end

          def canonical_paths(paths)
            return unless paths.is_a?(Array)

            paths.map { |path| canonical_path(path) || (return nil) }.uniq
          end

          def valid_scratch?(path)
            return false unless path
            return false unless CANONICAL_TMPDIRS.any? { |t| path.start_with?("#{t}/") }

            stat = File.stat(path)
            stat.directory? && stat.owned? && stat.mode.nobits?(0o077)
          end

          def valid_input?(input)
            input.is_a?(String) && input.bytesize <= 1_048_576
          end

          def valid_load_paths?(paths:, scratch:)
            return false unless paths

            # Gem require paths include native extension directories as well
            # as lib. Never widen a grant to its containing gem checkout.
            gem_paths = nil
            paths.all? do |path|
              next false unless File.directory?(path)
              next true if path == scratch || path.start_with?("#{scratch}/")
              next false if scratch.start_with?("#{path}/")
              next true if File.basename(path) == 'lib'
              next false unless defined?(Gem)

              gem_paths ||= Gem.loaded_specs.values.flat_map(&:full_require_paths)
              gem_paths.include?(path)
            end
          end

          def valid_timeout?(timeout)
            timeout.is_a?(Numeric) && timeout.positive? && timeout <= 30
          end

          def valid_output_limit?(limit)
            limit.is_a?(Integer) && limit.positive? && limit <= 1_048_576
          end

          def spawn_child(dir:, entry:, load_paths:, timeout:, profile:)
            stdin_read, stdin = IO.pipe
            stdout, stdout_write = IO.pipe
            stderr, stderr_write = IO.pipe
            env = { 'PATH' => '', 'HOME' => dir, 'TMPDIR' => dir, 'GEM_HOME' => '',
                    'GEM_PATH' => '', 'LEGION_DNS_BOOTSTRAP' => 'false' }
            argv = [SEATBELT, '-p', profile, RUBY, '--disable-gems', '-I',
                    load_paths.join(File::PATH_SEPARATOR), entry]
            pid = ::Process.spawn(env, *argv, chdir: dir, in: stdin_read, out: stdout_write,
                                  err: stderr_write, pgroup: true, unsetenv_others: true,
                                  close_others: true, rlimit_cpu: timeout.ceil,
                                  rlimit_fsize: 1_048_576)
            [stdin_read, stdout_write, stderr_write].each(&:close)
            [stdin, stdout, stderr, pid]
          rescue StandardError => e
            warn "operation=isolated_ruby reason=spawn_failed error=#{e.class}"
            [stdin_read, stdin, stdout, stdout_write, stderr, stderr_write].compact.each do |io|
              io.close unless io.closed?
            end
            raise
          end

          def drain(stdout:, stderr:, pid:, timeout:, output_bytes:)
            output = String.new(encoding: Encoding::BINARY)
            err_buf = String.new(encoding: Encoding::BINARY)
            streams = [stdout, stderr]
            deadline = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + timeout
            until streams.empty?
              remaining = deadline - ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
              return { success: false, reason: :timeout, stderr: err_buf.empty? ? nil : err_buf } unless remaining.positive?

              readable, = IO.select(streams, nil, nil, [remaining, 0.05].min)
              next unless readable

              readable.each do |io|
                data = io.read_nonblock(16_384, exception: false)
                if data == :wait_readable
                  next
                elsif data.nil?
                  streams.delete(io)
                  io.close
                elsif io.equal?(stdout)
                  output << data
                  return { success: false, reason: :output_limit, stderr: err_buf.empty? ? nil : err_buf } if output.bytesize > output_bytes
                elsif err_buf.bytesize < STDERR_LIMIT
                  err_buf << data.byteslice(0, STDERR_LIMIT - err_buf.bytesize)
                end
              end
            end
            { success: true, output: output, stderr: err_buf.empty? ? nil : err_buf }
          ensure
            stop(pid: pid) if $ERROR_INFO && pid
          end

          def wait_for(pid:, timeout:)
            deadline = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + timeout
            loop do
              waited, status = ::Process.waitpid2(pid, ::Process::WNOHANG)
              return status if waited
              return unless ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) < deadline

              sleep 0.01
            end
          rescue Errno::ECHILD => e
            warn "operation=isolated_ruby reason=wait_failed error=#{e.class}"
            nil
          end

          def stop(pid:)
            ::Process.kill('KILL', -pid)
          rescue Errno::ESRCH => e
            warn "operation=isolated_ruby reason=stop_race error=#{e.class}"
            nil
          ensure
            begin
              ::Process.waitpid(pid, ::Process::WNOHANG)
            rescue Errno::ECHILD => e
              warn "operation=isolated_ruby reason=reap_failed error=#{e.class}"
              nil
            end
          end

          def build_profile(scratch:, entry:, libraries:, denied:)
            lines = ['(version 1)', '(allow default)',
                     '(deny file-read* (subpath "/"))', '(allow file-read-metadata (subpath "/"))']
            # dyld-support.sb requires opening "/" as libignition's openat root.
            # This permits the directory itself, not any undeclared descendants.
            lines << '(allow file-read* (literal "/"))'
            # Grant only the candidate, its declared libraries and the runtime.
            # Metadata remains readable for Ruby's require and realpath.
            lines << %((allow file-read* (subpath "#{scratch}")))
            lines << %((allow file-read* (literal "#{entry}"))) unless entry.start_with?("#{scratch}/")
            lines << %((allow file-read* (subpath "#{RUBY_PREFIX}")))
            libraries.each do |lib|
              next if lib == scratch || lib.start_with?("#{scratch}/") || lib.start_with?("#{RUBY_PREFIX}/")

              lines << %((allow file-read* (subpath "#{lib}")))
            end
            SYSTEM_READ_PATHS.each { |sp| lines << %((allow file-read* (subpath "#{sp}"))) }
            SYSTEM_READ_FILES.each { |path| lines << %((allow file-read* (literal "#{path}"))) }
            LIBRARY_DEPS.each { |dp| lines << %((allow file-read* (subpath "#{dp}"))) }
            # Protected paths: highest priority, deny even inside an allowed location
            denied.each { |path| lines << %((deny file-read* (subpath "#{path}"))) }
            lines << %((allow file-write* (subpath "#{scratch}")))
            lines << '(deny file-write*)'
            lines << '(deny network*)'
            lines << '(deny process-fork)'
            lines.join("\n")
          end
        end
      end
    end
  end
end
