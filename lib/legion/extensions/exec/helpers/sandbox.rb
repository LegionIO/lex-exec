# frozen_string_literal: true

module Legion
  module Extensions
    module Exec
      module Helpers
        class Sandbox
          def initialize(allowed_commands: nil,
                         blocked_patterns: Legion::Extensions::Exec::Helpers::Constants::BLOCKED_PATTERNS, **)
            @allowed_commands = allowed_commands
            @blocked_patterns = blocked_patterns
          end

          def check(*legacy, command: nil, **)
            raise ArgumentError, 'expected at most one positional command' if legacy.size > 1

            command = legacy.fetch(0, command)
            base = base_command(command)

            allowed_commands = @allowed_commands || Legion::Extensions::Exec::Helpers::Constants.allowed_commands
            return { allowed: false, reason: "command '#{base}' is not in the allowlist" } unless allowed_commands.include?(base)

            @blocked_patterns.each do |pattern|
              return { allowed: false, reason: "command matches blocked pattern: #{pattern.source}" } if pattern.match?(command)
            end

            { allowed: true, reason: nil }
          end

          alias allowed? check

          def rewrite_python_command(command:, **)
            return command unless Legion::Extensions::Exec::Helpers::Constants.venv_exists?

            python = Legion::Extensions::Exec::Helpers::Constants.venv_python
            pip = Legion::Extensions::Exec::Helpers::Constants.venv_pip
            command.sub(/\Apython3(\s|\z)/, "#{python}\\1").sub(/\Apip3(\s|\z)/, "#{pip}\\1")
          end

          def sanitize(*legacy, command: nil, **)
            raise ArgumentError, 'expected at most one positional command' if legacy.size > 1

            command = legacy.fetch(0, command)
            command.gsub(/[`$()]/, '')
          end

          def base_command(command)
            command.strip.split(/\s+/).first.to_s
          end
        end
      end
    end
  end
end
