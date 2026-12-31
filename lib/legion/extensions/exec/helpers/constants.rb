# frozen_string_literal: true

require 'legion/settings/helper'

module Legion
  module Extensions
    module Exec
      module Helpers
        module Constants
          DEFAULT_TIMEOUT  = 120_000 # 120 seconds in ms
          MAX_TIMEOUT      = 600_000 # 10 minutes in ms
          MAX_OUTPUT_BYTES = 1_048_576 # 1 MB

          BASE_ALLOWED_COMMANDS = %w[
            bundle git gh ruby rspec rubocop ls cat mkdir cp mv rm touch echo wc head tail
            pwd python3 pip3
          ].freeze

          BLOCKED_PATTERNS = [
            %r{rm\s+-rf\s+/},
            /rm\s+-rf\s+~/,
            /rm\s+-rf\s+\.\./,
            /sudo/,
            /chmod\s+777/,
            /curl.*\|.*sh/,
            %r{>\s*/etc},
            %r{>\s*/usr}
          ].freeze

          AUDIT_FIELDS = %i[command cwd exit_code duration_ms executed_at truncated].freeze

          extend Legion::Settings::Helper

          extend self

          def python_venv(**)
            settings[:python][:virtualenv]
          end

          def venv_python(**)
            "#{python_venv}/bin/python3"
          end

          def venv_pip(**)
            "#{python_venv}/bin/pip3"
          end

          def venv_commands(**)
            [venv_python, venv_pip]
          end

          def allowed_commands(**)
            BASE_ALLOWED_COMMANDS + venv_commands
          end

          def venv_exists?(**)
            File.exist?("#{python_venv}/pyvenv.cfg")
          end

          # Ruby's positional callback preserves published dynamic constant reads.
          # No settings-derived value is cached as a constant.
          def self.const_missing(name)
            case name
            when :LEGION_PYTHON_VENV then python_venv.dup.freeze
            when :VENV_ALLOWED_COMMANDS then venv_commands.freeze
            when :ALLOWED_COMMANDS then allowed_commands.freeze
            else super
            end
          end
        end
      end
    end
  end
end
