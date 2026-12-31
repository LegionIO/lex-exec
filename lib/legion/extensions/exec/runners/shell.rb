# frozen_string_literal: true

require 'open3'
require 'timeout'
require 'legion/logging/helper'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Exec
      module Runners
        module Shell
          include Legion::Extensions::Helpers::Lex if Legion::Extensions.const_defined?(:Helpers, false) &&
                                                      Legion::Extensions::Helpers.const_defined?(:Lex, false)
          include Legion::Logging::Helper
          include Legion::Settings::Helper
          extend Legion::Extensions::Definitions

          extend self

          def self.trigger_words
            %w[shell command exec execute terminal bash run]
          end

          definition :execute,
                     desc:          'Execute an allowlisted shell command in a working directory',
                     mcp_prefix:    'exec.shell.execute',
                     mcp_category:  'exec_shell',
                     mcp_tier:      :standard,
                     inputs:        { properties: { command: { type: 'string' },
                                                    cwd:     { type: 'string' },
                                                    timeout: { type: 'integer' },
                                                    env:     { type: 'object' } },
                                      required:   ['command'] },
                     trigger_words: %w[shell command execute run terminal]

          def execute(command:, cwd: Dir.pwd, timeout: Legion::Extensions::Exec::Helpers::Constants::DEFAULT_TIMEOUT, env: {}, **)
            label = Legion::Extensions::Exec::Helpers::AuditLog.command_label(command: command)
            log.debug "operation=execute_start executable=#{label} timeout_ms=#{timeout}"
            sandbox = Legion::Extensions::Exec::Helpers::Sandbox.new
            check = sandbox.check(command: command)
            unless check[:allowed]
              log.warn "operation=execute_refused executable=#{label}"
              return { success: false, error: :blocked, reason: check[:reason] }
            end

            # Rewrite bare `python3` / `python` / `pip3` / `pip` invocations to use
            # the Legion-managed venv interpreter so scripts always run inside the
            # correct environment with pre-installed packages (python-pptx, etc.).
            command = sandbox.rewrite_python_command(command: command)

            start_time = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            timeout_secs = [timeout, Legion::Extensions::Exec::Helpers::Constants::MAX_TIMEOUT].min / 1000.0

            begin
              stdout, stderr, status = Timeout.timeout(timeout_secs) do
                Open3.capture3(env, command, chdir: cwd)
              end
            rescue Timeout::Error => e
              handle_exception(e, level: :warn, operation: :execute_shell_timeout, executable: label)
              return { success: false, error: :timeout, timeout_ms: timeout }
            rescue ArgumentError => e
              handle_exception(e, level: :warn, operation: :execute_shell_arguments, executable: label)
              return { success: false, error: e.message }
            end

            duration_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - start_time) * 1000).round
            exit_code   = status.exitstatus
            truncated   = false

            if stdout.bytesize > Legion::Extensions::Exec::Helpers::Constants::MAX_OUTPUT_BYTES
              stdout    = stdout.byteslice(0, Legion::Extensions::Exec::Helpers::Constants::MAX_OUTPUT_BYTES)
              truncated = true
            end

            if stderr.bytesize > Legion::Extensions::Exec::Helpers::Constants::MAX_OUTPUT_BYTES
              stderr = stderr.byteslice(0, Legion::Extensions::Exec::Helpers::Constants::MAX_OUTPUT_BYTES)
            end

            Legion::Extensions::Exec::Helpers::AuditLog.default.record(command: command, cwd: cwd, exit_code: exit_code,
                                                                       duration_ms: duration_ms, truncated: truncated)

            log.debug "operation=execute_complete executable=#{label} exit_code=#{exit_code} duration_ms=#{duration_ms} " \
                      "stdout_bytes=#{stdout.bytesize} stderr_bytes=#{stderr.bytesize} truncated=#{truncated}"
            log.warn "operation=execute_unsuccessful executable=#{label} exit_code=#{exit_code}" unless status.success?

            {
              success:     status.success? == true && exit_code.is_a?(Integer) && exit_code.zero?,
              stdout:      stdout,
              stderr:      stderr,
              exit_code:   exit_code,
              duration_ms: duration_ms,
              truncated:   truncated
            }
          end

          definition :audit,
                     desc:          'Return recent shell execution audit entries and aggregate stats',
                     mcp_prefix:    'exec.shell.audit',
                     mcp_category:  'exec_shell',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { limit: { type: 'integer' } } },
                     trigger_words: %w[audit history shell executions]

          def audit(limit: 50, **)
            audit = Legion::Extensions::Exec::Helpers::AuditLog.default
            { success: true, entries: audit.entries(limit: limit), stats: audit.stats }
          end
        end
      end
    end
  end
end
