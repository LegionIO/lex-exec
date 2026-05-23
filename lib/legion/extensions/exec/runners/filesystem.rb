# frozen_string_literal: true

require 'shellwords'

module Legion
  module Extensions
    module Exec
      module Runners
        module Filesystem # rubocop:disable Legion/Extension/RunnerIncludeHelpers
          extend Legion::Extensions::Definitions

          module_function

          def self.trigger_words
            %w[file files filesystem directory directories ls list mkdir touch cat head tail wc cp mv rm]
          end

          definition :pwd,
                     desc:          'Print the current working directory',
                     mcp_prefix:    'exec.filesystem.pwd',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path: { type: 'string' } } },
                     trigger_words: %w[pwd directory cwd]

          def pwd(path: Dir.pwd, **)
            Runners::Shell.execute(command: 'pwd', cwd: path)
          end

          definition :ls,
                     desc:          'List files in a directory',
                     mcp_prefix:    'exec.filesystem.ls',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path: { type: 'string' },
                                                    all:  { type: 'boolean' },
                                                    long: { type: 'boolean' } } },
                     trigger_words: %w[ls list files directory]

          def ls(path: Dir.pwd, all: false, long: false, **)
            flags = []
            flags << 'a' if all
            flags << 'l' if long

            command = ['ls']
            command << "-#{flags.join}" unless flags.empty?
            command << Shellwords.shellescape(path)
            Runners::Shell.execute(command: command.join(' '), cwd: Dir.pwd)
          end

          definition :mkdir,
                     desc:          'Create a directory',
                     mcp_prefix:    'exec.filesystem.mkdir',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path:    { type: 'string' },
                                                    parents: { type: 'boolean' } },
                                      required:   ['path'] },
                     trigger_words: %w[mkdir create directory folder]

          def mkdir(path:, parents: true, **)
            flag = parents ? ' -p' : ''
            Runners::Shell.execute(command: "mkdir#{flag} #{Shellwords.shellescape(path)}", cwd: Dir.pwd)
          end

          definition :touch,
                     desc:          'Create or update a file timestamp',
                     mcp_prefix:    'exec.filesystem.touch',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     inputs:        { properties: { path: { type: 'string' } }, required: ['path'] },
                     trigger_words: %w[touch create file]

          def touch(path:, **)
            Runners::Shell.execute(command: "touch #{Shellwords.shellescape(path)}", cwd: Dir.pwd)
          end

          definition :cat,
                     desc:          'Read a file with cat',
                     mcp_prefix:    'exec.filesystem.cat',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path: { type: 'string' } }, required: ['path'] },
                     trigger_words: %w[cat read file]

          def cat(path:, **)
            Runners::Shell.execute(command: "cat #{Shellwords.shellescape(path)}", cwd: Dir.pwd)
          end

          definition :head,
                     desc:          'Read the first lines of a file',
                     mcp_prefix:    'exec.filesystem.head',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path:  { type: 'string' },
                                                    lines: { type: 'integer' } },
                                      required:   ['path'] },
                     trigger_words: %w[head first lines file]

          def head(path:, lines: 20, **)
            Runners::Shell.execute(command: "head -n #{Integer(lines)} #{Shellwords.shellescape(path)}", cwd: Dir.pwd)
          end

          definition :tail,
                     desc:          'Read the last lines of a file',
                     mcp_prefix:    'exec.filesystem.tail',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path:  { type: 'string' },
                                                    lines: { type: 'integer' } },
                                      required:   ['path'] },
                     trigger_words: %w[tail last lines file]

          def tail(path:, lines: 20, **)
            Runners::Shell.execute(command: "tail -n #{Integer(lines)} #{Shellwords.shellescape(path)}", cwd: Dir.pwd)
          end

          definition :wc,
                     desc:          'Count lines, words, and bytes in a file',
                     mcp_prefix:    'exec.filesystem.wc',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     idempotent:    true,
                     inputs:        { properties: { path: { type: 'string' } }, required: ['path'] },
                     trigger_words: %w[wc count lines words bytes]

          def wc(path:, **)
            Runners::Shell.execute(command: "wc #{Shellwords.shellescape(path)}", cwd: Dir.pwd)
          end

          definition :cp,
                     desc:          'Copy files or directories',
                     mcp_prefix:    'exec.filesystem.cp',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     inputs:        { properties: { source:      { type: 'string' },
                                                    destination: { type: 'string' },
                                                    recursive:   { type: 'boolean' } },
                                      required:   %w[source destination] },
                     trigger_words: %w[copy cp file directory]

          def cp(source:, destination:, recursive: false, **)
            flag = recursive ? ' -R' : ''
            Runners::Shell.execute(
              command: "cp#{flag} #{Shellwords.shellescape(source)} #{Shellwords.shellescape(destination)}",
              cwd:     Dir.pwd
            )
          end

          definition :mv,
                     desc:          'Move or rename files or directories',
                     mcp_prefix:    'exec.filesystem.mv',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :standard,
                     inputs:        { properties: { source:      { type: 'string' },
                                                    destination: { type: 'string' } },
                                      required:   %w[source destination] },
                     trigger_words: %w[move mv rename file directory]

          def mv(source:, destination:, **)
            Runners::Shell.execute(
              command: "mv #{Shellwords.shellescape(source)} #{Shellwords.shellescape(destination)}",
              cwd:     Dir.pwd
            )
          end

          definition :rm,
                     desc:          'Remove a file or directory through the sandbox blocklist',
                     mcp_prefix:    'exec.filesystem.rm',
                     mcp_category:  'exec_filesystem',
                     mcp_tier:      :elevated,
                     inputs:        { properties: { path:      { type: 'string' },
                                                    recursive: { type: 'boolean' },
                                                    force:     { type: 'boolean' } },
                                      required:   ['path'] },
                     trigger_words: %w[remove delete rm file directory]

          def rm(path:, recursive: false, force: false, **)
            flags = []
            flags << 'r' if recursive
            flags << 'f' if force
            flag = flags.empty? ? '' : " -#{flags.join}"
            Runners::Shell.execute(command: "rm#{flag} #{Shellwords.shellescape(path)}", cwd: Dir.pwd)
          end
        end
      end
    end
  end
end
