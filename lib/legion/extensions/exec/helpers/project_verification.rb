# frozen_string_literal: true

require 'fileutils'
require 'rbconfig'
require 'tmpdir'
require 'legion/json'
require 'legion/logging'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Run only operator-approved projects. A fresh HOME isolates reports.
        # Ruby specs, configuration and installed dependencies must be trusted.
        class ProjectVerification
          include Legion::JSON::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper

          def initialize(path:, **)
            @path = path
          end

          def call(**)
            return { success: false, error: :invalid_project } unless project?

            limits = settings[:verification]
            seconds = limits.fetch(:timeout_seconds)
            @limit = limits.fetch(:report_bytes)
            unless [seconds, @limit].all? { |value| value.is_a?(Integer) && value.positive? }
              raise ArgumentError, 'verification timeout_seconds and report_bytes must be positive integers'
            end

            @deadline = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) + seconds
            scratch = File.join(@path, 'tmp')
            return { success: false, error: :invalid_project } if File.symlink?(scratch)

            FileUtils.mkdir_p(scratch)
            Dir.mktmpdir('project-check-', scratch) do |home|
              results = check_project(home: home)
              log.info "operation=verify_project success=#{results[:success]} reason=#{results[:error]}"
              results
            end
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :verify_project)
            { success: false, error: :verification_unavailable }
          end

          private

          def project?
            return false unless @path.is_a?(String) && !@path.strip.empty? && !@path.include?("\0")
            return false unless File.directory?(@path)

            @path = File.realpath(@path)
            %w[Gemfile Gemfile.lock].all? do |name|
              entry = File.join(@path, name)
              File.file?(entry) && !File.symlink?(entry)
            end
          end

          def check_project(home:)
            suite = run_check(check: :rspec, home: home)
            return { success: false, rspec: suite, error: suite[:error] } unless suite[:success]

            lint = run_check(check: :rubocop, home: home)
            { success: lint[:success], rspec: suite, rubocop: lint, error: lint[:error] }.compact
          end

          def run_check(check:, home:)
            report = File.join(home, "#{check}.json")
            argv = ['exec', check.to_s, '--format', 'json', '--out', report]
            argv.push('--format', 'progress', '--out', File.join(home, 'progress.txt')) if check == :rspec
            log.debug { "operation=verify_project check=#{check} status=started" }
            status = run_bundle(argv: argv, home: home)
            return { success: false, error: :timeout } unless status
            return { success: false, error: :terminated } unless status.exited?
            return { success: false, error: :invalid_report, exit_code: status.exitstatus } unless valid_report?(path: report)

            data = json_load(File.binread(report, @limit))
            summary = check == :rspec ? suite_summary(data: data) : lint_summary(data: data)
            return { success: false, error: :invalid_report, exit_code: status.exitstatus } unless summary

            ok = status.success? && (check == :rspec ? summary[:passed] : summary[:clean])
            { success: ok, exit_code: status.exitstatus, parsed: summary, error: ok ? nil : :unverified_checks }.compact
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :verify_project_report, check: check)
            { success: false, error: :invalid_report }
          end

          def valid_report?(path:)
            !File.symlink?(path) && File.file?(path) && File.size(path).between?(1, @limit)
          end

          def run_bundle(argv:, home:)
            remaining = @deadline - ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            return unless remaining.positive?

            pid = ::Process.spawn(
              environment(home: home), RbConfig.ruby, Gem.bin_path('bundler', 'bundle'), *argv,
              chdir: @path, pgroup: true, in: File::NULL, out: File::NULL, err: File::NULL,
              unsetenv_others: true, close_others: true, rlimit_fsize: @limit
            )
            waiter = ::Process.detach(pid)
            complete = waiter.join(remaining)
            waiter.value if complete
          ensure
            stop_check(waiter: waiter) if waiter && !complete
          end

          def stop_check(waiter:)
            ::Process.kill('KILL', -waiter.pid)
          rescue Errno::ESRCH => e
            handle_exception(e, level: :warn, operation: :stop_project_check)
          ensure
            waiter.join
          end

          def environment(home:)
            {
              'PATH' => [File.dirname(RbConfig.ruby), '/usr/bin', '/bin'].join(File::PATH_SEPARATOR),
              'HOME' => home, 'TMPDIR' => home, 'GEM_HOME' => Gem.dir, 'GEM_PATH' => Gem.path.join(File::PATH_SEPARATOR),
              'BUNDLE_GEMFILE' => File.join(@path, 'Gemfile'), 'BUNDLE_FROZEN' => 'true', 'BUNDLE_AUTO_INSTALL' => 'false',
              'BUNDLE_DISABLE_VERSION_CHECK' => 'true', 'LEGION_DNS_BOOTSTRAP' => 'false'
            }
          end

          def suite_summary(data:)
            case data
            in { summary: { example_count: Integer => count, failure_count: Integer => failures,
                            pending_count: Integer => pending, errors_outside_of_examples_count: Integer => errors },
                 examples: Array => rows }
              return unless count == rows.size && rows.all?(Hash)

              statuses = rows.map { |row| row[:status] }.tally
              return unless statuses.fetch('failed', 0) == failures && statuses.fetch('pending', 0) == pending
              return unless statuses.fetch('passed', 0) == count - failures - pending

              passed = errors.zero? && failures.zero? && count > pending
              { examples: count, failures: failures, pending: pending, errors_outside_of_examples: errors, passed: passed }
            else
              nil
            end
          end

          def lint_summary(data:)
            case data
            in { summary: { inspected_file_count: Integer => files, offense_count: Integer => offenses,
                            target_file_count: Integer => total }, files: Array => rows }
              return unless files == rows.size && rows.all? { |row| row.is_a?(Hash) && row[:offenses].is_a?(Array) }
              return unless rows.sum { |row| row[:offenses].size } == offenses

              result = { files: files, offenses: offenses, clean: files.positive? && files == total && offenses.zero? }
              result[:offense_locations] = lint_offense_locations(rows: rows) unless offenses.zero?
              result
            else
              nil
            end
          end

          def lint_offense_locations(rows:)
            rows.flat_map do |row|
              path = relative_lint_path(path: row[:path])
              next [] unless path

              row[:offenses].filter_map do |offense|
                next unless offense.is_a?(Hash) && offense[:cop_name].is_a?(String) && offense[:severity].is_a?(String)

                location = offense[:location]
                next unless location.is_a?(Hash)

                line = location[:start_line]
                column = location[:start_column]
                next unless line.is_a?(Integer) && line.positive? && column.is_a?(Integer) && column.positive?

                { path: path, cop_name: offense[:cop_name], line: line, column: column, severity: offense[:severity] }
              end
            end
          end

          def relative_lint_path(path:)
            return unless path.is_a?(String) && !path.empty? && !path.include?("\0")

            root = File.realpath(@path)
            prefix = "#{root}#{File::SEPARATOR}"
            candidate = File.expand_path(path, root)
            return unless candidate.start_with?(prefix) && File.file?(candidate)

            actual = File.realpath(candidate)
            actual.delete_prefix(prefix) if actual.start_with?(prefix)
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :project_lint_location)
            nil
          end
        end
      end
    end
  end
end
