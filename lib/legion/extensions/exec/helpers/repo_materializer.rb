# frozen_string_literal: true

require 'fileutils'
require 'legion/logging/helper'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Exec
      module Helpers
        module RepoMaterializer
          class << self
            include Legion::Logging::Helper
            include Legion::Settings::Helper

            def materialize(work_item:, credential_provider: nil, **)
              log.info 'operation=materialize_repository status=started'
              strategy = resolve_strategy
              case strategy
              when :clone
                materialize_via_clone(work_item: work_item, credential_provider: credential_provider)
              else
                { success: false, error: "Unknown strategy: #{strategy}" }
              end
            end

            def release(work_item:, **)
              repo_path = build_repo_path(work_item)
              Legion::Extensions::Exec::Helpers::Worktree.remove(task_id: work_item[:task_id], repo_path: repo_path)
            end

            def resolve_strategy
              raw = Legion::Settings.dig(:fleet, :materialization, :strategy)
              (raw || settings[:materialization][:strategy]).to_sym
            end

            def materialize_via_clone(work_item:, credential_provider:, **)
              repo_path = build_repo_path(work_item)
              url = apply_credentials(url: work_item[:repo_url], credential_provider: credential_provider)
              depth = Legion::Settings.dig(:fleet, :git, :depth) || settings[:git][:depth]

              begin
                ::FileUtils.mkdir_p(::File.dirname(repo_path))
              rescue IOError, SystemCallError => e
                handle_exception(e, level: :warn, operation: :materialize_repository_directory)
                return { success: false, reason: :mkdir_failed, error: e.message }
              end

              clone_result = Legion::Extensions::Exec::Runners::Git.clone(url: url, path: repo_path, depth: depth)
              unless clone_result[:success]
                return {
                  success:      false,
                  error:        clone_result[:stderr] || clone_result[:reason] || clone_result[:error],
                  reason:       clone_result[:reason],
                  stderr:       clone_result[:stderr],
                  clone_result: clone_result
                }
              end

              worktree_result = Legion::Extensions::Exec::Helpers::Worktree.create(
                task_id:   work_item[:task_id],
                branch:    work_item[:branch],
                base_ref:  work_item[:base_ref] || 'HEAD',
                repo_path: repo_path
              )
              return { success: false, error: worktree_result[:message] } unless worktree_result[:success]

              log.info 'operation=materialize_repository status=completed'
              { success: true, workspace_path: worktree_result[:path], branch: worktree_result[:branch], repo_path: repo_path }
            end

            def apply_credentials(url:, credential_provider:, **)
              return url unless credential_provider

              result = credential_provider.call(url)
              raise ArgumentError, 'credential_provider must return a non-empty String URL' unless result.is_a?(String) && !result.empty?

              result
            end

            def build_repo_path(work_item)
              base = Legion::Settings.dig(:fleet, :workspace, :repo_base)
              base ||= settings[:materialization][:repo_base]
              repo_name = Legion::Extensions::Exec::Helpers::Worktree.path_component(value: ::File.basename(work_item[:repo_url], '.git'))
              task_id = Legion::Extensions::Exec::Helpers::Worktree.path_component(value: work_item[:task_id])
              ::File.join(base, task_id, repo_name)
            end
          end
        end
      end
    end
  end
end
