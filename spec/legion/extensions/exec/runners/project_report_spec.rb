# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Exec::Runners::ProjectReport do
  subject(:runner) { Object.new.extend(described_class) }

  let(:path) { '/private/tmp/approved-project' }
  let(:binding) do
    {
      project_ref: 'project-1', scope_ref: 'scope-1', operation_id: 'verify-1', implementation_ref: 'implementation-1',
      source_set_digest: 'a' * 64, check_contract_ref: 'contract-1', check_contract_digest: 'b' * 64
    }
  end
  let(:executions) do
    [
      { start_id: 'start-rspec', check: 'rspec', started: true, terminal: true },
      { start_id: 'start-rubocop', check: 'rubocop', started: true, terminal: true }
    ]
  end
  let(:report_body) { { success: true, rspec: { parsed: { passed: true } }, rubocop: { parsed: { clean: true } } } }
  let(:report) do
    canonical = { schema_version: 2, **binding, executions: executions, report: report_body }
    canonical.merge(success: true, status: :observed,
                    report_digest: Legion::Extensions::Exec::Helpers::SourceManifest.digest(value: canonical))
  end
  let(:verification) { Legion::Extensions::Exec::Helpers::ProjectVerification.new(path: path) }

  before do
    allow(verification).to receive(:call).with(binding: binding).and_return(report)
    allow(Legion::Extensions::Exec::Helpers::ProjectVerification).to receive(:new).with(path: path).and_return(verification)
  end

  it 'is a registered local-only runner with a public instance operation' do
    expect(described_class.definition_for(:verify)).to include(remote_invocable: false, mcp_exposed: false)
    expect(described_class.public_instance_methods(false)).to include(:verify)
  end

  it 'normalizes a complete bound report without creating a material reference' do
    result = runner.verify(path: path, binding: binding)

    expect(result).to include(success: true, status: :observed, report: report, report_digest: report[:report_digest])
    expect(result[:report_bytes]).to eq(Legion::JSON.dump(report))
    expect(result[:verification_expected]).to eq(
      binding.merge(checks: %w[rspec rubocop], execution_refs: %w[start-rspec start-rubocop], report_digest: report[:report_digest])
    )
    expect(verification).to have_received(:call).once.with(binding: binding)
    expect(result).not_to have_key(:verification_ref)
    expect(result).not_to have_key(:verification_digest)
  end

  it 'preserves a complete failing report as observed evidence' do
    report[:success] = false
    report[:report][:success] = false
    report[:report][:error] = :unverified_checks
    report[:report_digest] = Legion::Extensions::Exec::Helpers::SourceManifest.digest(
      value: report.slice(:schema_version, *described_class::BINDING_KEYS, :executions, :report)
    )

    expect(runner.verify(path: path, binding: binding)).to include(success: true, status: :observed, report: report)
  end

  it 'does not expose unassessed reports as material-ready bytes' do
    report[:status] = :unassessed
    report[:reason] = :source_changed

    result = runner.verify(path: path, binding: binding)

    expect(result).to eq(success: false, status: :unassessed, reason: :source_changed)
  end

  it 'rejects invalid canonical report and execution identities' do
    report[:report_digest] = '0' * 64
    expect(runner.verify(path: path, binding: binding)).to eq(success: false, status: :unassessed, reason: :invalid_report_digest)

    report[:report_digest] = Legion::Extensions::Exec::Helpers::SourceManifest.digest(
      value: report.slice(:schema_version, *described_class::BINDING_KEYS, :executions, :report)
    )
    report[:executions][1][:start_id] = 'start-rspec'
    expect(runner.verify(path: path, binding: binding)).to eq(success: false, status: :unassessed, reason: :invalid_report_binding)
  end

  it 'honors an explicit global Exec disable before constructing the verifier' do
    expect(Legion::Extensions::Exec::Helpers::ProjectVerification).not_to receive(:new)

    result = Legion::Settings.with_overlay(extensions: { exec: { enabled: false } }) do
      runner.verify(path: path, binding: binding)
    end

    expect(result).to eq(success: false, status: :unavailable, reason: :disabled)
  end
end
