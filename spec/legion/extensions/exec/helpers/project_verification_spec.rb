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
end
