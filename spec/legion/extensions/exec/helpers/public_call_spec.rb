# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/exec/helpers/public_call'

RSpec.describe Legion::Extensions::Exec::Helpers::PublicCall do
  subject(:public_call) { described_class.new }

  let(:source) { 'module PublicCallFixture; def self.call(value:, **); value; end; end' }
  let(:payloads) { [{ value: { sample: [1, false] } }] }

  it 'returns observations from the exact public fixture' do
    result = public_call.call(source: source, module_name: 'PublicCallFixture', payloads: payloads)

    expect(result).to eq(success: true, observations: [{ output: { sample: [1, false] }, unchanged: true }])
  end

  it 'rejects source that exceeds the boundary' do
    result = public_call.call(source: 'x' * 65_537, module_name: 'PublicCallFixture', payloads: payloads)

    expect(result).to eq(success: false, reason: :invalid_source)
  end

  it 'rejects an unavailable native isolation runtime' do
    allow(Legion::Extensions::Exec::Helpers::IsolatedRuby).to receive(:available?).and_return(false)

    result = public_call.call(source: source, module_name: 'PublicCallFixture', payloads: payloads)

    expect(result).to eq(success: false, reason: :isolation_unavailable)
  end

  it 'rejects child output over the boundary' do
    source = <<~RUBY
      module PublicCallFixture
        def self.call(**)
          'x' * 2_000_000
        end
      end
    RUBY

    result = public_call.call(source: source, module_name: 'PublicCallFixture', payloads: [{}])

    expect(result).to eq(success: false, reason: :output_limit)
  end
end
