# frozen_string_literal: true

require 'legion/extensions/exec/helpers/isolated_process'

module Legion
  module Extensions
    module Exec
      module Helpers
        class IsolatedPython < Legion::Extensions::Exec::Helpers::IsolatedProcess
          def launch(runtime:, **)
            valid = runtime.is_a?(Hash) && runtime[:adapter] == 'python' && runtime[:version].is_a?(String) && runtime[:version].start_with?('3.')
            return { success: false, reason: :runtime_unavailable } unless valid

            super
          end
        end
      end
    end
  end
end
