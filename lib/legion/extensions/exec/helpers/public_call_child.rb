# frozen_string_literal: true

require 'json'
if $PROGRAM_NAME == __FILE__
  $stdin.binmode
  raw = $stdin.read
  input = JSON.parse(raw.force_encoding('UTF-8'), symbolize_names: true)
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
