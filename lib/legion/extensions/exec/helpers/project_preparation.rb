# frozen_string_literal: true

require 'digest/sha2'
require 'rbconfig'
require 'rubygems'
require 'tmpdir'
require 'legion/logging'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Resolve an approved local project's bundle without fetching packages.
        # The strict verifier consumes the resulting frozen Gemfile.lock later.
        class ProjectPreparation
          include Legion::Logging::Helper
          include Legion::Settings::Helper

          def initialize(path:, **)
            @path = path
          end

          def call(**)
            return failure(error: :invalid_project) unless @path.is_a?(String) && !@path.strip.empty? && !@path.include?("\0")
            return failure(error: :invalid_project) if File.symlink?(@path)

            @path = File.realpath(@path)
            gemfile = File.join(@path, 'Gemfile')
            lockfile = File.join(@path, 'Gemfile.lock')
            return failure(error: :invalid_project) unless File.directory?(@path) && regular_file?(path: gemfile)

            seconds = settings[:verification][:timeout_seconds]
            return failure(error: :invalid_timeout) unless seconds.is_a?(Integer) && seconds.positive?

            @deadline = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + seconds
            gemfile_sha256 = Digest::SHA256.file(gemfile).hexdigest
            prior_lock_sha256 = lock_sha256(path: lockfile)
            return failure(error: :invalid_lockfile) if prior_lock_sha256 == :invalid

            begin
              Dir.mktmpdir('lex-exec-bundle-') do |bundle_home|
                @bundle_home = bundle_home
                prepare(gemfile: gemfile, lockfile: lockfile, gemfile_sha256: gemfile_sha256, prior_lock_sha256: prior_lock_sha256)
              end
            ensure
              @bundle_home = nil
            end
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :prepare_local_project_bundle)
            failure(error: :preparation_unavailable)
          end

          def prepare(gemfile:, lockfile:, gemfile_sha256:, prior_lock_sha256:, **)
            checks = {}
            created_lock = prior_lock_sha256.nil?
            if created_lock
              timeout = remaining_timeout
              return failure(error: :timeout, checks: checks) unless timeout

              lock = execute(command: 'bundle lock --local', gemfile: gemfile, frozen: false, lockfile_checksums: false, timeout: timeout)
              checks[:lock] = check_result(result: lock)
              return failure(error: :lock_failed, checks: checks) unless command_succeeded?(result: lock)
              return failure(error: :gemfile_changed, checks: checks) unless Digest::SHA256.file(gemfile).hexdigest == gemfile_sha256
            else
              checks[:lock] = { success: true, reused: true }
            end

            return failure(error: :invalid_lockfile, checks: checks) unless regular_lockfile?(path: lockfile)

            lock_sha256 = Digest::SHA256.file(lockfile).hexdigest
            return failure(error: :lock_changed, checks: checks) if !created_lock && lock_sha256 != prior_lock_sha256

            timeout = remaining_timeout
            return failure(error: :timeout, checks: checks) unless timeout

            check = execute(command: 'bundle check', gemfile: gemfile, frozen: true, timeout: timeout)
            checks[:dependencies] = check_result(result: check)
            return failure(error: :dependencies_missing, checks: checks) unless command_succeeded?(result: check)
            return failure(error: :gemfile_changed, checks: checks) unless Digest::SHA256.file(gemfile).hexdigest == gemfile_sha256
            return failure(error: :lock_changed, checks: checks) unless Digest::SHA256.file(lockfile).hexdigest == lock_sha256

            { success: true, path: @path, gemfile_sha256: gemfile_sha256, lock_sha256: lock_sha256,
              created_lock: created_lock, checks: checks }
          end

          def execute(command:, gemfile:, frozen:, timeout:, lockfile_checksums: nil, **)
            Legion::Extensions::Exec::Runners::Shell.execute(
              command: command,
              cwd:     @path,
              env:     environment(gemfile: gemfile, frozen: frozen, lockfile_checksums: lockfile_checksums),
              timeout: timeout
            )
          end

          def environment(gemfile:, frozen:, lockfile_checksums:, **)
            inherited = ENV.keys.to_h { |name| [name, nil] }
            inherited.merge(
              'PATH'                         => [File.dirname(RbConfig.ruby), '/usr/bin', '/bin'].join(File::PATH_SEPARATOR),
              'HOME'                         => @bundle_home,
              'TMPDIR'                       => @bundle_home,
              'GEM_HOME'                     => Gem.dir,
              'GEM_PATH'                     => Gem.path.join(File::PATH_SEPARATOR),
              'BUNDLE_GEMFILE'               => gemfile,
              'BUNDLE_APP_CONFIG'            => @bundle_home,
              'BUNDLE_USER_CONFIG'           => File.join(@bundle_home, 'user-config'),
              'BUNDLE_PATH'                  => nil,
              'BUNDLE_BIN_PATH'              => nil,
              'BUNDLE_LOCKFILE_CHECKSUMS'    => lockfile_checksums&.to_s,
              'BUNDLE_USER_HOME'             => nil,
              'BUNDLE_WITH'                  => nil,
              'BUNDLE_WITHOUT'               => nil,
              'BUNDLE_DEPLOYMENT'            => nil,
              'BUNDLE_FROZEN'                => frozen.to_s,
              'BUNDLE_AUTO_INSTALL'          => 'false',
              'BUNDLE_DISABLE_VERSION_CHECK' => 'true',
              'LEGION_DNS_BOOTSTRAP'         => 'false'
            )
          end

          def remaining_timeout
            milliseconds = ((@deadline - ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)) * 1000).floor
            milliseconds if milliseconds.positive?
          end

          def regular_file?(path:, **)
            return false unless File.exist?(path) || File.symlink?(path)

            stat = File.lstat(path)
            stat.file? && !stat.symlink?
          end

          def regular_lockfile?(path:, **)
            return false unless File.exist?(path) || File.symlink?(path)

            stat = File.lstat(path)
            stat.file? && !stat.symlink? && stat.nlink == 1
          end

          def lock_sha256(path:, **)
            return nil unless File.exist?(path) || File.symlink?(path)
            return :invalid unless regular_lockfile?(path: path)

            Digest::SHA256.file(path).hexdigest
          end

          def command_succeeded?(result:, **)
            result.is_a?(Hash) && result[:success] == true && result[:exit_code].is_a?(Integer) && result[:exit_code].zero? &&
              result[:truncated] != true
          end

          def check_result(result:, **)
            return { success: false, error: :unavailable } unless result.is_a?(Hash)

            { success: result[:success] == true && result[:exit_code].is_a?(Integer) && result[:exit_code].zero? && result[:truncated] != true,
              exit_code: result[:exit_code], truncated: result[:truncated] == true, error: result[:error] }
          end

          def failure(error:, checks: {}, **)
            { success: false, error: error, path: @path, checks: checks }
          end
        end
      end
    end
  end
end
