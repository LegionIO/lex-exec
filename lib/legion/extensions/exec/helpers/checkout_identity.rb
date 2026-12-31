# frozen_string_literal: true

require 'shellwords'
require 'legion/logging'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Local observations. The caller supplies independent repository intent.
        module CheckoutIdentity
          class << self
            include Legion::Logging::Helper

            def capture(workspace_path:, base: 'HEAD', expected_head: nil, **)
              return failure(reason: :invalid_checkout) unless canonical_root?(path: workspace_path) && text?(value: base, limit: 512)
              return failure(reason: :invalid_commit) unless expected_head.nil? || commit?(value: expected_head)

              identity = root_identity(path: workspace_path)
              return failure(reason: :invalid_checkout) unless top_level?(workspace_path: workspace_path)

              observed = read_checkout(workspace_path: workspace_path, base: base)
              return failure(reason: :checkout_unavailable) unless observed
              return failure(reason: :checkout_changed) if expected_head && expected_head != observed[:head]

              ancestor = ancestry_value(workspace_path: workspace_path, base: observed[:base_commit], head: observed[:head])
              return failure(reason: :ancestry_unavailable) if ancestor.nil?
              unless same_checkout?(workspace_path: workspace_path, head: observed[:head], branch: observed[:branch], identity: identity)
                return failure(reason: :checkout_changed)
              end

              { success: true, workspace_path: workspace_path, base: base, **observed, base_ancestor: ancestor }
            rescue IOError, SystemCallError => e
              handle_exception(e, level: :warn, operation: :checkout_identity)
              failure(reason: :checkout_unavailable)
            end

            def repository_identity(url:, path_case_sensitive: true, **)
              return failure(reason: :unsupported_repository_url) unless text?(value: url, limit: 4096)
              return failure(reason: :unsupported_repository_url) unless [true, false].include?(path_case_sensitive)

              parts = url.match(%r{\A(?<transport>https|ssh)://(?:(?<user>[^/@\s]+)@)?(?<authority>[^/@\s]+)/(?<path>[^\s]+)\z}i)
              parts ||= url.match(%r{\A(?<user>[^/@:\s]+)@(?<authority>[^/:@\s]+):(?<path>[^\s]+)\z})
              return failure(reason: :unsupported_repository_url) unless parts

              transport = parts.names.include?('transport') ? parts[:transport].downcase : 'ssh'
              authority = parts[:authority].match(/\A(?<host>[a-zA-Z0-9][a-zA-Z0-9.-]*)(?::(?<port>[0-9]{1,5}))?\z/)
              return failure(reason: :unsupported_repository_url) unless authority

              path = parts[:path].delete_suffix('/')
              path = path.downcase(:fold) unless path_case_sensitive
              path = path.delete_suffix('.git')
              descriptor = { transport: transport, host: authority[:host].downcase,
                             port: if authority[:port]
                                     authority[:port].to_i
                                   else
                                     (transport == 'https' ? 443 : 22)
                                   end,
                             repository_path: path, ssh_user: transport == 'ssh' ? parts[:user] : nil }
              return failure(reason: :unsupported_repository_url) unless valid_repository?(descriptor: descriptor)

              { success: true, **descriptor }
            end

            def push_remote(workspace_path:, expected_head:, destinations:, remote: nil, path_case_sensitive: true, **)
              return failure(reason: :invalid_commit) unless commit?(value: expected_head)
              return failure(reason: :invalid_repository) unless valid_destinations?(destinations: destinations) && [true, false].include?(path_case_sensitive)
              return failure(reason: :invalid_remote) unless remote.nil? || remote_name?(value: remote)

              before = capture(workspace_path: workspace_path, expected_head: expected_head)
              return before unless before[:success]

              selected = registered_remotes(workspace_path: workspace_path, remote: remote)
              return selected unless selected[:success]

              matched = matching_remotes(workspace_path: workspace_path, names: selected[:names], destinations: destinations,
                                         sensitive: path_case_sensitive)
              return matched unless matched[:success]

              matches = matched[:matches]
              return failure(reason: :remote_mismatch) if matches.empty?
              return failure(reason: :remote_ambiguous) unless matches.one?

              after = capture(workspace_path: workspace_path, expected_head: expected_head)
              return failure(reason: :checkout_changed) unless after[:success] && before == after

              { success: true, remote: matches.first }
            rescue IOError, SystemCallError => e
              handle_exception(e, level: :warn, operation: :checkout_push_remote)
              failure(reason: :remote_unavailable)
            end

            def read_checkout(workspace_path:, base:, **)
              head = commit_value(workspace_path: workspace_path, reference: 'HEAD')
              base_commit = commit_value(workspace_path: workspace_path, reference: base)
              branch = value(workspace_path: workspace_path, arguments: %w[branch --show-current], allow_empty: true)
              git_dir = value(workspace_path: workspace_path, arguments: %w[rev-parse --absolute-git-dir])
              status = git(workspace_path: workspace_path, arguments: %w[status --porcelain])
              return unless head && base_commit && branch && git_dir && canonical_root?(path: git_dir) && clean_result?(result: status)

              { git_dir: git_dir, head: head, base_commit: base_commit, branch: branch, clean: status[:stdout].empty? }
            end

            def ancestry_value(workspace_path:, base:, head:, **)
              result = git(workspace_path: workspace_path, arguments: ['merge-base', '--is-ancestor', base, head])
              result[:exit_code].zero? if clean_result?(result: result, exits: [0, 1]) && result[:stdout].empty?
            end

            def registered_remotes(workspace_path:, remote:, **)
              listing = git(workspace_path: workspace_path, arguments: ['remote'])
              return failure(reason: :remote_unavailable) unless clean_result?(result: listing)

              names = listing[:stdout].lines(chomp: true)
              return failure(reason: :remote_unavailable) unless names.size <= 512 && names.uniq == names && names.all? { |name| remote_name?(value: name) }
              return failure(reason: :remote_missing) if names.empty? || (remote && !names.include?(remote))

              { success: true, names: remote ? [remote] : names }
            end

            def matching_remotes(workspace_path:, names:, destinations:, sensitive:, **)
              matches = []
              names.each do |name|
                result = git(workspace_path: workspace_path, arguments: ['remote', 'get-url', '--push', '--all', '--', name])
                return failure(reason: :remote_unavailable) unless clean_result?(result: result)

                urls = result[:stdout].lines(chomp: true)
                return failure(reason: :remote_unavailable) unless urls.size.between?(1, 512)

                actual = urls.map { |url| repository_identity(url: url, path_case_sensitive: sensitive) }
                matches << name if actual.all? do |row|
                  row[:success] && destinations.any? { |expected| repository_matches?(actual: row, expected: expected, sensitive: sensitive) }
                end
              end
              { success: true, matches: matches }
            end

            def valid_destinations?(destinations:, **)
              destinations.is_a?(Array) && destinations.size.between?(1, 16) && destinations.all? do |row|
                row.is_a?(Hash) && (!row.key?(:success) || row[:success] == true) &&
                  (row.keys - [:success]).sort == %i[host port repository_path ssh_user transport] && valid_repository?(descriptor: row)
              end
            end

            def valid_repository?(descriptor:, **)
              host = descriptor[:host]
              path = descriptor[:repository_path]
              %w[https ssh].include?(descriptor[:transport]) && text?(value: host, limit: 253) && host == host.downcase &&
                host.split('.', -1).all? { |part| part.match?(/\A[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\z/) } &&
                descriptor[:port].is_a?(Integer) && descriptor[:port].between?(1, 65_535) &&
                text?(value: path, limit: 512) && path.unicode_normalize(:nfc) == path && !path.match?(/[\s\\?#%]/) &&
                path.split('/', -1).none? { |part| part.empty? || %w[. ..].include?(part) } &&
                valid_user?(descriptor: descriptor)
            end

            def valid_user?(descriptor:, **)
              user = descriptor[:ssh_user]
              descriptor[:transport] == 'https' ? user.nil? : text?(value: user, limit: 128) && !user.match?(%r{[\s/:@]})
            end

            def repository_matches?(actual:, expected:, sensitive:, **)
              fields = %i[transport host port ssh_user]
              return false unless actual.values_at(*fields) == expected.values_at(*fields)

              if sensitive
                actual[:repository_path] == expected[:repository_path]
              else
                actual[:repository_path].downcase(:fold) == expected[:repository_path].downcase(:fold)
              end
            end

            def text?(value:, limit:, **)
              value.is_a?(String) && value.encoding == Encoding::UTF_8 && value.valid_encoding? && value.bytesize.between?(1, limit) &&
                !value.match?(/[\x00-\x1f\x7f]/)
            end

            def remote_name?(value:, **)
              text?(value: value, limit: 256) && !value.match?(/\s/) && !value.start_with?('-')
            end

            def canonical_root?(path:, **)
              text?(value: path, limit: 4096) && path.start_with?('/') && path != '/' && File.directory?(path) &&
                !File.symlink?(path) && File.realpath(path) == path
            end

            def root_identity(path:, **)
              stat = File.stat(path)
              [stat.dev, stat.ino]
            end

            def top_level?(workspace_path:, **)
              value(workspace_path: workspace_path, arguments: %w[rev-parse --show-toplevel]) == workspace_path
            end

            def same_checkout?(workspace_path:, head:, branch:, identity:, **)
              canonical_root?(path: workspace_path) && root_identity(path: workspace_path) == identity && top_level?(workspace_path: workspace_path) &&
                commit_value(workspace_path: workspace_path, reference: 'HEAD') == head &&
                value(workspace_path: workspace_path, arguments: %w[branch --show-current], allow_empty: true) == branch
            end

            def commit?(value:, **)
              value.is_a?(String) && value.match?(/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/)
            end

            def commit_value(workspace_path:, reference:, **)
              result = value(workspace_path: workspace_path, arguments: ['rev-parse', '--verify', '--end-of-options', "#{reference}^{commit}"])
              result if commit?(value: result)
            end

            def value(workspace_path:, arguments:, allow_empty: false, **)
              result = git(workspace_path: workspace_path, arguments: arguments)
              return unless clean_result?(result: result)

              output = result[:stdout].delete_suffix("\n")
              output if (allow_empty && output.empty?) || text?(value: output, limit: 4096)
            end

            def git(workspace_path:, arguments:, **)
              Legion::Extensions::Exec::Runners::Shell.execute(command: Shellwords.join(['git', *arguments]), cwd: workspace_path)
            end

            def clean_result?(result:, exits: [0], **)
              result.is_a?(Hash) && result[:exit_code].is_a?(Integer) && result[:success] == result[:exit_code].zero? && exits.include?(result[:exit_code]) &&
                result[:truncated] == false && result[:stdout].is_a?(String)
            end

            def failure(reason:, **)
              { success: false, reason: reason }
            end
          end
        end
      end
    end
  end
end
