# frozen_string_literal: true

require 'shellwords'

module Legion
  module Extensions
    module Exec
      module Runners
        module Git # rubocop:disable Legion/Extension/RunnerIncludeHelpers
          extend Legion::Extensions::Definitions

          module_function

          def self.trigger_words
            %w[git repo repository status diff add commit branch checkout clone fetch push]
          end

          definition :init,
                     desc:          'Initialize a git repository at the target path',
                     mcp_prefix:    'exec.git.init',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path: { type: 'string' } }, required: ['path'] },
                     trigger_words: %w[git init repository]

          def init(path:, **)
            Runners::Shell.execute(command: 'git init', cwd: path)
          end

          definition :add,
                     desc:          'Stage files in a git repository',
                     mcp_prefix:    'exec.git.add',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:  { type: 'string' },
                                                    files: { type: %w[string array] } },
                                      required:   ['path'] },
                     trigger_words: %w[git add stage files]

          def add(path:, files: '.', **)
            cmd = files == '.' ? 'git add -A' : "git add #{shellwords_join(Array(files))}"
            Runners::Shell.execute(command: cmd, cwd: path)
          end

          definition :commit,
                     desc:          'Create a git commit with a message',
                     mcp_prefix:    'exec.git.commit',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:    { type: 'string' },
                                                    message: { type: 'string' } },
                                      required:   %w[path message] },
                     trigger_words: %w[git commit message]

          def commit(path:, message:, **)
            Runners::Shell.execute(command: "git commit -m #{Shellwords.shellescape(message)}", cwd: path)
          end

          definition :push,
                     desc:          'Push a git branch to a remote',
                     mcp_prefix:    'exec.git.push',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:         { type: 'string' },
                                                    remote:       { type: 'string' },
                                                    branch:       { type: 'string' },
                                                    set_upstream: { type: 'boolean' } },
                                      required:   ['path'] },
                     trigger_words: %w[git push remote upstream branch]

          def push(path:, remote: nil, branch: nil, set_upstream: false, **)
            Runners::Shell.execute(command: push_command(remote: remote, branch: branch, set_upstream: set_upstream), cwd: path)
          end

          definition :status,
                     desc:          'Return git porcelain status and parsed working tree state',
                     mcp_prefix:    'exec.git.status',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path: { type: 'string' } }, required: ['path'] },
                     trigger_words: %w[git status changes working-tree]

          def status(path:, **)
            result = Runners::Shell.execute(command: 'git status --porcelain', cwd: path)
            return result unless result[:success] # rubocop:disable Legion/Extension/RunnerReturnHash

            parsed = Helpers::ResultParser.parse_git_status(result[:stdout] || '')
            result.merge(parsed: parsed)
          end

          definition :diff,
                     desc:          'Show unstaged, staged, or ref-specific git diff output',
                     mcp_prefix:    'exec.git.diff',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path:   { type: 'string' },
                                                    staged: { type: 'boolean' },
                                                    ref:    { type: 'string' },
                                                    files:  { type: %w[string array] } },
                                      required:   ['path'] },
                     trigger_words: %w[git diff patch changes staged]

          def diff(path:, staged: false, ref: nil, files: nil, **)
            args = ['git diff']
            args << '--cached' if staged
            args << Shellwords.shellescape(ref) if ref
            args << '--' if files
            args << shellwords_join(Array(files)) if files
            Runners::Shell.execute(command: args.join(' '), cwd: path)
          end

          definition :branch,
                     desc:          'List local or all git branches',
                     mcp_prefix:    'exec.git.branch',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path: { type: 'string' },
                                                    all:  { type: 'boolean' } },
                                      required:   ['path'] },
                     trigger_words: %w[git branch branches]

          def branch(path:, all: false, **)
            command = all ? 'git branch --all' : 'git branch'
            Runners::Shell.execute(command: command, cwd: path)
          end

          definition :log,
                     desc:          'Show recent git commit history',
                     mcp_prefix:    'exec.git.log',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path:      { type: 'string' },
                                                    max_count: { type: 'integer' },
                                                    oneline:   { type: 'boolean' } },
                                      required:   ['path'] },
                     trigger_words: %w[git log history commits]

          def log(path:, max_count: 20, oneline: true, **)
            args = ['git log', "--max-count=#{Integer(max_count)}"]
            args << '--oneline' if oneline
            Runners::Shell.execute(command: args.join(' '), cwd: path)
          end

          definition :show,
                     desc:          'Show a git object, commit, or ref',
                     mcp_prefix:    'exec.git.show',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path: { type: 'string' },
                                                    ref:  { type: 'string' } },
                                      required:   ['path'] },
                     trigger_words: %w[git show commit ref]

          def show(path:, ref: 'HEAD', **)
            Runners::Shell.execute(command: "git show #{Shellwords.shellescape(ref)}", cwd: path)
          end

          definition :create_repo,
                     desc:          'Create and clone a GitHub repository using gh',
                     mcp_prefix:    'exec.git.create_repo',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { name:        { type: 'string' },
                                                    org:         { type: 'string' },
                                                    description: { type: 'string' },
                                                    public:      { type: 'boolean' } },
                                      required:   ['name'] },
                     trigger_words: %w[github repo create clone]

          def create_repo(name:, org: 'LegionIO', description: '', public: true, **)
            visibility = public ? '--public' : '--private'
            Runners::Shell.execute(
              command: "gh repo create #{Shellwords.shellescape("#{org}/#{name}")} #{visibility} --description #{Shellwords.shellescape(description)} --clone",
              cwd:     Dir.pwd
            )
          end

          definition :clone,
                     desc:          'Clone a git repository with optional depth and branch',
                     mcp_prefix:    'exec.git.clone',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { url:    { type: 'string' },
                                                    path:   { type: 'string' },
                                                    depth:  { type: 'integer' },
                                                    branch: { type: 'string' } },
                                      required:   %w[url path] },
                     trigger_words: %w[git clone repository checkout]

          def clone(url:, path:, depth: nil, branch: nil, **)
            resolved_depth = depth
            resolved_depth ||= Legion::Settings.dig(:fleet, :git, :depth) if defined?(Legion::Settings)
            args = ['git clone']
            args << "--depth #{resolved_depth}" if resolved_depth
            args << "--branch #{Shellwords.shellescape(branch)}" if branch
            args << Shellwords.shellescape(url) << Shellwords.shellescape(path)
            Runners::Shell.execute(command: args.join(' '), cwd: Dir.pwd)
          end

          definition :fetch,
                     desc:          'Fetch git remotes and prune deleted branches',
                     mcp_prefix:    'exec.git.fetch',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path:   { type: 'string' },
                                                    remote: { type: 'string' } },
                                      required:   ['path'] },
                     trigger_words: %w[git fetch remote prune]

          def fetch(path:, remote: nil, **)
            cmd = remote ? "git fetch #{Shellwords.shellescape(remote)} --prune" : 'git fetch --all --prune'
            Runners::Shell.execute(command: cmd, cwd: path)
          end

          definition :checkout,
                     desc:          'Checkout a git ref or create a branch',
                     mcp_prefix:    'exec.git.checkout',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:   { type: 'string' },
                                                    ref:    { type: 'string' },
                                                    create: { type: 'boolean' } },
                                      required:   %w[path ref] },
                     trigger_words: %w[git checkout switch branch]

          def checkout(path:, ref:, create: false, **)
            flag = create ? ' -b' : ''
            Runners::Shell.execute(command: "git checkout#{flag} #{Shellwords.shellescape(ref)}", cwd: path)
          end

          def shellwords_join(values)
            values.map { |value| Shellwords.shellescape(value.to_s) }.join(' ')
          end

          def push_command(remote:, branch:, set_upstream:)
            args = ['git push']
            args << '-u' if set_upstream
            args << Shellwords.shellescape(remote) if remote
            args << Shellwords.shellescape(branch) if branch
            args.join(' ')
          end
        end
      end
    end
  end
end
