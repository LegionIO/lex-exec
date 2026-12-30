# frozen_string_literal: true

require 'legion/extensions/exec/helpers/public_call'
require 'legion/extensions/exec/helpers/isolated_python'

module Legion
  module Extensions
    module Exec
      module Helpers
        class PublicPythonCall < Legion::Extensions::Exec::Helpers::PublicCall
          private

          def adapter = 'python'
          def adapter_entry = File.expand_path('public_python_call_child.py', __dir__)
          def configured_runtime = settings[:isolation][:python_runtime]
          def launcher_class = Legion::Extensions::Exec::Helpers::IsolatedPython
          def adapter_load_paths(source_dir:) = [source_dir]
        end
      end
    end
  end
end
