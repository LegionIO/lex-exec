# frozen_string_literal: true

require 'fileutils'
require 'rbconfig'
require 'tmpdir'
require 'legion/json'
require 'legion/logging'
require 'legion/settings/helper'
require 'securerandom'
require 'legion/extensions/exec/helpers/source_manifest'
require 'legion/extensions/exec/helpers/strict_json'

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

          BINDING_KEYS = %i[
            project_ref scope_ref operation_id implementation_ref source_set_digest check_contract_ref check_contract_digest
          ].freeze
          CHECKS = %w[rspec rubocop].freeze

          def initialize(path:, **)
            @path = path
            @requested_path = path
          end

          def call(binding: nil, **)
            @binding = binding
            @executions = []
            return { success: false, error: :invalid_project } unless project?

            if @binding
              return bound_failure(reason: :invalid_binding) unless valid_binding?
              return bound_failure(reason: :source_changed) unless @manifest.unchanged?(directory: @path)
            end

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
              if @binding
                return bound_failure(reason: :source_changed) unless @manifest.unchanged?(directory: @path)

                results = bound_report(result: results)
              end
              log.info "operation=verify_project success=#{results[:success]} reason=#{results[:error]}"
              results
            end
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :verify_project)
            { success: false, error: :verification_unavailable }
          end

          def produce(binding:, **)
            return { success: false, status: :unavailable, reason: :disabled } if settings[:enabled] == false

            normalize(report: call(binding: binding), binding: binding)
          end

          def valid_binding?
            return false unless @requested_path == @path

            fields = %i[project_ref scope_ref operation_id implementation_ref source_set_digest manifest check_contract_ref check_contract_digest
                        check_contract]
            return false unless @binding.is_a?(Hash) && @binding.keys.sort == fields.sort
            return false unless (fields - %i[manifest check_contract]).all? { |key| @binding[key].is_a?(String) && !@binding[key].empty? }
            unless @binding[:check_contract].is_a?(String) && Digest::SHA256.hexdigest(@binding[:check_contract]) == @binding[:check_contract_digest]
              return false
            end

            @contract = Legion::Extensions::Exec::Helpers::StrictJson.new(bytes: @binding[:check_contract]).call
            return false unless valid_check_contract?

            @manifest = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: @binding[:manifest])
            @manifest.valid_project?(limits: settings[:isolation]) && @binding[:source_set_digest] == @manifest.source_set_digest
          rescue Legion::Extensions::Exec::Helpers::StrictJson::Invalid, Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :project_binding)
            false
          end

          def valid_check_contract?
            return false unless @contract.is_a?(Hash) && @contract.keys.sort == %i[checks rspec_example_ids rubocop_paths schema_version]
            return false unless @contract[:schema_version] == 1 && @contract[:checks] == %w[rspec rubocop]

            %i[rspec_example_ids rubocop_paths].all? do |key|
              rows = @contract[key]
              rows.is_a?(Array) && !rows.empty? && rows.all? { |item| item.is_a?(String) && !item.empty? } && rows.uniq == rows
            end
          end

          def bound_failure(reason:, **)
            { success: false, status: :unassessed, schema_version: 2, reason: reason, executions: @executions }
          end

          def bound_report(result:, **)
            report = { schema_version: 2, project_ref: @binding[:project_ref], scope_ref: @binding[:scope_ref],
                       operation_id: @binding[:operation_id], implementation_ref: @binding[:implementation_ref],
                       source_set_digest: @binding[:source_set_digest], check_contract_ref: @binding[:check_contract_ref],
                       check_contract_digest: @binding[:check_contract_digest], executions: @executions, report: result }
            complete = %i[rspec rubocop].all? { |check| result[check].is_a?(Hash) && result[check][:parsed].is_a?(Hash) }
            status = complete ? :observed : :unassessed
            result.merge(report, status: status, report_digest: Legion::Extensions::Exec::Helpers::SourceManifest.digest(value: report))
          end

          def project?
            return false unless @path.is_a?(String) && !@path.strip.empty? && !@path.include?("\0")
            return false unless File.directory?(@path)

            @path = File.realpath(@path)
            %w[Gemfile Gemfile.lock].all? do |name|
              entry = File.join(@path, name)
              File.file?(entry) && !File.symlink?(entry)
            end
          end

          def check_project(home:, **)
            suite = run_check(check: :rspec, home: home)
            return { success: false, rspec: suite, error: suite[:error] } unless suite[:success] || @binding

            lint = run_check(check: :rubocop, home: home)
            { success: suite[:success] && lint[:success], rspec: suite, rubocop: lint, error: suite[:error] || lint[:error] }.compact
          end

          def run_check(check:, home:, **)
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
            return { success: false, error: :incomplete_checks, exit_code: status.exitstatus } if @binding && !complete_checks?(check: check, data: data)

            ok = status.success? && (check == :rspec ? summary[:passed] : summary[:clean])
            result = { success: ok, exit_code: status.exitstatus, parsed: summary, error: ok ? nil : :unverified_checks }.compact
            result[:report_sha256] = Digest::SHA256.file(report).hexdigest if @binding
            result
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :verify_project_report, check: check)
            { success: false, error: :invalid_report }
          end

          def complete_checks?(check:, data:, **)
            if check == :rspec
              ids = data[:examples].map { |row| row[:id] }
              ids.all?(String) && ids.uniq == ids && ids.sort == @contract[:rspec_example_ids].sort
            else
              paths = data[:files].map { |row| relative_lint_path(path: row[:path]) }
              paths.all?(String) && paths.sort == @contract[:rubocop_paths].sort
            end
          end

          def valid_report?(path:, **)
            !File.symlink?(path) && File.file?(path) && File.size(path).between?(1, @limit)
          end

          def run_bundle(argv:, home:, **)
            remaining = @deadline - ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            return unless remaining.positive?

            started_at = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            pid = ::Process.spawn(
              environment(home: home), RbConfig.ruby, Gem.bin_path('bundler', 'bundle'), *argv,
              chdir: @path, pgroup: true, in: File::NULL, out: File::NULL, err: File::NULL,
              unsetenv_others: true, close_others: true, rlimit_fsize: @limit
            )
            execution = { start_id: SecureRandom.uuid, pid: pid, uid: ::Process.euid, started: true, terminal: false,
                          executable: File.realpath(RbConfig.ruby), executable_sha256: Digest::SHA256.file(RbConfig.ruby).hexdigest,
                          version: RUBY_VERSION, check: argv[1], exit_code: nil, signal: nil, elapsed_seconds: nil }
            @executions << execution if @binding
            waiter = ::Process.detach(pid)
            complete = waiter.join(remaining)
            status = waiter.value if complete
            if status && @binding
              execution.merge!(terminal: true, exit_code: status.exitstatus, signal: status.termsig,
                               elapsed_seconds: ::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started_at)
            end
            status
          ensure
            stop_check(waiter: waiter) if waiter && !complete
          end

          def stop_check(waiter:, **)
            ::Process.kill('KILL', -waiter.pid)
          rescue Errno::ESRCH => e
            handle_exception(e, level: :warn, operation: :stop_project_check)
          ensure
            waiter.join
          end

          def environment(home:, **)
            {
              'PATH' => [File.dirname(RbConfig.ruby), '/usr/bin', '/bin'].join(File::PATH_SEPARATOR),
              'HOME' => home, 'TMPDIR' => home, 'GEM_HOME' => Gem.dir, 'GEM_PATH' => Gem.path.join(File::PATH_SEPARATOR),
              'BUNDLE_GEMFILE' => File.join(@path, 'Gemfile'), 'BUNDLE_FROZEN' => 'true', 'BUNDLE_AUTO_INSTALL' => 'false',
              'BUNDLE_DISABLE_VERSION_CHECK' => 'true', 'LEGION_DNS_BOOTSTRAP' => 'false'
            }
          end

          def suite_summary(data:, **)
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

          def lint_summary(data:, **)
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

          def lint_offense_locations(rows:, **)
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

          def relative_lint_path(path:, **)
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

          private

          def observed_report?(report:)
            report.is_a?(Hash) && report[:schema_version] == 2 && report[:status] == :observed && report[:report].is_a?(Hash)
          end

          def normalize(report:, binding:)
            if observed_report?(report: report)
              normalize_observed(report: report, binding: binding)
            else
              incomplete(report: report)
            end
          end

          def normalize_observed(report:, binding:)
            expected = expected(report: report, binding: binding)
            if expected
              normalize_complete(report: report, expected: expected)
            else
              incomplete(report: report, reason: :invalid_report_binding)
            end
          end

          def normalize_complete(report:, expected:)
            canonical = report.slice(:schema_version, *BINDING_KEYS, :executions, :report)
            if report[:report_digest] == Legion::Extensions::Exec::Helpers::SourceManifest.digest(value: canonical)
              {
                success:               true,
                status:                :observed,
                report:                report,
                report_bytes:          json_dump(report),
                report_digest:         report[:report_digest],
                verification_expected: expected
              }
            else
              incomplete(report: report, reason: :invalid_report_digest)
            end
          end

          def expected(report:, binding:)
            return unless binding_matches?(report: report, binding: binding)

            execution_refs = execution_refs(report: report)
            return unless execution_refs

            report.slice(*BINDING_KEYS).merge(checks: CHECKS, execution_refs: execution_refs, report_digest: report[:report_digest])
          end

          def binding_matches?(report:, binding:)
            binding.is_a?(Hash) && BINDING_KEYS.all? { |key| report[key] == binding[key] }
          end

          def execution_refs(report:)
            executions = report[:executions]
            return unless executions.is_a?(Array) && executions.map { |execution| execution[:check] } == CHECKS
            return unless executions.all? { |execution| execution.is_a?(Hash) && execution[:started] == true && execution[:terminal] == true }

            references = executions.map { |execution| execution[:start_id] }
            return unless references.all? { |reference| reference.is_a?(String) && !reference.empty? } &&
                          references.uniq.size == references.size

            references
          end

          def incomplete(report:, reason: nil)
            {
              success: false,
              status:  report.is_a?(Hash) && report[:status] == :unavailable ? :unavailable : :unassessed,
              reason:  reason || report&.[](:reason) || report&.[](:error) || :report_unavailable
            }
          end
        end
      end
    end
  end
end
