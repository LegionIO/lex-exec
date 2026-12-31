# frozen_string_literal: true

require 'shellwords'
require 'legion/logging/helper'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Exec
      module Runners
        module Git
          include Legion::Extensions::Helpers::Lex if Legion::Extensions.const_defined?(:Helpers, false) &&
                                                      Legion::Extensions::Helpers.const_defined?(:Lex, false)
          extend Legion::Logging::Helper
          extend Legion::Settings::Helper
          extend Legion::Extensions::Definitions

          definition :init,
                     desc:          'Initialize a git repository at the target path',
                     mcp_prefix:    'exec.git.init',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path: { type: 'string' } }, required: ['path'] },
                     trigger_words: %w[git init repository]

          definition :add,
                     desc:          'Stage files in a git repository',
                     mcp_prefix:    'exec.git.add',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:  { type: 'string' },
                                                    files: { type: %w[string array] } },
                                      required:   ['path'] },
                     trigger_words: %w[git add stage files]

          definition :commit,
                     desc:          'Create a git commit with a message',
                     mcp_prefix:    'exec.git.commit',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:    { type: 'string' },
                                                    message: { type: 'string' } },
                                      required:   %w[path message] },
                     trigger_words: %w[git commit message]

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

          definition :status,
                     desc:          'Return git porcelain status and parsed working tree state',
                     mcp_prefix:    'exec.git.status',
                     mcp_category:  'exec_git',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path: { type: 'string' } }, required: ['path'] },
                     trigger_words: %w[git status changes working-tree]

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

          class << self
            def trigger_words
              %w[git repo repository status diff add commit branch checkout clone fetch push]
            end

            def init(path:, **)
              Legion::Extensions::Exec::Runners::Shell.execute(command: 'git init', cwd: path)
            end

            def add(path:, files: '.', **)
              cmd = files == '.' ? 'git add -A' : "git add -- #{Shellwords.join(Array(files).map(&:to_s))}"
              Legion::Extensions::Exec::Runners::Shell.execute(command: cmd, cwd: path)
            end

            def commit(path:, message:, **)
              Legion::Extensions::Exec::Runners::Shell.execute(command: "git commit -m #{Shellwords.shellescape(message)}", cwd: path)
            end

            def push(path:, remote: nil, branch: nil, set_upstream: false, **)
              args = ['git push']
              args << '-u' if set_upstream
              args << Shellwords.shellescape(remote) if remote
              args << Shellwords.shellescape(branch) if branch
              Legion::Extensions::Exec::Runners::Shell.execute(command: args.join(' '), cwd: path)
            end

            def status(path:, **)
              result = Legion::Extensions::Exec::Runners::Shell.execute(command: 'git status --porcelain', cwd: path)
              return { **result } unless result[:success]

              parsed = Legion::Extensions::Exec::Helpers::ResultParser.parse_git_status(output: result[:stdout] || '')
              result.merge(parsed: parsed)
            end

            def diff(path:, staged: false, ref: nil, files: nil, **)
              args = ['git diff']
              args << '--cached' if staged
              args << Shellwords.shellescape(ref) if ref
              args << '--' if files
              args << Shellwords.join(Array(files).map(&:to_s)) if files
              Legion::Extensions::Exec::Runners::Shell.execute(command: args.join(' '), cwd: path)
            end

            def branch(path:, all: false, **)
              command = all ? 'git branch --all' : 'git branch'
              Legion::Extensions::Exec::Runners::Shell.execute(command: command, cwd: path)
            end

            def log(path:, max_count: 20, oneline: true, **)
              args = ['git log', "--max-count=#{Integer(max_count)}"]
              args << '--oneline' if oneline
              Legion::Extensions::Exec::Runners::Shell.execute(command: args.join(' '), cwd: path)
            end

            def show(path:, ref: 'HEAD', **)
              Legion::Extensions::Exec::Runners::Shell.execute(command: "git show #{Shellwords.shellescape(ref)}", cwd: path)
            end

            def create_repo(name:, org: 'LegionIO', description: '', public: true, **)
              visibility = public ? '--public' : '--private'
              target = Shellwords.shellescape("#{org}/#{name}")
              Legion::Extensions::Exec::Runners::Shell.execute(
                command: "gh repo create #{target} #{visibility} --description #{Shellwords.shellescape(description)} --clone",
                cwd:     Dir.pwd
              )
            end

            def clone(url:, path:, depth: nil, branch: nil, **)
              resolved_depth = depth
              resolved_depth ||= Legion::Settings.dig(:fleet, :git, :depth) || settings[:git][:depth]
              args = ['git clone']
              args << "--depth #{Integer(resolved_depth)}" if resolved_depth
              args << "--branch #{Shellwords.shellescape(branch)}" if branch
              args << Shellwords.shellescape(url) << Shellwords.shellescape(path)
              Legion::Extensions::Exec::Runners::Shell.execute(command: args.join(' '), cwd: Dir.pwd)
            end

            def fetch(path:, remote: nil, **)
              cmd = remote ? "git fetch #{Shellwords.shellescape(remote)} --prune" : 'git fetch --all --prune'
              Legion::Extensions::Exec::Runners::Shell.execute(command: cmd, cwd: path)
            end

            def checkout(path:, ref:, create: false, **)
              flag = create ? ' -b' : ''
              Legion::Extensions::Exec::Runners::Shell.execute(command: "git checkout#{flag} #{Shellwords.shellescape(ref)}", cwd: path)
            end
          end
        end
      end
    end
  end
end
