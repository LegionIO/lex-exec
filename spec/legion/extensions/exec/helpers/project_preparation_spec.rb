# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe Legion::Extensions::Exec::Helpers::ProjectPreparation do
  subject(:preparation) { described_class.new(path: project) }

  let(:project) { @project }
  let(:commands) { [] }
  let(:calls) { [] }
  let(:success_result) { { success: true, exit_code: 0, truncated: false } }

  around do |example|
    Dir.mktmpdir('approved project') do |dir|
      @project = File.realpath(dir)
      File.write(File.join(@project, 'Gemfile'), "source 'https://rubygems.org'\n")
      example.run
    end
  end

  before do
    allow(Legion::Extensions::Exec::Runners::Shell).to receive(:execute) do |command:, **options|
      commands << command
      calls << { command: command, **options }
      File.write(File.join(project, 'Gemfile.lock'), "GEM\n  specs:\n") if command == 'bundle lock --local'
      success_result
    end
  end

  it 'creates a missing lock from local gems and verifies it without installing packages' do
    result = preparation.call

    expect(result).to include(success: true, path: project, created_lock: true)
    expect(result[:gemfile_sha256]).to match(/\A[a-f0-9]{64}\z/)
    expect(result[:lock_sha256]).to match(/\A[a-f0-9]{64}\z/)
    expect(result.dig(:checks, :lock)).to include(success: true, exit_code: 0)
    expect(result.dig(:checks, :dependencies)).to include(success: true, exit_code: 0)
    expect(commands).to eq(['bundle lock --local', 'bundle check'])
    timeout = Legion::Settings[:extensions][:exec][:verification][:timeout_seconds] * 1000
    expect(calls.first).to include(cwd: project, timeout: be_between(1, timeout).inclusive,
                                   env: include('BUNDLE_GEMFILE' => File.join(project, 'Gemfile'), 'BUNDLE_FROZEN' => 'false',
                                                'BUNDLE_AUTO_INSTALL' => 'false', 'BUNDLE_PATH' => nil,
                                                'BUNDLE_LOCKFILE_CHECKSUMS' => 'false'))
    expect(calls.last).to include(command: 'bundle check', timeout: be_between(1, timeout).inclusive,
                                  env: include('BUNDLE_FROZEN' => 'true', 'BUNDLE_AUTO_INSTALL' => 'false',
                                               'BUNDLE_APP_CONFIG' => be_a(String), 'BUNDLE_PATH' => nil,
                                               'BUNDLE_LOCKFILE_CHECKSUMS' => nil))
  end

  it 'keeps an existing regular single-link lock unchanged' do
    lockfile = File.join(project, 'Gemfile.lock')
    File.write(lockfile, "GEM\n  specs:\n")
    original = Digest::SHA256.file(lockfile).hexdigest

    result = preparation.call

    expect(result).to include(success: true, created_lock: false, lock_sha256: original)
    expect(commands).to eq(['bundle check'])
    expect(Digest::SHA256.file(lockfile).hexdigest).to eq(original)
    expect(calls.last.dig(:env, 'BUNDLE_LOCKFILE_CHECKSUMS')).to be_nil
  end

  it 'fails closed when local lock resolution fails' do
    allow(Legion::Extensions::Exec::Runners::Shell).to receive(:execute)
      .with(hash_including(command: 'bundle lock --local'))
      .and_return(success: false, exit_code: 1, truncated: false)

    expect(preparation.call).to include(success: false, error: :lock_failed)
    expect(Legion::Extensions::Exec::Runners::Shell).not_to have_received(:execute)
      .with(hash_including(command: 'bundle check'))
  end

  it 'fails closed if local lock resolution changes the Gemfile' do
    allow(Legion::Extensions::Exec::Runners::Shell).to receive(:execute) do |command:, **|
      File.write(File.join(project, 'Gemfile'), "source 'https://rubygems.org'\ngem 'other'\n") if command == 'bundle lock --local'
      File.write(File.join(project, 'Gemfile.lock'), "GEM\n  specs:\n") if command == 'bundle lock --local'
      success_result
    end

    expect(preparation.call).to include(success: false, error: :gemfile_changed)
    expect(commands).to be_empty
  end

  it 'fails closed if bundle check changes the prepared lock' do
    lockfile = File.join(project, 'Gemfile.lock')
    File.write(lockfile, "GEM\n  specs:\n")
    allow(Legion::Extensions::Exec::Runners::Shell).to receive(:execute) do |command:, **|
      commands << command
      File.write(lockfile, "GEM\n  changed:\n") if command == 'bundle check'
      success_result
    end

    expect(preparation.call).to include(success: false, error: :lock_changed)
  end

  it 'rejects symlinked Gemfiles and lockfiles' do
    File.rename(File.join(project, 'Gemfile'), File.join(project, 'Gemfile.real'))
    File.symlink(File.join(project, 'Gemfile.real'), File.join(project, 'Gemfile'))
    expect(preparation.call).to include(success: false, error: :invalid_project)

    File.unlink(File.join(project, 'Gemfile'))
    File.rename(File.join(project, 'Gemfile.real'), File.join(project, 'Gemfile'))
    File.write(File.join(project, 'Gemfile.lock.real'), "GEM\n  specs:\n")
    File.symlink(File.join(project, 'Gemfile.lock.real'), File.join(project, 'Gemfile.lock'))
    expect(preparation.call).to include(success: false, error: :invalid_lockfile)
  end
end
