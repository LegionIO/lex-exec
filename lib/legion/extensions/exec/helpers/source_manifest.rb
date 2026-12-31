# frozen_string_literal: true

require 'digest/sha2'
require 'fileutils'
require 'legion/json'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Local immutable bytes. This class never resolves project references.
        class SourceManifest
          extend Legion::JSON::Helper

          KEYS = %i[schema_version entries source_set_digest entry receiver method calling_convention dependencies].freeze
          ENTRY_KEYS = %i[path role mode byte_length sha256 bytes].freeze
          MODES = [0o644, 0o444].freeze

          attr_reader :document

          def initialize(document:, **)
            @document = document
          end

          def self.digest(value:, **)
            Digest::SHA256.hexdigest(json_dump(value))
          end

          def self.checksum?(value:, **)
            value.is_a?(String) && value.match?(/\A[0-9a-f]{64}\z/)
          end

          def valid?(limits:, adapter:, **)
            return false unless @document.is_a?(Hash) && (@document.keys - [:material_ref]).sort == KEYS.sort
            return false unless @document[:schema_version] == 1 && @document[:calling_convention] == 'keyword'
            return false unless valid_source_entries?(limits: limits, adapter: adapter)
            return false unless valid_callable?(adapter: adapter) && valid_dependencies?

            @document[:source_set_digest] == source_set_digest
          end

          def valid_project?(limits:, **)
            return false unless @document.is_a?(Hash) && @document.keys.sort == %i[dependencies entries schema_version source_set_digest]
            return false unless @document[:schema_version] == 1 && @document[:entries].is_a?(Array)
            return false unless @document[:entries].size.between?(1, limits[:max_files])
            return false unless @document[:entries].all? { |entry| valid_entry?(entry: entry, adapter: 'project') }

            paths = @document[:entries].map { |entry| entry[:path] }
            unique_paths?(paths: paths) && @document[:entries].sum { |entry| entry[:byte_length] } <= limits[:source_bytes] &&
              valid_dependencies? && @document[:source_set_digest] == source_set_digest
          end

          def source_set_digest(**)
            self.class.digest(value: { schema_version: 1, entries: metadata, dependencies: dependencies })
          end

          def implementation_digest(runtime:, **)
            self.class.digest(value: { schema_version: 1, source_set_digest: source_set_digest,
                                       entry: @document[:entry], receiver: @document[:receiver], method: @document[:method],
                                       calling_convention: @document[:calling_convention],
                                       runtime: runtime.slice(:adapter, :executable_sha256, :version) })
          end

          def stage(directory:, **)
            @document[:entries].each do |entry|
              path = File.join(directory, entry[:path])
              FileUtils.mkdir_p(File.dirname(path))
              File.binwrite(path, entry[:bytes])
              File.chmod(0o444, path)
            end
          end

          def unchanged?(directory:, staged: false, **)
            @document[:entries].all? do |entry|
              path = File.join(directory, entry[:path])
              File.file?(path) && !File.symlink?(path) && File.realpath(path) == path &&
                File.size(path) == entry[:byte_length] && (File.stat(path).mode & 0o777) == (staged ? 0o444 : entry[:mode]) &&
                Digest::SHA256.file(path).hexdigest == entry[:sha256]
            end
          end

          def metadata(**)
            @document[:entries].sort_by { |entry| entry[:path].b }.map do |entry|
              entry.slice(:path, :role, :mode, :byte_length, :sha256)
            end
          end

          def valid_source_entries?(limits:, adapter:, **)
            return false unless @document[:entries].is_a?(Array) && @document[:entries].size.between?(1, limits[:max_files])
            return false unless @document[:entries].all? { |entry| valid_entry?(entry: entry, adapter: adapter) }

            paths = @document[:entries].map { |entry| entry[:path] }
            return false unless unique_paths?(paths: paths) && paths.include?(@document[:entry])
            return false if paths.any? { |path| paths.any? { |other| other.start_with?("#{path}/") } }

            @document[:entries].sum { |entry| entry[:byte_length] } <= limits[:source_bytes]
          end

          def dependencies
            @document[:dependencies].sort_by { |dependency| dependency[:name].b }.map { |row| row.slice(:name, :version, :sha256) }
          end

          def valid_entry?(entry:, adapter:, **)
            return false unless entry.is_a?(Hash) && entry.keys.sort == ENTRY_KEYS.sort
            return false unless relative_path?(entry[:path]) && text?(entry[:role]) && MODES.include?(entry[:mode])
            return false unless entry[:bytes].is_a?(String) && entry[:byte_length].is_a?(Integer)
            return false if adapter != 'project' && native_package?(entry: entry)

            entry[:bytes].bytesize == entry[:byte_length] && self.class.checksum?(value: entry[:sha256]) &&
              Digest::SHA256.hexdigest(entry[:bytes]) == entry[:sha256]
          end

          def native_package?(entry:, **)
            entry[:path].match?(/\.(?:so|bundle|dylib|dll|pyd|zip|whl)\z/i) ||
              ["\x7fELF".b, 'MZ'.b, "\xfe\xed\xfa\xce".b, "\xce\xfa\xed\xfe".b,
               "\xfe\xed\xfa\xcf".b, "\xcf\xfa\xed\xfe".b, "\xca\xfe\xba\xbe".b].any? { |magic| entry[:bytes].b.start_with?(magic) }
          end

          def unique_paths?(paths:, **)
            paths.uniq.size == paths.size && paths.map { |path| path.downcase(:fold) }.uniq.size == paths.size
          end

          def relative_path?(path)
            text?(path) && path.unicode_normalize(:nfc) == path && path.bytesize <= 512 && !path.start_with?('/') && !path.include?('\\') &&
              path.split('/', -1).none? { |segment| segment.empty? || %w[. ..].include?(segment) } &&
              !path.match?(/[\x00-\x1f\x7f]/)
          end

          def text?(value)
            value.is_a?(String) && !value.empty? && value.encoding == Encoding::UTF_8 && value.valid_encoding?
          end

          def valid_callable?(adapter:, **)
            receiver = @document[:receiver]
            method = @document[:method]
            return false unless text?(receiver) && text?(method) && method.match?(/\A[a-zA-Z][a-zA-Z0-9_]*[!?]?\z/)

            receiver.match?(adapter == 'ruby' ? /\A[A-Z]\w*(?:::[A-Z]\w*)*\z/ : /\A[a-zA-Z]\w*(?:\.[a-zA-Z]\w*)*\z/)
          end

          def valid_dependency?(row:, **)
            return false unless row.is_a?(Hash) && row.keys.sort == %i[name sha256 version]
            return false unless text?(row[:name]) && text?(row[:version]) && self.class.checksum?(value: row[:sha256])

            entries = metadata.select { |entry| entry[:role] == row[:name] }
            !entries.empty? && row[:sha256] == self.class.digest(value: entries)
          end

          def valid_dependencies?
            rows = @document[:dependencies]
            return false unless rows.is_a?(Array) && rows.size <= @document[:entries].size
            return false unless rows.all? { |row| valid_dependency?(row: row) }
            return false unless rows.map { |row| row[:name] }.uniq.size == rows.size

            (@document[:entries].map { |entry| entry[:role] }.uniq - ['source'] - rows.map { |row| row[:name] }).empty?
          end
        end
      end
    end
  end
end
