# frozen_string_literal: true

require 'digest/sha2'
require 'English'
require 'rbconfig'
require 'tmpdir'
require 'etc'
require 'securerandom'
require 'legion/logging'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Launches a one-shot candidate Ruby process under an OS-level seatbelt
        # policy. Only scratch, the entry file, the runtime and explicitly
        # supplied libraries are readable. Protected paths take precedence.
        # Only scratch is writable; networking and forking are denied.
        class IsolatedProcess
          include Legion::Logging::Helper
          extend Legion::Logging::Helper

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
            handle_exception(e, level: :warn, operation: :isolated_temporary_root)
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
            handle_exception(e, level: :warn, operation: :isolated_runtime_dependency)
            nil
          end.uniq.freeze

          def self.available?
            File.file?(RUBY) && File.executable?(RUBY)
          end

          def self.sandbox_available?
            File.file?(SEATBELT) && File.executable?(SEATBELT)
          end

          # The published supervisor contract names each independent boundary input.
          def launch(dir:, entry:, input:, load_paths:, timeout:, output_bytes:, # rubocop:disable Metrics/ParameterLists
                     protected_paths: [], source_dir: nil, runtime: nil, cancellation: nil, **)
            return { success: false, reason: :isolation_unavailable } unless self.class.available? && self.class.sandbox_available?

            boundary = prepare_boundary(dir: dir, entry: entry, input: input, load_paths: load_paths,
                                        limits: { timeout: timeout, output_bytes: output_bytes },
                                        protected_paths: protected_paths, source_dir: source_dir)
            return { success: false, reason: :invalid_boundary } unless boundary
            return { success: false, reason: :runtime_unavailable } if (source_dir || runtime) && !valid_runtime?(runtime: runtime)
            return { success: false, reason: :cancelled } if cancellation&.call

            profile = build_profile(scratch: boundary[:scratch], entry: boundary[:entry], libraries: boundary[:libraries],
                                    denied: boundary[:denied], source_dir: boundary[:source_dir], runtime: runtime)
            execute(boundary: boundary, profile: profile, runtime: runtime, input: input,
                    timeout: timeout, output_bytes: output_bytes, cancellation: cancellation)
          end

          def prepare_boundary(dir:, entry:, input:, load_paths:, limits:, protected_paths:, source_dir:, **)
            scratch = canonical_path(dir)
            entry = canonical_path(entry)
            libraries = canonical_paths(load_paths)
            denied = canonical_paths(protected_paths) if protected_paths.is_a?(Array) && protected_paths.size <= PROTECTED_PATHS_MAX
            limits = limits.merge(input_limit: source_dir ? 8_388_608 : 1_048_576)
            return unless valid_boundary?(dir: scratch, entry: entry, input: input, load_paths: libraries,
                                          protected_paths: denied, limits: limits)

            if source_dir
              source_dir = canonical_path(source_dir)
              return unless source_dir&.start_with?("#{scratch}/")
            end
            { scratch: scratch, entry: entry, libraries: libraries, denied: denied, source_dir: source_dir }
          end

          def execute(boundary:, profile:, runtime:, input:, timeout:, output_bytes:, cancellation:, **)
            started_at = monotonic
            deadline = started_at + timeout
            stdin, stdout, stderr, pid = spawn_child(dir: boundary[:scratch], entry: boundary[:entry], load_paths: boundary[:libraries],
                                                     timeout: timeout, profile: profile, runtime: runtime)
            execution = execution_record(pid: pid, runtime: runtime, profile: profile, timeout: timeout, output_bytes: output_bytes)
            output = drain(stdin: stdin, input: input, stdout: stdout, stderr: stderr, deadline: deadline,
                           output_bytes: output_bytes, cancellation: cancellation)
            status = wait_for(pid: pid, deadline: deadline) if output[:success]
            output = output.merge(success: false, reason: :timeout) if output[:success] && !status
            status ||= stop(pid: pid)
            execution.merge!(terminal: !status.nil?, exit_code: status&.exitstatus, signal: status&.termsig,
                             elapsed_seconds: monotonic - started_at, stdout_base64: [output[:output].to_s].pack('m0'),
                             stderr_base64: [output[:stderr].to_s].pack('m0'))
            reason = output[:success] ? (:child_failed unless status&.success?) : output[:reason]
            if reason
              log.warn "operation=isolated_process reason=#{reason} stderr=#{output[:stderr].to_s.scrub}"
              failure = { success: false, reason: reason }
              failure[:execution] = execution if boundary[:source_dir]
              return failure
            end
            { success: true, boundary: :seatbelt, pid: pid, uid: ::Process.euid, profile_sha256: Digest::SHA256.hexdigest(profile),
              protected_paths: boundary[:denied], output: output[:output], execution: execution }
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :isolated_process)
            { success: false, reason: :isolation_failed, execution: execution }
          ensure
            cleanup_process(pid: pid, status: status, execution: execution)
            [stdin, stdout, stderr].compact.each { |io| io.close unless io.closed? }
          end

          def cleanup_process(pid:, status:, execution:, **)
            return unless pid && !status

            stopped = stop(pid: pid)
            return unless execution && stopped

            execution.merge!(terminal: true, exit_code: stopped.exitstatus, signal: stopped.termsig)
          rescue IOError, SystemCallError => e
            # Preserve the known start and unknown terminal state for reconciliation.
            handle_exception(e, level: :warn, operation: :isolated_process_cleanup)
          end

          def execution_record(pid:, runtime:, profile:, timeout:, output_bytes:, **)
            { start_id: SecureRandom.uuid, pid: pid, uid: ::Process.euid,
              runtime: runtime, boundary: :seatbelt, profile_sha256: Digest::SHA256.hexdigest(profile),
              started: true, terminal: false, exit_code: nil, signal: nil, elapsed_seconds: nil,
              limits: { timeout_seconds: timeout, output_bytes: output_bytes, stderr_bytes: STDERR_LIMIT,
                        cpu_seconds: timeout.ceil, file_bytes: 1_048_576 } }
          end

          def valid_boundary?(dir:, entry:, input:, load_paths:, protected_paths:, limits:, **)
            valid_scratch?(dir) && entry && File.file?(entry) && valid_input?(input, limit: limits[:input_limit]) &&
              valid_load_paths?(paths: load_paths, scratch: dir) && valid_timeout?(limits[:timeout]) &&
              valid_output_limit?(limits[:output_bytes]) && protected_paths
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

          def valid_input?(input, limit:, **)
            input.is_a?(String) && input.bytesize <= limit
          end

          def valid_load_paths?(paths:, scratch:, **)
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

          def spawn_child(dir:, entry:, load_paths:, timeout:, profile:, runtime:, **)
            stdin_read, stdin = IO.pipe
            stdout, stdout_write = IO.pipe
            stderr, stderr_write = IO.pipe
            env = { 'PATH' => '', 'HOME' => dir, 'TMPDIR' => dir, 'GEM_HOME' => '',
                    'GEM_PATH' => '', 'LEGION_DNS_BOOTSTRAP' => 'false' }
            argv = if runtime && runtime[:adapter] == 'python'
                     [SEATBELT, '-p', profile, runtime[:executable], '-I', '-S', '-B', entry]
                   else
                     [SEATBELT, '-p', profile, runtime ? runtime[:executable] : RUBY, '--disable-gems', '-I',
                      load_paths.join(File::PATH_SEPARATOR), entry]
                   end
            pid = ::Process.spawn(env, *argv, chdir: dir, in: stdin_read, out: stdout_write,
                                  err: stderr_write, pgroup: true, unsetenv_others: true,
                                  close_others: true, rlimit_cpu: timeout.ceil,
                                  rlimit_fsize: 1_048_576)
            [stdin_read, stdout_write, stderr_write].each(&:close)
            [stdin, stdout, stderr, pid]
          rescue StandardError => e
            handle_exception(e, level: :warn, operation: :isolated_process_spawn)
            [stdin_read, stdin, stdout, stdout_write, stderr, stderr_write].compact.each do |io|
              io.close unless io.closed?
            end
            raise
          end

          def drain(stdin:, input:, stdout:, stderr:, deadline:, output_bytes:, cancellation:, **)
            buffers = { stdout => String.new(encoding: Encoding::BINARY), stderr => String.new(encoding: Encoding::BINARY) }
            streams = [stdout, stderr]
            offset = 0
            until streams.empty? && stdin.closed?
              return { success: false, reason: :cancelled, output: buffers[stdout], stderr: buffers[stderr] } if cancellation&.call

              remaining = deadline - monotonic
              return { success: false, reason: :timeout, output: buffers[stdout], stderr: buffers[stderr] } unless remaining.positive?

              readable, writable = IO.select(streams, stdin.closed? ? [] : [stdin], nil, [remaining, 0.05].min)
              offset = write_input(stdin: stdin, input: input, offset: offset) if writable&.include?(stdin)
              Array(readable).each do |io|
                limit = io.equal?(stdout) ? output_bytes : STDERR_LIMIT
                unless read_stream(io: io, streams: streams, buffer: buffers[io],
                                   limit: limit)
                  return { success: false, reason: :output_limit, output: buffers[stdout],
stderr: buffers[stderr] }
                end
              end
            end
            { success: true, output: buffers[stdout], stderr: buffers[stderr] }
          end

          def write_input(stdin:, input:, offset:, **)
            written = stdin.write_nonblock(input.byteslice(offset, 16_384), exception: false)
            offset += written if written.is_a?(Integer)
            stdin.close if offset == input.bytesize
            offset
          rescue Errno::EPIPE => e
            handle_exception(e, level: :warn, operation: :isolated_process_stdin)
            stdin.close
            offset
          end

          def read_stream(io:, streams:, buffer:, limit:, **)
            data = io.read_nonblock(16_384, exception: false)
            return true if data == :wait_readable

            if data.nil?
              streams.delete(io)
              io.close
              return true
            end
            available = limit - buffer.bytesize
            buffer << data.byteslice(0, available)
            data.bytesize <= available
          end

          def wait_for(pid:, deadline:, **)
            while monotonic < deadline
              waited, status = ::Process.waitpid2(pid, ::Process::WNOHANG)
              return status if waited
              return unless ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) < deadline

              sleep 0.01
            end
          rescue Errno::ECHILD => e
            handle_exception(e, level: :warn, operation: :isolated_process_wait)
            nil
          end

          def stop(pid:, **)
            waited, status = ::Process.waitpid2(pid, ::Process::WNOHANG)
            return status if waited

            ::Process.kill('KILL', -pid)
            _, status = ::Process.waitpid2(pid)
            status
          rescue Errno::EPERM => e
            # macOS can report EPERM while an owned process is becoming a corpse.
            # Reconcile it by waitpid; never claim termination without reaping.
            status = wait_for(pid: pid, deadline: monotonic + 1)
            raise e unless status

            handle_exception(e, level: :warn, operation: :isolated_process_stop)
            status
          rescue Errno::ESRCH => e
            handle_exception(e, level: :warn, operation: :isolated_process_stop)
            wait_for(pid: pid, deadline: monotonic + 1)
          rescue Errno::ECHILD => e
            handle_exception(e, level: :warn, operation: :isolated_process_stop)
            nil
          end

          def monotonic
            ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
          end

          def valid_runtime?(runtime:, **)
            return false unless runtime.is_a?(Hash) && runtime.keys.sort == %i[adapter executable executable_sha256 read_roots version]
            return false unless %w[ruby python].include?(runtime[:adapter]) && runtime[:version].is_a?(String)
            return false unless canonical_path(runtime[:executable]) == runtime[:executable] && File.executable?(runtime[:executable])

            return false unless valid_executable?(runtime: runtime)

            roots = canonical_paths(runtime[:read_roots])
            roots && !roots.empty? && roots == runtime[:read_roots].sort && roots.all? { |path| runtime_root?(path: path) }
          end

          def valid_executable?(runtime:, **)
            stat = File.stat(runtime[:executable])
            stat.file? && !stat.setuid? && !stat.setgid? && stat.mode.nobits?(0o022) &&
              Digest::SHA256.file(runtime[:executable]).hexdigest == runtime[:executable_sha256]
          end

          def runtime_root?(path:, **)
            return false if ['/', '/Users', '/usr', '/opt', '/private', '/Library', '/Applications', Dir.home].include?(path)

            (File.directory?(path) || File.file?(path)) && File.stat(path).mode.nobits?(0o022)
          end

          def append_runtime_profile(lines:, runtime:, **)
            unless runtime
              lines << %((allow file-read* (subpath "#{RUBY_PREFIX}")))
              return
            end
            lines << %((allow file-read* (literal "#{runtime[:executable]}")))
            runtime[:read_roots].each do |path|
              kind = File.file?(path) ? 'literal' : 'subpath'
              lines << %((allow file-read* (#{kind} "#{path}")))
            end
            return unless runtime[:adapter] == 'python'

            version = runtime[:version].split('.').first(2).join('.')
            runtime[:read_roots].each do |path|
              ["#{path}/site-packages", "#{path}/dist-packages", "#{path}/lib/python#{version}/site-packages"].each do |site|
                lines << %((deny file-read* (subpath "#{site}")))
              end
            end
          end

          def build_profile(scratch:, entry:, libraries:, denied:, source_dir:, runtime:, **)
            lines = ['(version 1)', '(allow default)',
                     '(deny file-read* (subpath "/"))', '(allow file-read-metadata (subpath "/"))']
            # dyld-support.sb requires opening "/" as libignition's openat root.
            # This permits the directory itself, not any undeclared descendants.
            lines << '(allow file-read* (literal "/"))'
            # Grant only the candidate, its declared libraries and the runtime.
            # Metadata remains readable for Ruby's require and realpath.
            lines << %((allow file-read* (subpath "#{source_dir || scratch}")))
            lines << %((allow file-read* (literal "#{entry}"))) unless entry.start_with?("#{scratch}/")
            append_runtime_profile(lines: lines, runtime: runtime)
            libraries.each do |lib|
              next if lib == scratch || lib.start_with?("#{scratch}/")

              lines << %((allow file-read* (subpath "#{lib}")))
            end
            SYSTEM_READ_PATHS.each { |sp| lines << %((allow file-read* (subpath "#{sp}"))) }
            SYSTEM_READ_FILES.each { |path| lines << %((allow file-read* (literal "#{path}"))) }
            LIBRARY_DEPS.each { |dp| lines << %((allow file-read* (subpath "#{dp}"))) } unless runtime
            # Protected paths: highest priority, deny even inside an allowed location
            denied.each { |path| lines << %((deny file-read* (subpath "#{path}"))) }
            lines << %((allow file-write* (subpath "#{scratch}"))) unless source_dir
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
