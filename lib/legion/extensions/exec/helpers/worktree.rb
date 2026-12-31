# frozen_string_literal: true

require 'open3'
require 'fileutils'
require 'legion/logging/helper'
require 'legion/settings/helper'
require 'legion/extensions/exec/helpers/source_manifest'

module Legion
  module Extensions
    module Exec
      module Helpers
        module Worktree
          class << self
            include Legion::Logging::Helper
            include Legion::Settings::Helper

            def create(task_id:, branch: nil, base_ref: 'HEAD', repo_path: nil, **)
              branch ||= "legion/#{task_id}"
              path = worktree_path(task_id)
              return { success: false, reason: :already_exists } if Dir.exist?(path)

              FileUtils.mkdir_p(File.dirname(path))
              args = ['git', 'worktree', 'add', path, '-b', branch, base_ref]
              opts = repo_path ? { chdir: repo_path } : {}
              _stdout, stderr, status = Open3.capture3(*args, **opts)
              if status.success?
                { success: true, path: path, branch: branch }
              else
                { success: false, reason: :git_error, message: stderr.strip }
              end
            rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES => e
              handle_exception(e, level: :warn, operation: :create_worktree)
              { success: false, reason: :invalid_repo_path, message: e.message }
            end

            def remove(task_id:, repo_path: nil, **)
              path = worktree_path(task_id)
              return { success: false, reason: :not_found } unless Dir.exist?(path)

              args = ['git', 'worktree', 'remove', path, '--force']
              opts = repo_path ? { chdir: repo_path } : {}
              _stdout, stderr, status = Open3.capture3(*args, **opts)
              if status.success?
                { success: true }
              else
                { success: false, reason: :git_error, message: stderr.strip }
              end
            rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES => e
              handle_exception(e, level: :warn, operation: :remove_worktree)
              { success: false, reason: :invalid_repo_path, message: e.message }
            end

            def list(repo_path: nil, **)
              args = ['git', 'worktree', 'list', '--porcelain']
              opts = repo_path ? { chdir: repo_path } : {}
              stdout, stderr, status = Open3.capture3(*args, **opts)
              if status.success?
                worktrees = parse_worktree_list(stdout)
                { success: true, worktrees: worktrees }
              else
                { success: false, reason: :git_error, message: stderr.strip }
              end
            rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES => e
              handle_exception(e, level: :warn, operation: :list_worktrees)
              { success: false, reason: :invalid_repo_path, message: e.message }
            end

            def worktree_path(*legacy, task_id: nil, **)
              raise ArgumentError, 'expected at most one positional task ID' if legacy.size > 1

              task_id = path_component(value: legacy.fetch(0, task_id))
              # Published cross-owner options remain optional compatibility inputs.
              base = Legion::Settings.dig(:fleet, :workspace, :worktree_base) || Legion::Settings.dig(:worktree, :base_dir)
              File.join(base || File.expand_path(settings[:worktree][:base_dir], Dir.pwd), task_id.to_s)
            end

            def path_component(value:, **)
              component = value.to_s.dup.force_encoding(Encoding::UTF_8)
              manifest = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: {})
              unless component.bytesize <= 255 && !component.include?('/') && manifest.relative_path?(component)
                raise ArgumentError, 'workspace identifier must be one normalized relative path component'
              end

              component
            end

            def parse_worktree_list(output)
              output.split("\n\n").filter_map do |block|
                lines = block.strip.split("\n")
                next if lines.empty?

                path = lines.find { |l| l.start_with?('worktree ') }&.sub('worktree ', '')
                branch = lines.find { |l| l.start_with?('branch ') }&.sub('branch ', '')
                { path: path, branch: branch } if path
              end
            end
          end
        end
      end
    end
  end
end
