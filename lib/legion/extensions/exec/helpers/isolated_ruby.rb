# frozen_string_literal: true

require 'legion/extensions/exec/helpers/isolated_process'

module Legion
  module Extensions
    module Exec
      module Helpers
        class IsolatedRuby < Legion::Extensions::Exec::Helpers::IsolatedProcess
          def self.runtime(**)
            roots = [RbConfig::CONFIG['rubylibdir'], RbConfig::CONFIG['rubyarchdir'], *LIBRARY_DEPS]
            library = File.join(RbConfig::CONFIG['libdir'], RbConfig::CONFIG['LIBRUBY_SO'])
            roots << library if File.file?(library)
            { adapter: 'ruby', executable: File.realpath(RUBY), executable_sha256: Digest::SHA256.file(RUBY).hexdigest,
              version: RUBY_VERSION, read_roots: roots.map { |path| File.realpath(path) }.uniq.sort }
          end

          def launch(dir:, entry:, input:, load_paths:, timeout:, output_bytes:, protected_paths: [], **)
            result = super(dir: dir, entry: entry, input: input, load_paths: load_paths, timeout: timeout,
                           output_bytes: output_bytes, protected_paths: protected_paths)
            result.except(:execution)
          end
        end
      end
    end
  end
end
