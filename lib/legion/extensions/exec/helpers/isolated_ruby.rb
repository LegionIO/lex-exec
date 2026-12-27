# frozen_string_literal: true

require 'digest/sha2'
require 'English'
require 'rbconfig'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Launches a one-shot candidate Ruby process under an OS-level seatbelt
        # policy. The process boundary alone does not establish isolation: the
        # policy additionally denies reads of every protected path, confines
        # writes to the candidate's scratch directory, and denies network and
        # process-fork operations.
        class IsolatedRuby
          RUBY = RbConfig.ruby
          SEATBELT = '/usr/bin/sandbox-exec'
          PROTECTED_PATHS_MAX = 32

          def self.available?
            File.file?(RUBY) && File.executable?(RUBY)
          end

          def self.sandbox_available?
            File.file?(SEATBELT) && File.executable?(SEATBELT)
          end

          def launch(dir:, entry:, input:, load_paths:, timeout:, output_bytes:, protected_paths: [])
            return { success: false, reason: :isolation_unavailable } unless self.class.available?
            return { success: false, reason: :isolation_unavailable } unless self.class.sandbox_available?
            return { success: false, reason: :invalid_boundary } unless valid_boundary?(
              dir: dir, entry: entry, input: input, load_paths: load_paths,
              timeout: timeout, output_bytes: output_bytes, protected_paths: protected_paths
            )

            denied_paths = canonical_protected_paths(protected_paths)
            profile = build_profile(scratch: File.realpath(dir), denied: denied_paths)
            stdin, stdout, stderr = nil
            pid = nil
            stdin, stdout, stderr, pid = spawn_child(dir: dir, entry: entry, load_paths: load_paths,
                                                     timeout: timeout, profile: profile)
            stdin.write(input)
            stdin.close
            output = drain(stdout: stdout, stderr: stderr, pid: pid, timeout: timeout, output_bytes: output_bytes)
            status = wait_for(pid: pid, timeout: timeout)
            return { success: false, reason: output[:reason] } unless output[:success]
            return { success: false, reason: :child_failed } unless status&.success?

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
            valid_directory?(dir) && valid_entry?(entry) && valid_input?(input) &&
              valid_load_paths?(load_paths) && valid_timeout?(timeout) &&
              valid_output_limit?(output_bytes) && valid_protected_paths?(protected_paths)
          end

          def valid_directory?(path)
            path.is_a?(String) && File.directory?(path) && !File.symlink?(path)
          end

          def valid_entry?(path)
            path.is_a?(String) && File.file?(path) && !File.symlink?(path)
          end

          def valid_input?(input)
            input.is_a?(String) && input.bytesize <= 1_048_576
          end

          def valid_load_paths?(paths)
            paths.is_a?(Array) && paths.all? { |path| valid_directory?(path) }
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
            streams = [stdout, stderr]
            deadline = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + timeout
            until streams.empty?
              remaining = deadline - ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
              return { success: false, reason: :timeout } unless remaining.positive?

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
                  return { success: false, reason: :output_limit } if output.bytesize > output_bytes
                end
              end
            end
            { success: true, output: output }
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

          def valid_protected_paths?(paths)
            paths.is_a?(Array) && paths.size <= PROTECTED_PATHS_MAX &&
              paths.all? do |path|
                path.is_a?(String) && !path.include?("\0") &&
                  !path.match?(/[\\"]/) && File.exist?(path) && !File.symlink?(path)
              end
          end

          def canonical_protected_paths(paths)
            paths.map { |path| File.realpath(path) }.uniq
          end

          def build_profile(scratch:, denied:)
            lines = ['(version 1)', '(allow default)']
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
