# frozen_string_literal: true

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
