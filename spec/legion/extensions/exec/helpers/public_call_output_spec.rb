# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/exec/helpers/public_call'

RSpec.describe Legion::Extensions::Exec::Helpers::PublicCall, 'isolated observations' do
  subject(:public_call) { described_class.new }

  let(:launcher) { instance_double(Legion::Extensions::Exec::Helpers::IsolatedRuby) }
  let(:execution) do
    { boundary: :seatbelt, pid: 1234, uid: 1000, profile_sha256: 'a' * 64,
      source_sha256: Digest::SHA256.hexdigest(source), protected_paths: [] }
  end
  let(:source) { 'module PublicFixture; def self.call(**); nil; end; end' }
  let(:rows) { [{ output: { sample: [1, false] }, unchanged: true }] }

  before do
    allow(Legion::Extensions::Exec::Helpers::IsolatedRuby).to receive(:new).and_return(launcher)
    allow(launcher).to receive(:launch) { execution.merge(success: true, output: Legion::JSON.dump(rows)) }
  end

  it 'retains only measured observations and the launcher execution receipt' do
    result = public_call.call(source: source, module_name: 'PublicFixture', payloads: [{}])

    expect(result).to eq(success: true, observations: rows, execution: execution)
    expect(launcher).to have_received(:launch).with(hash_including(timeout: 15, protected_paths: []))
  end

  it 'rejects a result with a different observation count' do
    result = public_call.call(source: source, module_name: 'PublicFixture', payloads: [{}, {}])

    expect(result).to eq(success: false, reason: :invalid_output)
  end

  it 'rejects forged extra observation fields' do
    rows.first[:approved] = true
    result = public_call.call(source: source, module_name: 'PublicFixture', payloads: [{}])

    expect(result).to eq(success: false, reason: :invalid_output)
  end

  it 'propagates unavailable isolation without producing observations' do
    allow(launcher).to receive(:launch).and_return(success: false, reason: :isolation_unavailable)
    result = public_call.call(source: source, module_name: 'PublicFixture', payloads: [{}])

    expect(result).to eq(success: false, reason: :isolation_unavailable)
  end
end
