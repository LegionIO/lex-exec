# frozen_string_literal: true

require 'legion/extensions/exec/helpers/project_verification'

module Legion
  module Extensions
    module Exec
      module Runners
        module ProjectReport
          include Legion::Extensions::Helpers::Lex if Legion::Extensions.const_defined?(:Helpers, false) &&
                                                      Legion::Extensions::Helpers.const_defined?(:Lex, false)
          extend Legion::Extensions::Definitions

          BINDING_KEYS = Legion::Extensions::Exec::Helpers::ProjectVerification::BINDING_KEYS
          CHECKS = Legion::Extensions::Exec::Helpers::ProjectVerification::CHECKS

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

            Legion::Extensions::Exec::Helpers::ProjectVerification.new(path: path).produce(binding: binding)
          end
        end
      end
    end
  end
end
