# frozen_string_literal: true

require 'strscan'
require 'legion/json'

module Legion
  module Extensions
    module Exec
      module Helpers
        # Reject duplicate object keys while retaining exact root-member bytes.
        # The framework codec remains the JSON decoder.
        class StrictJson
          include Legion::JSON::Helper

          class Invalid < StandardError; end

          attr_reader :members

          def initialize(bytes:, **)
            raise Invalid unless bytes.is_a?(String) && bytes.dup.force_encoding(Encoding::UTF_8).valid_encoding?

            @scan = StringScanner.new(bytes.dup.force_encoding(Encoding::UTF_8))
            @members = {}
          end

          def call(**)
            value(depth: 0)
            whitespace
            raise Invalid unless @scan.eos?

            json_load(@scan.string)
          end

          private

          def whitespace
            @scan.skip(/[ \t\r\n]*/)
          end

          def value(depth:)
            raise Invalid if depth > 100

            whitespace
            if @scan.scan('{')
              object(depth: depth)
            elsif @scan.scan('[')
              array(depth: depth)
            elsif @scan.peek(1) == '"'
              string
            else
              raise Invalid unless @scan.scan(/(?:true|false|null|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)/)
            end
            whitespace
          end

          def object(depth:)
            keys = {}
            whitespace
            return if @scan.scan('}')

            remaining = @scan.string.bytesize
            while remaining.positive?
              remaining -= 1
              whitespace
              key = json_load(string)
              raise Invalid if keys.key?(key)

              keys[key] = true
              whitespace
              raise Invalid unless @scan.scan(':')

              whitespace
              start = @scan.pos
              value(depth: depth + 1)
              @members[key.to_sym] = @scan.string.byteslice(start, @scan.pos - start).sub(/[ \t\r\n]+\z/, '') if depth.zero?
              return if @scan.scan('}')
              raise Invalid unless @scan.scan(',')
            end
            raise Invalid
          end

          def array(depth:)
            whitespace
            return if @scan.scan(']')

            remaining = @scan.string.bytesize
            while remaining.positive?
              remaining -= 1
              value(depth: depth + 1)
              return if @scan.scan(']')
              raise Invalid unless @scan.scan(',')
            end
            raise Invalid
          end

          def string
            @scan.scan(%r{"(?:[^"\\\x00-\x1f]|\\(?:["\\/bfnrt]|u[0-9a-fA-F]{4}))*"}) || (raise Invalid)
          end
        end
      end
    end
  end
end
