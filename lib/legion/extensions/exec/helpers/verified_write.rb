# frozen_string_literal: true

require 'tempfile'
require 'legion/logging'
require 'legion/settings/helper'
require 'legion/extensions/exec/helpers/source_manifest'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Local callers establish approval and exclusive workspace custody.
        # This verifies one file, not authorization or an atomic batch of edits.
        module VerifiedWrite
          METADATA_DIRECTORIES = %w[.git .hg .svn].freeze

          class << self
            include Legion::Logging::Helper
            include Legion::Settings::Helper

            def write(workspace_path:, path:, content:, expected_sha256:, **)
              log.debug 'operation=verified_write status=started'
              context = { changed: false, created: [] }
              return failure(path: path, error: :invalid_write) unless valid_write?(path: path, content: content, expected: expected_sha256)
              return failure(path: path, error: :invalid_workspace) unless safe_directory?(path: workspace_path)

              path = path.dup.freeze
              context.merge!(write_context(workspace_path: workspace_path, path: path, content: content))
              return failure(path: path, error: :unsafe_path) unless safe_parents?(parents: context[:parents], allow_missing: true)

              before = target_state(path: context[:target])
              return failure(path: path, error: before[:error]) if before[:error]
              return receipt(path: path, state: before, changed: false) if before[:sha256] == Digest::SHA256.hexdigest(context[:content])
              return failure(path: path, error: :conflict) unless before[:sha256] == expected_sha256

              stage_write(context: context, before: before)
            rescue IOError, SystemCallError => e
              handle_exception(e, level: :warn, operation: :verified_write)
              failure(path: path, error: :write_unavailable, changed: context[:changed])
            ensure
              remove_empty_parents(created: context[:created]) unless context[:changed]
            end

            def write_context(workspace_path:, path:, content:, **)
              { workspace: workspace_path.dup.freeze, path: path, content: content.dup.freeze,
                root_identity: directory_identity(path: workspace_path), target: File.join(workspace_path, path),
                parents: parent_paths(root: workspace_path, path: path) }
            end

            def create_parents(context:, **)
              context[:parents].each do |parent|
                next if entry?(path: parent)

                Dir.mkdir(parent, 0o755)
                context[:created] << [parent, directory_identity(path: parent)]
              end
            end

            def stage_write(context:, before:, **)
              create_parents(context: context)
              Tempfile.create('.exec-write-', File.dirname(context[:target]), mode: File::BINARY) do |temporary|
                temporary.binmode
                temporary.write(context[:content])
                temporary.flush
                temporary.fsync
                temporary.rewind
                return failure(path: context[:path], error: :staging_failed) unless temporary.read == context[:content].b

                temporary.chown(::Process.euid, before[:gid]) if before[:exists]
                temporary.chmod(before.fetch(:mode, 0o644))
                unless workspace_unchanged?(context: context) && target_state(path: context[:target]) == before
                  return failure(path: context[:path], error: :conflict)
                end

                replace_file(context: context, before: before, temporary: temporary)
                after = target_state(path: context[:target])
                unless workspace_unchanged?(context: context) && matches_output?(context: context, before: before, after: after)
                  return failure(path: context[:path], error: :readback_failed, changed: true)
                end

                receipt(path: context[:path], state: after, changed: true)
              end
            end

            def replace_file(context:, before:, temporary:, **)
              if before[:exists]
                File.rename(temporary.path, context[:target])
                context[:changed] = true
              else
                File.link(temporary.path, context[:target])
                context[:changed] = true
                File.unlink(temporary.path)
              end
            end

            def safe_parents?(parents:, allow_missing: false, **)
              parents.all? { |parent| (allow_missing && !entry?(path: parent)) || safe_directory?(path: parent) }
            end

            def workspace_unchanged?(context:, **)
              safe_directory?(path: context[:workspace]) && directory_identity(path: context[:workspace]) == context[:root_identity] &&
                safe_parents?(parents: context[:parents])
            end

            def matches_output?(context:, before:, after:, **)
              after[:sha256] == Digest::SHA256.hexdigest(context[:content]) && after[:byte_length] == context[:content].bytesize &&
                after[:mode] == before.fetch(:mode, 0o644) && (!before[:exists] || after[:gid] == before[:gid])
            end

            def valid_write?(path:, content:, expected:, **)
              return false unless path.is_a?(String) && content.is_a?(String) &&
                                  (expected.nil? || Legion::Extensions::Exec::Helpers::SourceManifest.checksum?(value: expected))

              limits = settings[:isolation]
              return false unless limits[:source_bytes].is_a?(Integer) && limits[:source_bytes].between?(1, 65_536) &&
                                  limits[:max_files].is_a?(Integer) && limits[:max_files].between?(1, 512)
              return false if content.bytesize > limits[:source_bytes]

              entry = { path: path, role: 'source', mode: 0o644, byte_length: content.bytesize,
                        sha256: Digest::SHA256.hexdigest(content), bytes: content }
              document = { schema_version: 1, entries: [entry], dependencies: [] }
              manifest = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: document)
              document[:source_set_digest] = manifest.source_set_digest
              manifest.valid_project?(limits: limits) && path.split('/').none? { |part| METADATA_DIRECTORIES.include?(part.downcase(:fold)) }
            end

            def safe_directory?(path:, **)
              return false unless path.is_a?(String) && path.encoding == Encoding::UTF_8 && path.valid_encoding? &&
                                  path.start_with?('/') && path != '/' && !path.include?("\0")
              return false unless File.directory?(path) && !File.symlink?(path) && File.realpath(path) == path

              File.stat(path).owned?
            end

            def directory_identity(path:, **)
              stat = File.lstat(path)
              [stat.dev, stat.ino]
            end

            def parent_paths(root:, path:, **)
              parts = path.split('/')[0...-1]
              parts.each_index.map { |index| File.join(root, *parts[0..index]) }
            end

            def entry?(path:, **)
              File.exist?(path) || File.symlink?(path)
            end

            def target_state(path:, **)
              return { exists: false } unless entry?(path: path)

              stat = File.lstat(path)
              return { error: :unsafe_target } unless stat.file? && !stat.symlink? && stat.nlink == 1 && stat.owned? &&
                                                      stat.size <= settings[:isolation][:source_bytes] && File.realpath(path) == path

              File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
                file.binmode
                return { error: :conflict } unless stat_identity(stat: file.stat) == stat_identity(stat: stat)

                bytes = file.read(settings[:isolation][:source_bytes] + 1) || ''.b
                return { error: :conflict } unless stat_identity(stat: file.stat) == stat_identity(stat: stat) && bytes.bytesize == stat.size

                { exists: true, identity: stat_identity(stat: stat), byte_length: bytes.bytesize,
                  sha256: Digest::SHA256.hexdigest(bytes), mode: stat.mode & 0o7777, gid: stat.gid }
              end
            end

            def stat_identity(stat:, **)
              [stat.dev, stat.ino, stat.mode, stat.uid, stat.gid, stat.nlink, stat.size, stat.mtime, stat.ctime]
            end

            def receipt(path:, state:, changed:, **)
              log.debug "operation=verified_write status=verified changed=#{changed} byte_length=#{state[:byte_length]}"
              { success: true, path: path, byte_length: state[:byte_length], sha256: state[:sha256], changed: changed }
            end

            def failure(path:, error:, changed: false, **)
              log.warn "operation=verified_write status=refused reason=#{error} changed=#{changed}"
              { success: false, path: path, error: error, changed: changed }
            end

            def remove_empty_parents(created:, **)
              created.reverse_each do |path, identity|
                next unless safe_directory?(path: path) && directory_identity(path: path) == identity && Dir.empty?(path)

                Dir.rmdir(path)
              end
            rescue IOError, SystemCallError => e
              handle_exception(e, level: :warn, operation: :verified_write_cleanup)
            end
          end
        end
      end
    end
  end
end
