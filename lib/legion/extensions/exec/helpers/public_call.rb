# frozen_string_literal: true

require 'digest/sha2'
require 'tmpdir'
require 'etc'
require 'legion/json'
require_relative 'isolated_ruby'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Local only. The caller supplies public inputs, never expected results.
        # Both the output and the mutation flag are untrusted observations.
        class PublicCall
          include Legion::JSON::Helper

          ENTRY = File.expand_path('public_call_child.rb', __dir__)
          SOURCE_BYTES = 65_536
          OUTPUT_BYTES = 1_048_576
          BOOLEAN_VALUES = [true, false].freeze

          def call(source:, module_name:, payloads:, protected_paths: nil)
            return { success: false, reason: invalid_reason(source: source, module_name: module_name, payloads: payloads) } unless valid_request?(
              source: source, module_name: module_name, payloads: payloads
            )

            input = json_generate({ module_name: module_name, payloads: payloads })
            result = Dir.mktmpdir('public-call-', Etc.systmpdir) do |dir|
              File.binwrite(File.join(dir, 'candidate.rb'), source)
              IsolatedRuby.new.launch(dir: dir, entry: ENTRY, input: input, load_paths: [dir],
                                      timeout: 15, output_bytes: OUTPUT_BYTES,
                                      protected_paths: Array(protected_paths))
            end
            return result unless result[:success]

            observations = json_parse(result.fetch(:output))
            return { success: false, reason: :invalid_output } unless valid_observations?(observations: observations, count: payloads.size)

            { success: true, observations: observations,
              execution: execution_record(result: result, source: source) }
          rescue Legion::JSON::ParseError => e
            warn "operation=public_call reason=invalid_output error=#{e.class}"
            { success: false, reason: :invalid_output }
          rescue ::JSON::JSONError, ArgumentError, EncodingError => e
            warn "operation=public_call reason=invalid_input error=#{e.class}"
            { success: false, reason: :invalid_input }
          rescue IOError, SystemCallError => e
            warn "operation=public_call reason=staging_failed error=#{e.class}"
            { success: false, reason: :staging_failed }
          end

          private

          def invalid_reason(source:, module_name:, payloads:)
            return :invalid_source unless valid_source?(source)
            return :invalid_module unless valid_module?(module_name)

            :invalid_payloads unless valid_payloads?(payloads)
          end

          def valid_request?(source:, module_name:, payloads:)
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

          def valid_observations?(observations:, count:)
            observations.is_a?(Array) && observations.size == count && observations.all? do |row|
              row.is_a?(Hash) && row.size == 2 && row.key?(:output) && BOOLEAN_VALUES.include?(row[:unchanged])
            end
          end

          def execution_record(result:, source:)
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
