# frozen_string_literal: true

module Legion
  module Extensions
    module Exec
      module Helpers
        module ResultParser
          extend self

          def parse_rspec(*legacy, output: nil, **)
            raise ArgumentError, 'expected at most one positional output' if legacy.size > 1

            output = legacy.fetch(0, output)
            examples = 0
            failures = 0
            pending  = 0

            recognized = (match = output.match(/(\d+)\s+examples?,\s+(\d+)\s+failures?/))
            if recognized
              examples = match[1].to_i
              failures = match[2].to_i
            end

            if (match = output.match(/(\d+)\s+pending/))
              pending = match[1].to_i
            end

            outside_errors = output.match?(/[1-9]\d*\s+errors?\s+occurred\s+outside\s+of\s+examples?/)
            { examples: examples, failures: failures, pending: pending,
              passed: !recognized.nil? && failures.zero? && examples > pending && !outside_errors }
          end

          def parse_rubocop(*legacy, output: nil, **)
            raise ArgumentError, 'expected at most one positional output' if legacy.size > 1

            output = legacy.fetch(0, output)
            files    = 0
            offenses = 0

            recognized = (match = output.match(/(\d+)\s+files?\s+inspected,\s+(?:(\d+)\s+offenses?|no offenses?)\s+detected/))
            if recognized
              files    = match[1].to_i
              offenses = match[2].to_i
            end

            { files: files, offenses: offenses, clean: !recognized.nil? && files.positive? && offenses.zero? }
          end

          def parse_git_status(*legacy, output: nil, **)
            raise ArgumentError, 'expected at most one positional output' if legacy.size > 1

            output = legacy.fetch(0, output)
            modified   = []
            untracked  = []
            deleted    = []

            output.each_line do |line|
              next if line.strip.empty?

              code = line[0..1].strip
              file = line[3..].strip

              case code
              when '??'
                untracked << file
              else
                code.include?('D') ? deleted << file : modified << file
              end
            end

            {
              clean:     output.each_line.all? { |line| line.strip.empty? },
              modified:  modified,
              untracked: untracked,
              deleted:   deleted
            }
          end
        end
      end
    end
  end
end
