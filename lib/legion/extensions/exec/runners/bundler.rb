# frozen_string_literal: true

require 'legion/extensions/exec/helpers/project_verification'
require 'legion/extensions/exec/helpers/project_preparation'
require 'legion/logging/helper'
require 'legion/settings/helper'
require 'shellwords'

module Legion
  module Extensions
    module Exec
      module Runners
        module Bundler
          include Legion::Extensions::Helpers::Lex if Legion::Extensions.const_defined?(:Helpers, false) &&
                                                      Legion::Extensions::Helpers.const_defined?(:Lex, false)
          extend Legion::Logging::Helper
          extend Legion::Settings::Helper
          extend Legion::Extensions::Definitions

          definition :verify_project,
                     desc:             'Check a trusted local Ruby project with its own frozen bundle',
                     remote_invocable: false,
                     mcp_exposed:      false,
                     inputs:           { path: { type: :string, required: true }, binding: { type: :hash, required: false } },
                     outputs:          {
                       success: { type: :boolean }, rspec: { type: :hash }, rubocop: { type: :hash },
                       error: { type: :symbol }
                     }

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

          definition :install,
                     desc:          'Run bundle install in a Ruby project',
                     mcp_prefix:    'exec.bundler.install',
                     mcp_category:  'exec_bundler',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path: { type: 'string' } }, required: ['path'] },
                     trigger_words: %w[bundle install gems]

          definition :exec_rspec,
                     desc:          'Run bundle exec rspec and parse the suite summary',
                     mcp_prefix:    'exec.bundler.exec_rspec',
                     mcp_category:  'exec_bundler',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:   { type: 'string' },
                                                    format: { type: 'string' } },
                                      required:   ['path'] },
                     trigger_words: %w[rspec spec test suite]

          definition :exec_rubocop,
                     desc:          'Run bundle exec rubocop with optional autocorrect and parse offenses',
                     mcp_prefix:    'exec.bundler.exec_rubocop',
                     mcp_category:  'exec_bundler',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:        { type: 'string' },
                                                    autocorrect: { type: 'boolean' } },
                                      required:   ['path'] },
                     trigger_words: %w[rubocop lint autocorrect offenses]

          class << self
            def trigger_words
              %w[bundle bundler gem gems install rspec rubocop test lint]
            end

            def verify_project(path:, binding: nil, **)
              return { success: false, error: :disabled } if settings[:enabled] == false

              Legion::Extensions::Exec::Helpers::ProjectVerification.new(path: path).call(binding: binding)
            end

            def prepare_project(path:, **)
              return { success: false, error: :disabled } if settings[:enabled] == false

              Legion::Extensions::Exec::Helpers::ProjectPreparation.new(path: path).call
            end

            def install(path:, **)
              Legion::Extensions::Exec::Runners::Shell.execute(command: 'bundle install', cwd: path, timeout: 300_000)
            end

            def exec_rspec(path:, format: 'progress', **)
              result = Legion::Extensions::Exec::Runners::Shell.execute(
                command: "bundle exec rspec --format #{Shellwords.shellescape(format.to_s)}",
                cwd:     path,
                timeout: 300_000
              )
              return { **result } unless result[:stdout] || result[:stderr]

              raw     = result[:stdout] || result[:stderr] || ''
              parsed  = Legion::Extensions::Exec::Helpers::ResultParser.parse_rspec(output: raw)
              result.merge(parsed: parsed)
            end

            def exec_rubocop(path:, autocorrect: false, **)
              cmd    = autocorrect ? 'bundle exec rubocop -A' : 'bundle exec rubocop'
              result = Legion::Extensions::Exec::Runners::Shell.execute(command: cmd, cwd: path, timeout: 120_000)
              return { **result } unless result[:stdout]

              parsed = Legion::Extensions::Exec::Helpers::ResultParser.parse_rubocop(output: result[:stdout] || '')
              result.merge(parsed: parsed)
            end
          end
        end
      end
    end
  end
end
