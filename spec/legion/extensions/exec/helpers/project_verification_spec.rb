# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe Legion::Extensions::Exec::Helpers::ProjectVerification do
  let(:runner) { Legion::Extensions::Exec::Runners::Bundler }
  let(:client) { Legion::Extensions::Exec::Client.new(base_path: @project) }
  let(:suite) do
    { summary:  { example_count: 2, failure_count: 0, pending_count: 1, errors_outside_of_examples_count: 0 },
      examples: [{ status: 'passed' }, { status: 'pending' }] }
  end
  let(:lint) do
    { summary: { target_file_count: 1, inspected_file_count: 1, offense_count: 0 }, files: [{ offenses: [] }] }
  end
  let(:exit_code) { 0 }
  let(:status) { instance_double(Process::Status, success?: exit_code.zero?, exited?: true, exitstatus: exit_code) }
  let(:waiter) { double('owned process', pid: 123, join: true, value: status) }
  let(:commands) { [] }
  let(:policy) { { remote_invocable: true, mcp_tools: true } }

  around do |example|
    Dir.mktmpdir('project with spaces') do |dir|
      @project = File.realpath(dir)
      %w[Gemfile Gemfile.lock].each { |entry| File.write(File.join(@project, entry), '') }
      Legion::Settings.with_overlay(extensions: { exec: policy }) { example.run }
    end
  end

  before do
    allow(Process).to receive(:spawn) do |env, _ruby, _bundle, *args, **opts|
      commands << args
      expect(opts).to include(chdir: @project, pgroup: true, unsetenv_others: true, close_others: true)
      expect(env.fetch('BUNDLE_GEMFILE')).to eq(File.join(@project, 'Gemfile'))
      expect(env).to include('BUNDLE_FROZEN' => 'true', 'BUNDLE_AUTO_INSTALL' => 'false')
      expect(env).not_to have_key('BUNDLE_LOCKFILE')
      expect(env.fetch('HOME')).to start_with(File.join(@project, 'tmp/'))
      file = args.fetch(args.index('--out') + 1)
      data = args[1] == 'rspec' ? suite : lint
      File.binwrite(file, Legion::JSON.dump(data)) if data
      123
    end
    allow(Process).to receive(:detach).with(123).and_return(waiter)
  end

  it 'uses the full project checks and discards only its own report directory' do
    result = client.verify_project(extra: true, command: 'ignored')
    expect(result).to include(success: true)
    expect(result.dig(:rspec, :parsed)).to eq(examples: 2, passed: true, failures: 0, pending: 1, errors_outside_of_examples: 0)
    expect(result.dig(:rubocop, :parsed)).to eq(files: 1, offenses: 0, clean: true)
    expect(commands.map { |cmd| cmd.first(2) }).to eq([%w[exec rspec], %w[exec rubocop]])
    expect(Dir.children(File.join(@project, 'tmp'))).to be_empty
  end

  it 'keeps this operation out of remote and MCP exposure while allowing approved local verification' do
    expect(runner.definition_for(:verify_project)).to include(mcp_exposed: false, remote_invocable: false)
    expect(client.verify_project).to include(success: true)
    expect(commands.map { |cmd| cmd.first(2) }).to eq([%w[exec rspec], %w[exec rubocop]])
  end

  it 'refuses local verification when Exec is explicitly disabled' do
    result = Legion::Settings.with_overlay(extensions: { exec: { enabled: false, remote_invocable: true, mcp_tools: true } }) do
      client.verify_project
    end

    expect(result).to eq(success: false, error: :disabled)
    expect(commands).to be_empty
  end

  it 'requires a project with installed, locked dependencies' do
    File.rename(File.join(@project, 'Gemfile.lock'), File.join(@project, 'unused.lock'))
    expect(client.verify_project).to eq(success: false, error: :invalid_project)
    expect(commands).to be_empty
  end

  it 'rejects empty, all pending, contradictory and outside-example errors' do
    suite[:summary][:errors_outside_of_examples_count] = 1
    expect(client.verify_project).to include(success: false)
    suite[:summary].merge!(errors_outside_of_examples_count: 0, pending_count: 2)
    expect(client.verify_project).to include(success: false, error: :invalid_report)
    suite[:examples].first[:status] = 'pending'
    expect(client.verify_project).to include(success: false, error: :unverified_checks)
    suite[:summary].merge!(example_count: 0, pending_count: 0)
    suite[:examples] = []
    expect(client.verify_project).to include(success: false, error: :unverified_checks)
    expect(commands.map { |cmd| cmd[1] }.uniq).to eq(['rspec'])
  end

  it 'requires inspected files and checks their offenses' do
    lint[:summary][:target_file_count] = 2
    expect(client.verify_project).to include(success: false)
    lint[:summary].merge!(target_file_count: 1, offense_count: 1)
    FileUtils.mkdir_p(File.join(@project, 'lib'))
    File.write(File.join(@project, 'lib', 'generated.rb'), "# generated fixture\n")
    lint[:files].first[:path] = 'lib/generated.rb'
    lint[:files].first[:offenses] << {
      severity: 'convention', cop_name: 'Layout/LineLength', location: { start_line: 7, start_column: 9 }, message: 'private detail'
    }
    result = client.verify_project
    expect(result).to include(success: false)
    expect(result.dig(:rubocop, :parsed, :offense_locations)).to eq(
      [{ path: 'lib/generated.rb', cop_name: 'Layout/LineLength', line: 7, column: 9, severity: 'convention' }]
    )
    lint[:summary].merge!(target_file_count: 0, inspected_file_count: 0, offense_count: 0)
    lint[:files] = []
    expect(client.verify_project).to include(success: false)
  end

  it 'rejects a nonzero exit even with a passing summary' do
    allow(status).to receive_messages(exitstatus: 1, success?: false)
    expect(client.verify_project).to include(success: false, error: :unverified_checks)
    expect(commands.size).to eq(1)
  end

  it 'does not trust a pre-existing or missing result file' do
    FileUtils.mkdir_p(File.join(@project, 'tmp'))
    File.write(File.join(@project, 'tmp', 'rspec_results.json'), Legion::JSON.dump(suite))
    allow(Process).to receive(:spawn).and_return(123)
    expect(client.verify_project).to include(success: false, error: :invalid_report)
  end

  it 'terminates and reaps the owned check group when its deadline expires' do
    allow(waiter).to receive(:join).with(kind_of(Numeric)).and_return(nil)
    expect(Process).to receive(:kill).with('KILL', -123)
    expect(waiter).to receive(:join).with(no_args)
    expect(client.verify_project).to include(success: false, error: :timeout)
    expect(commands.size).to eq(1)
  end

  context 'with an explicit trusted source/check binding' do
    let(:status) { instance_double(Process::Status, success?: true, exited?: true, exitstatus: 0, termsig: nil) }
    let(:source_set) do
      path = 'Gemfile'
      bytes = File.binread(File.join(@project, path))
      document = { schema_version: 1, entries: [{ path: path, role: 'source', mode: 0o644, byte_length: bytes.bytesize,
                                                sha256: Digest::SHA256.hexdigest(bytes), bytes: bytes }],
                   dependencies: [], source_set_digest: nil }
      document[:source_set_digest] = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: document).source_set_digest
      document
    end
    let(:binding) do
      contract = Legion::JSON.dump({ schema_version: 1, checks: %w[rspec rubocop],
                                     rspec_example_ids: %w[./spec/fixture_spec.rb[1:1] ./spec/fixture_spec.rb[1:2]], rubocop_paths: ['fixture.rb'] })
      { project_ref: 'project', scope_ref: 'scope', operation_id: 'check', implementation_ref: 'artifact',
        source_set_digest: source_set[:source_set_digest], manifest: source_set, check_contract_ref: 'contract',
        check_contract_digest: Digest::SHA256.hexdigest(contract), check_contract: contract }
    end

    before do
      suite[:examples].each_with_index { |row, index| row[:id] = "./spec/fixture_spec.rb[1:#{index + 1}]" }
      File.write(File.join(@project, 'fixture.rb'), '# fixture')
      lint[:files].first[:path] = 'fixture.rb'
    end

    it 'preserves exact binding, full report digests and parent-observed check executions' do
      report = client.verify_project(binding: binding)
      expect(report).to include(success: true, schema_version: 2, status: :observed, source_set_digest: source_set[:source_set_digest])
      expect(report[:executions].map { |execution| execution[:check] }).to eq(%w[rspec rubocop])
      expect(report[:executions]).to all(include(started: true, terminal: true, exit_code: 0))
      expect(report[:rspec][:report_sha256]).to match(/\A[0-9a-f]{64}\z/)
      expect(report[:rubocop][:report_sha256]).to match(/\A[0-9a-f]{64}\z/)
      expect(report[:report_digest]).to match(/\A[0-9a-f]{64}\z/)
      expect(client.verify_project).not_to have_key(:schema_version)
    end

    it 'produces the normalized envelope from its own checks once and refuses changed source before a start' do
      verifier = described_class.new(path: @project)
      result = verifier.produce(binding: binding)

      expect(result).to include(success: true, status: :observed, report_bytes: Legion::JSON.dump(result[:report]))
      expect(result[:verification_expected][:execution_refs]).to eq(result[:report][:executions].map { |execution| execution[:start_id] })
      expect(commands.map { |command| command[1] }).to eq(%w[rspec rubocop])
      pinned = binding
      File.write(File.join(@project, 'Gemfile'), '# changed')
      expect(verifier.produce(binding: pinned)).to eq(success: false, status: :unassessed, reason: :source_changed)
      expect(commands.size).to eq(2)
    end

    it 'refuses production before executing checks when Exec is disabled' do
      result = Legion::Settings.with_overlay(extensions: { exec: { enabled: false } }) do
        described_class.new(path: @project).produce(binding: binding)
      end

      expect(result).to eq(success: false, status: :unavailable, reason: :disabled)
      expect(commands).to be_empty
    end

    it 'accepts shuffled complete IDs, rejects duplicates and measures both checks after RSpec fails' do
      suite[:examples].reverse!
      expect(client.verify_project(binding: binding)).to include(success: true, status: :observed)
      suite[:examples].first[:id] = suite[:examples].last[:id]
      expect(client.verify_project(binding: binding)).to include(success: false, status: :unassessed, error: :incomplete_checks)
      suite[:examples].first[:id] = './spec/fixture_spec.rb[1:2]'
      suite[:examples].last[:status] = 'failed'
      suite[:summary][:failure_count] = 1
      allow(status).to receive_messages(success?: false, exitstatus: 1)
      report = client.verify_project(binding: binding)
      expect(report).to include(success: false, status: :observed, error: :unverified_checks)
      expect(report[:executions].map { |execution| execution[:check] }).to eq(%w[rspec rubocop])
      expect(report[:rubocop][:parsed]).to include(clean: true)
    end

    it 'refuses wrong source before checking, rejects incomplete suite identity and detects mutation afterward' do
      pinned = binding
      File.write(File.join(@project, 'Gemfile'), '# changed')
      expect(described_class.new(path: @project).call(binding: pinned)).to include(status: :unassessed, reason: :source_changed)
      expect(commands).to be_empty
      File.write(File.join(@project, 'Gemfile'), '')
      suite[:examples].first[:id] = 'wrong'
      expect(described_class.new(path: @project).call(binding: pinned)).to include(success: false, error: :incomplete_checks)
      suite[:examples].first[:id] = './spec/fixture_spec.rb[1:1]'
      allow(waiter).to receive(:value) {
        File.write(File.join(@project, 'Gemfile'), '# mutated')
        status
      }
      expect(described_class.new(path: @project).call(binding: pinned)).to include(status: :unassessed, reason: :source_changed)
    end
  end

  context 'with the real trusted frozen bundle' do
    before do
      allow(Process).to receive(:spawn).and_call_original
      allow(Process).to receive(:detach).and_call_original
      root = Gem.loaded_specs.fetch('lex-exec').full_gem_path
      %w[Gemfile Gemfile.lock lex-exec.gemspec .rubocop.yml lib/legion/extensions/exec/version.rb].each do |relative|
        target = File.join(@project, relative)
        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.cp(File.join(root, relative), target)
        File.chmod(0o644, target)
      end
      FileUtils.mkdir_p(File.join(@project, 'spec'))
    end

    it 'parses complete native passing and failing RSpec and RuboCop reports' do
      spec = File.join(@project, 'spec', 'fixture_spec.rb')
      File.write(spec, <<~RUBY_SOURCE)
        # frozen_string_literal: true

        RSpec.describe 'native fixture' do
          it 'retains the declared output' do
            expect(2).to eq(2)
          end
        end
      RUBY_SOURCE
      paths = %w[Gemfile Gemfile.lock lex-exec.gemspec .rubocop.yml lib/legion/extensions/exec/version.rb spec/fixture_spec.rb]
      entries = paths.map do |path|
        bytes = File.binread(File.join(@project, path))
        { path: path, role: 'source', mode: File.stat(File.join(@project, path)).mode & 0o777,
          byte_length: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes), bytes: bytes }
      end
      manifest = { schema_version: 1, entries: entries, dependencies: [] }
      manifest[:source_set_digest] = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: manifest).source_set_digest
      contract = Legion::JSON.dump({ schema_version: 1, checks: %w[rspec rubocop], rspec_example_ids: ['./spec/fixture_spec.rb[1:1]'],
                                    rubocop_paths: %w[Gemfile lex-exec.gemspec lib/legion/extensions/exec/version.rb spec/fixture_spec.rb] })
      binding = { project_ref: 'project', scope_ref: 'scope', operation_id: 'check', implementation_ref: 'artifact',
                  source_set_digest: manifest[:source_set_digest], manifest: manifest, check_contract_ref: 'contract',
                  check_contract_digest: Digest::SHA256.hexdigest(contract), check_contract: contract }
      produced = described_class.new(path: @project).produce(binding: binding)
      expect(produced).to include(success: true, status: :observed)
      expect(produced[:report_bytes]).to eq(Legion::JSON.dump(produced[:report]))
      expect(produced[:verification_expected][:execution_refs].uniq.size).to eq(2)
      passed = produced.fetch(:report)
      expect(passed).to include(success: true)
      expect(passed[:rspec][:parsed]).to include(examples: 1, failures: 0, passed: true)
      expect(passed[:rubocop][:parsed]).to include(clean: true)
      File.write(spec, File.read(spec).sub('eq(2)', 'eq(3)'))
      failed = described_class.new(path: @project).call
      expect(failed).to include(success: false, error: :unverified_checks)
      expect(failed[:rspec][:parsed]).to include(examples: 1, failures: 1, passed: false)
    end
  end
end
