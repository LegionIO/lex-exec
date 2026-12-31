# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/exec/helpers/public_call'
require 'open3'
require 'rbconfig'
require 'timeout'

RSpec.describe 'public_call_child entry point' do
  let(:entry) { Legion::Extensions::Exec::Helpers::PublicCall::ENTRY }

  it 'is inert when loaded during extension discovery' do
    read_io, write_io = IO.pipe
    original_stdin = $stdin
    before_constants = Object.constants
    before_methods = Object.private_methods
    $stdin = read_io

    expect { Timeout.timeout(2) { load entry } }.not_to raise_error
    expect(Object.constants).to eq(before_constants)
    expect(Object.private_methods).to eq(before_methods)
  ensure
    $stdin = original_stdin
    read_io&.close
    write_io&.close
  end

  it 'executes when launched as the child process entry point' do
    Dir.mktmpdir('public-call-child-spec-') do |directory|
      File.write(File.join(directory, 'candidate.rb'), <<~RUBY)
        module PublicCallChildFixture
          def self.call(value:, **)
            { received: value }
          end
        end
      RUBY

      input = Legion::JSON.dump({
                                  module_name: 'PublicCallChildFixture',
                                  payloads:    [{ value: { sample: [1, false] } }]
                                })
      stdout, stderr, status = Timeout.timeout(5) do
        Open3.capture3(RbConfig.ruby, entry, chdir: directory, stdin_data: input)
      end

      expect(stderr).to eq('')
      expect(status).to be_success
      expect(Legion::JSON.load(stdout)).to eq(
        [{ output: { received: { sample: [1, false] } }, unchanged: true }]
      )
    end
  end
end
