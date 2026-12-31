# frozen_string_literal: true

require 'digest/sha2'
require 'tmpdir'
require 'etc'
require 'legion/json'
require 'legion/extensions/exec/version'
require 'legion/extensions/exec/helpers/isolated_ruby'
require 'legion/extensions/exec/helpers/source_manifest'
require 'legion/extensions/exec/helpers/strict_json'
require 'legion/settings/helper'
require 'legion/logging'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Local only. The caller supplies public inputs, never expected results.
        # Both the output and the mutation flag are untrusted observations.
        class PublicCall
          include Legion::JSON::Helper
          include Legion::Settings::Helper
          include Legion::Logging::Helper

          ENTRY = File.expand_path('public_call_child.rb', __dir__)
          SOURCE_BYTES = 65_536
          OUTPUT_BYTES = 1_048_576
          BOOLEAN_VALUES = [true, false].freeze

          def call(source:, module_name:, payloads:, protected_paths: nil, **)
            return { success: false, reason: invalid_reason(source: source, module_name: module_name, payloads: payloads) } unless valid_request?(
              source: source, module_name: module_name, payloads: payloads
            )

            input = json_dump({ module_name: module_name, payloads: payloads })
            result = Dir.mktmpdir('public-call-', Etc.systmpdir) do |dir|
              File.binwrite(File.join(dir, 'candidate.rb'), source)
              Legion::Extensions::Exec::Helpers::IsolatedRuby.new.launch(dir: dir, entry: ENTRY, input: input, load_paths: [dir],
                                                                         timeout: 15, output_bytes: OUTPUT_BYTES,
                                                                         protected_paths: Array(protected_paths))
            end
            return result unless result[:success]

            observations = json_load(result.fetch(:output))
            return { success: false, reason: :invalid_output } unless valid_observations?(observations: observations, count: payloads.size)

            { success: true, observations: observations,
              execution: execution_record(result: result, source: source) }
          rescue Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :public_call_output)
            { success: false, reason: :invalid_output }
          rescue ::JSON::JSONError, ArgumentError, EncodingError => e
            handle_exception(e, level: :warn, operation: :public_call_input)
            { success: false, reason: :invalid_input }
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :public_call_staging)
            { success: false, reason: :staging_failed }
          end

          def call_manifest(manifest:, runtime:, public_input:, input_digest:, protected_paths: [], cancellation: nil, **)
            limits = settings[:isolation]
            return manifest_failure(status: :refused, reason: :invalid_limits) unless valid_limits?(limits: limits)

            source = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: manifest)
            return manifest_failure(status: :refused, reason: :unsupported_manifest) unless source.valid?(limits: limits, adapter: adapter)
            return manifest_failure(status: :refused, reason: :invalid_input) unless valid_manifest_input?(
              bytes: public_input, digest: input_digest, limit: limits[:input_bytes]
            )
            return manifest_failure(status: :unavailable, reason: :runtime_unavailable) unless runtime && runtime == configured_runtime
            return manifest_failure(status: :unavailable, reason: :runtime_unavailable) unless launcher_class.sandbox_available?

            result = nil
            Dir.mktmpdir('manifest-call-', Etc.systmpdir) do |directory|
              source_dir = File.join(File.realpath(directory), 'source')
              Dir.mkdir(source_dir, 0o700)
              source.stage(directory: source_dir)
              input = json_dump({ envelope: 'exec_manifest_v1', source_dir: source_dir,
                                          entry: manifest[:entry], receiver: manifest[:receiver], method: manifest[:method],
                                          files: source.metadata, public_input: public_input })
              result = launcher_class.new.launch(dir: File.realpath(directory), source_dir: source_dir, entry: adapter_entry,
                                                 input: input, runtime: runtime, load_paths: adapter_load_paths(source_dir: source_dir),
                                                 timeout: limits[:timeout_seconds], output_bytes: limits[:output_bytes],
                                                 protected_paths: protected_paths, cancellation: cancellation)
              bind_invocation(result: result, source: source, runtime: runtime, input_digest: input_digest)
              unless source.unchanged?(directory: source_dir, staged: true)
                return manifest_failure(status: :unassessed, reason: :source_changed,
                                        execution: result[:execution])
              end

              unless result[:success]
                status = result[:reason] == :runtime_unavailable ? :unavailable : :unassessed
                return manifest_failure(status: status, reason: result[:reason], execution: result[:execution])
              end

              if Digest::SHA256.file(runtime[:executable]).hexdigest != runtime[:executable_sha256]
                return manifest_failure(status: :unassessed, reason: :runtime_changed, execution: result[:execution])
              end

              manifest_observation(result: result, source: source, runtime: runtime, input_digest: input_digest)
            end
          rescue IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :manifest_call)
            manifest_failure(status: :unassessed, reason: :execution_unavailable, execution: result && result[:execution])
          end

          def adapter = 'ruby'
          def adapter_entry = ENTRY
          def configured_runtime = Legion::Extensions::Exec::Helpers::IsolatedRuby.runtime
          def launcher_class = Legion::Extensions::Exec::Helpers::IsolatedProcess

          def adapter_load_paths(source_dir:, **)
            [source_dir, *Gem.loaded_specs.values_at('legion-json', 'multi_json', 'json').compact.flat_map(&:full_require_paths)]
          end

          def valid_limits?(limits:, **)
            limits.is_a?(Hash) && %i[timeout_seconds output_bytes input_bytes source_bytes max_files].all? do |key|
              max = { timeout_seconds: 30, output_bytes: 1_048_576, input_bytes: 1_048_576, source_bytes: 65_536, max_files: 512 }
              limits[key].is_a?(Integer) && limits[key].positive? && limits[key] <= max[key]
            end
          end

          def valid_manifest_input?(bytes:, digest:, limit:, **)
            return false unless bytes.is_a?(String) && bytes.bytesize <= limit &&
                                Legion::Extensions::Exec::Helpers::SourceManifest.checksum?(value: digest) && Digest::SHA256.hexdigest(bytes) == digest

            Legion::Extensions::Exec::Helpers::StrictJson.new(bytes: bytes).call.is_a?(Hash)
          rescue Legion::Extensions::Exec::Helpers::StrictJson::Invalid, Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :manifest_input)
            false
          end

          def manifest_failure(status:, reason:, execution: nil, **)
            { success: false, status: status, observation: nil,
              execution: execution || { started: false, terminal: false }, reason: reason }
          end

          def bind_invocation(result:, source:, runtime:, input_digest:, **)
            return unless result[:execution] && result[:execution][:started]

            manifest = source.document
            result[:execution][:package_version] = Legion::Extensions::Exec::VERSION
            result[:execution][:invocation] = {
              schema_version: 1, implementation_digest: source.implementation_digest(runtime: runtime),
              source_set_digest: source.source_set_digest, entry: manifest[:entry], receiver: manifest[:receiver],
              method: manifest[:method], calling_convention: manifest[:calling_convention], input_digest: input_digest
            }
          end

          def manifest_observation(result:, source:, runtime:, input_digest:, **)
            decoder = Legion::Extensions::Exec::Helpers::StrictJson.new(bytes: result[:output])
            row = decoder.call
            valid = row.is_a?(Hash) && row.keys.sort == %i[output unchanged] && BOOLEAN_VALUES.include?(row[:unchanged])
            return manifest_failure(status: :unassessed, reason: :invalid_output, execution: result[:execution]) unless valid

            manifest = source.document
            observation = { schema_version: 1, implementation_digest: source.implementation_digest(runtime: runtime),
                            source_set_digest: source.source_set_digest, entry: manifest[:entry], receiver: manifest[:receiver],
                            method: manifest[:method], calling_convention: manifest[:calling_convention], input_digest: input_digest,
                            execution: result[:execution], output: row[:output], unchanged: row[:unchanged],
                            output_digest: Digest::SHA256.hexdigest(decoder.members.fetch(:output)) }
            observation[:raw_string_sha256] = Digest::SHA256.hexdigest(row[:output].encode(Encoding::UTF_8)) if row[:output].is_a?(String)
            observation[:observation_digest] = Legion::Extensions::Exec::Helpers::SourceManifest.digest(value: observation)
            { success: true, status: :observed, observation: observation, execution: result[:execution], reason: nil }
          rescue Legion::Extensions::Exec::Helpers::StrictJson::Invalid, Legion::JSON::ParseError => e
            handle_exception(e, level: :warn, operation: :manifest_output)
            manifest_failure(status: :unassessed, reason: :invalid_output, execution: result[:execution])
          end

          def invalid_reason(source:, module_name:, payloads:, **)
            return :invalid_source unless valid_source?(source)
            return :invalid_module unless valid_module?(module_name)

            :invalid_payloads unless valid_payloads?(payloads)
          end

          def valid_request?(source:, module_name:, payloads:, **)
            valid_source?(source) && valid_module?(module_name) && valid_payloads?(payloads)
          end

          def valid_source?(source)
            source.is_a?(String) && source.bytesize.between?(1, SOURCE_BYTES)
          end

          def valid_module?(module_name)
            module_name.is_a?(String) && /\A[A-Z][A-Za-z0-9_]{0,127}\z/.match?(module_name)
          end

          def valid_payloads?(payloads)
            payloads.is_a?(Array) && payloads.size.between?(1, 1024) && payloads.all?(Hash)
          end

          def valid_observations?(observations:, count:, **)
            observations.is_a?(Array) && observations.size == count && observations.all? do |row|
              row.is_a?(Hash) && row.size == 2 && row.key?(:output) && BOOLEAN_VALUES.include?(row[:unchanged])
            end
          end

          def execution_record(result:, source:, **)
            { boundary: result[:boundary], pid: result[:pid], uid: result[:uid],
              profile_sha256: result[:profile_sha256],
              source_sha256: Digest::SHA256.hexdigest(source),
              protected_paths: result[:protected_paths] }
          end
        end
      end
    end
  end
end
