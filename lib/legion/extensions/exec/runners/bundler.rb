# frozen_string_literal: true

require 'legion/extensions/exec/helpers/project_verification'
require 'legion/extensions/exec/helpers/project_preparation'

module Legion
  module Extensions
    module Exec
      module Runners
        module Bundler # rubocop:disable Legion/Extension/RunnerIncludeHelpers
          extend Legion::Extensions::Definitions

          module_function

          def self.trigger_words
            %w[bundle bundler gem gems install rspec rubocop test lint]
          end

          definition :verify_project,
                     desc:             'Check a trusted local Ruby project with its own frozen bundle',
                     remote_invocable: false,
                     mcp_exposed:      false,
                     inputs:           { path: { type: :string, required: true }, binding: { type: :hash, required: false } },
                     outputs:          {
                       success: { type: :boolean }, rspec: { type: :hash }, rubocop: { type: :hash },
                       error: { type: :symbol }
                     }

          def verify_project(path:, binding: nil, **)
            return { success: false, error: :disabled } if Legion::Extensions::Exec.settings[:enabled] == false

            Legion::Extensions::Exec::Helpers::ProjectVerification.new(path: path).call(binding: binding)
          end

          definition :prepare_project,
                     desc:             'Prepare an approved local Ruby project from installed gems for frozen verification',
                     remote_invocable: false,
                     mcp_exposed:      false,
                     inputs:           { path: { type: :string, required: true } },
                     outputs:          {
                       success: { type: :boolean }, path: { type: :string }, gemfile_sha256: { type: :string },
                       lock_sha256: { type: :string }, created_lock: { type: :boolean }, checks: { type: :hash }, error: { type: :symbol }
                     }

          # Local callers must establish their own project approval and scope.
          def prepare_project(path:, **)
            return { success: false, error: :disabled } if Legion::Extensions::Exec.settings[:enabled] == false

            Legion::Extensions::Exec::Helpers::ProjectPreparation.new(path: path).call
          end

          definition :install,
                     desc:          'Run bundle install in a Ruby project',
                     mcp_prefix:    'exec.bundler.install',
                     mcp_category:  'exec_bundler',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path: { type: 'string' } }, required: ['path'] },
                     trigger_words: %w[bundle install gems]

          def install(path:, **)
            Runners::Shell.execute(command: 'bundle install', cwd: path, timeout: 300_000)
          end

          definition :exec_rspec,
                     desc:          'Run bundle exec rspec and parse the suite summary',
                     mcp_prefix:    'exec.bundler.exec_rspec',
                     mcp_category:  'exec_bundler',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:   { type: 'string' },
                                                    format: { type: 'string' } },
                                      required:   ['path'] },
                     trigger_words: %w[rspec spec test suite]

          def exec_rspec(path:, format: 'progress', **)
            result = Runners::Shell.execute(
              command: "bundle exec rspec --format #{format}",
              cwd:     path,
              timeout: 300_000
            )
            return result unless result[:stdout] || result[:stderr] # rubocop:disable Legion/Extension/RunnerReturnHash

            raw     = result[:stdout] || result[:stderr] || ''
            parsed  = Helpers::ResultParser.parse_rspec(raw)
            result.merge(parsed: parsed)
          end

          definition :exec_rubocop,
                     desc:          'Run bundle exec rubocop with optional autocorrect and parse offenses',
                     mcp_prefix:    'exec.bundler.exec_rubocop',
                     mcp_category:  'exec_bundler',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:        { type: 'string' },
                                                    autocorrect: { type: 'boolean' } },
                                      required:   ['path'] },
                     trigger_words: %w[rubocop lint autocorrect offenses]

          def exec_rubocop(path:, autocorrect: false, **)
            cmd    = autocorrect ? 'bundle exec rubocop -A' : 'bundle exec rubocop'
            result = Runners::Shell.execute(command: cmd, cwd: path, timeout: 120_000)
            return result unless result[:stdout] # rubocop:disable Legion/Extension/RunnerReturnHash

            parsed = Helpers::ResultParser.parse_rubocop(result[:stdout] || '')
            result.merge(parsed: parsed)
          end
        end
      end
    end
  end
end
