# frozen_string_literal: true

require 'legion/json'
require 'legion/extensions/exec/helpers/project_verification'
require 'legion/extensions/exec/helpers/source_manifest'

module Legion
  module Extensions
    module Exec
      module Runners
        module ProjectReport
          include Legion::Extensions::Helpers::Lex if Legion::Extensions.const_defined?(:Helpers, false) &&
                                                      Legion::Extensions::Helpers.const_defined?(:Lex, false)
          include Legion::JSON::Helper
          extend Legion::Extensions::Definitions

          BINDING_KEYS = %i[
            project_ref scope_ref operation_id implementation_ref source_set_digest check_contract_ref check_contract_digest
          ].freeze
          CHECKS = %w[rspec rubocop].freeze

          definition :verify,
                     desc:             'Produce a complete bound local project-verification report for its material owner',
                     remote_invocable: false,
                     mcp_exposed:      false,
                     inputs:           { path: { type: :string, required: true }, binding: { type: :hash, required: true } },
                     outputs:          {
                       success: { type: :boolean }, status: { type: :symbol }, reason: { type: :symbol },
                       report: { type: :hash }, report_bytes: { type: :string }, report_digest: { type: :string },
                       verification_expected: { type: :hash }
                     }

          def verify(path:, binding:, **)
            return { success: false, status: :unavailable, reason: :disabled } if Legion::Extensions::Exec.settings[:enabled] == false

            report = Legion::Extensions::Exec::Helpers::ProjectVerification.new(path: path).call(binding: binding)
            normalize(report: report, binding: binding)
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
