# frozen_string_literal: true

# This separate --disable-gems process keeps its published JSON wire boundary.
# Legacy isolation grants no additional gem/project reads for codec loading.
# Manifest payloads below use the already declared Legion JSON runtime.
require 'json'
if $PROGRAM_NAME == __FILE__
  $stdin.binmode
  raw = $stdin.read
  input = JSON.parse(raw.force_encoding('UTF-8'), symbolize_names: true)
  if input[:envelope] == 'exec_manifest_v1'
    require 'legion/json'
    class ManifestRubyAdapter
      extend Legion::JSON::Helper

      def self.call(input:, **)
        source_dir = input.fetch(:source_dir)
        source = File.join(source_dir, input.fetch(:entry))
        load source
        receiver = input.fetch(:receiver).split('::').reduce(Object) { |parent, name| parent.const_get(name, false) }
        callable = receiver.public_method(input.fetch(:method))
        location = callable.source_location
        declared = input.fetch(:files).map { |file| File.join(source_dir, file.fetch(:path)) }
        raise 'undeclared callable' unless callable.owner == receiver.singleton_class && location && declared.include?(File.realpath(location.first))

        payload = json_load(input.fetch(:public_input))
        before = Marshal.dump(payload)
        output = callable.call(**payload)
        json_dump({ output: output, unchanged: before == Marshal.dump(payload) })
      end
    end
    $stdout.write(ManifestRubyAdapter.call(input: input))
    exit
  end
  source = File.join(Dir.pwd, 'candidate.rb')
  load source
  module_name = input.fetch(:module_name)
  mod = Object.const_get(module_name, false)
  observations = input.fetch(:payloads).map do |payload|
    before = Marshal.dump(payload)
    output = mod.call(**payload)
    { output: output, unchanged: before == Marshal.dump(payload) }
  end
  $stdout.write(JSON.generate(observations))
end
