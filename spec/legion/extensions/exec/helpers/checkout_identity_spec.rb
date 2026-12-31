# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe Legion::Extensions::Exec::Helpers::CheckoutIdentity do
  let(:workspace) { @workspace }
  let(:head) { @head }
  let(:destination) { described_class.repository_identity(url: 'https://example.invalid/team/project.git') }

  around do |example|
    Dir.mktmpdir('checkout-identity-') do |directory|
      @workspace = File.realpath(directory)
      fixture_git(arguments: ['init'])
      fixture_git(arguments: ['-c', 'user.name=Example', '-c', 'user.email=example@example.com', 'commit', '--allow-empty', '-m', 'fixture'])
      @head = described_class.capture(workspace_path: workspace).fetch(:head)
      example.run
    end
  end

  def fixture_git(arguments:, **)
    result = Legion::Extensions::Exec::Runners::Shell.execute(command: Shellwords.join(['git', *arguments]), cwd: workspace)
    raise 'synthetic Git fixture failed' unless result[:success] == true && result[:exit_code] == 0 && result[:truncated] == false

    result[:stdout].strip
  end

  def resolve(remote: nil, destinations: [destination], expected: head, **)
    described_class.push_remote(workspace_path: workspace, expected_head: expected, destinations: destinations, remote: remote)
  end

  it 'observes the actual canonical top-level checkout and full immutable commits' do
    result = described_class.capture(workspace_path: workspace, base: head, expected_head: head)

    expect(result).to include(success: true, workspace_path: workspace, git_dir: File.join(workspace, '.git'),
                              head: head, base: head, base_commit: head, clean: true, base_ancestor: true)
    expect(result[:head]).to match(/\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/)
    expect(result[:branch]).to be_a(String)
    Dir.mkdir(File.join(workspace, 'nested'))
    expect(described_class.capture(workspace_path: File.join(workspace, 'nested'))).to include(success: false, reason: :invalid_checkout)
    expect(described_class.capture(workspace_path: "#{workspace}/.")).to include(success: false, reason: :invalid_checkout)
    expect(described_class.capture(workspace_path: workspace, expected_head: 'f' * 40)).to include(success: false, reason: :checkout_changed)
    expect(resolve(expected: nil)).to include(success: false, reason: :invalid_commit)
  end

  it 'reports raw porcelain dirtiness and actual ancestry independently of caller policy' do
    baseline = head
    fixture_git(arguments: ['-c', 'user.name=Example', '-c', 'user.email=example@example.com', 'commit', '--allow-empty', '-m', 'candidate'])
    candidate = described_class.capture(workspace_path: workspace).fetch(:head)
    observed = described_class.capture(workspace_path: workspace, base: baseline, expected_head: candidate)
    expect(observed).to include(success: true, base_commit: baseline, head: candidate, base_ancestor: true, clean: true)

    unrelated = fixture_git(arguments: ['-c', 'user.name=Example', '-c', 'user.email=example@example.com', 'commit-tree', 'HEAD^{tree}', '-m', 'unrelated'])
    expect(described_class.capture(workspace_path: workspace, base: unrelated, expected_head: candidate))
      .to include(success: true, base_ancestor: false)
    File.binwrite(File.join(workspace, 'new.rb'), 'uncommitted')
    fixture_git(arguments: %w[add new.rb])
    expect(described_class.capture(workspace_path: workspace, expected_head: candidate)).to include(success: true, clean: false)
  end

  it 'normalizes supported independent repository locations without returning auth data' do
    expected = { success: true, transport: 'https', host: 'example.invalid', port: 443, repository_path: 'team/project', ssh_user: nil }
    expect(destination).to eq(expected)
    expect(described_class.repository_identity(url: 'https://opaque@example.invalid/team/project.git')).to eq(expected)
    expect(described_class.repository_identity(url: 'ssh://git@example.invalid:2222/team/project.git'))
      .to eq(expected.merge(transport: 'ssh', port: 2222, ssh_user: 'git'))
    expect(described_class.repository_identity(url: 'git@example.invalid:team/project.git'))
      .to eq(expected.merge(transport: 'ssh', port: 22, ssh_user: 'git'))

    ['file:///project', 'http://example.invalid/team/project', 'ssh://example.invalid/team/project',
     'https://example.invalid:0/team/project', 'https://example.invalid:65536/team/project',
     'https://example.invalid/team/%2fproject', 'https://example.invalid/team/../project',
     'https://example.invalid/team/project?replacement=other'].each do |url|
      expect(described_class.repository_identity(url: url)).to eq(success: false, reason: :unsupported_repository_url)
    end
  end

  it 'returns the actual unique registered push name without assuming origin' do
    expect(resolve).to eq(success: false, reason: :remote_missing)
    fixture_git(arguments: %w[remote add delivery https://example.invalid/team/project.git])

    expect(resolve).to eq(success: true, remote: 'delivery')
    expect(resolve(remote: 'origin')).to eq(success: false, reason: :remote_missing)
    fixture_git(arguments: %w[remote add other https://example.invalid/team/project.git])
    expect(resolve).to eq(success: false, reason: :remote_ambiguous)
    expect(resolve(remote: 'delivery')).to eq(success: true, remote: 'delivery')
  end

  it 'refuses an explicit remote if any push destination differs in path, authority or port' do
    fixture_git(arguments: %w[remote add delivery https://example.invalid/team/project.git])
    fixture_git(arguments: %w[remote set-url --add --push delivery https://example.invalid/team/project.git])
    fixture_git(arguments: %w[remote set-url --add --push delivery https://other.invalid/team/project.git])
    expect(resolve(remote: 'delivery')).to eq(success: false, reason: :remote_mismatch)

    fixture_git(arguments: %w[remote add alternate https://example.invalid:444/team/project.git])
    expect(resolve(remote: 'alternate')).to eq(success: false, reason: :remote_mismatch)
    fixture_git(arguments: %w[remote add wrong-path https://example.invalid/other/project.git])
    expect(resolve(remote: 'wrong-path'))
      .to eq(success: false, reason: :remote_mismatch)
  end

  it 'keeps case and SSH transport alternatives explicit at the independent caller' do
    fixture_git(arguments: %w[remote add delivery git@example.invalid:Team/Project.GIT])
    ssh = described_class.repository_identity(url: 'git@example.invalid:team/project.git', path_case_sensitive: false)
    expect(resolve(remote: 'delivery')).to eq(success: false, reason: :remote_mismatch)
    expect(resolve(remote: 'delivery', destinations: [ssh])).to eq(success: false, reason: :remote_mismatch)
    expect(described_class.push_remote(workspace_path: workspace, expected_head: head, destinations: [destination, ssh],
                                       remote: 'delivery', path_case_sensitive: false)).to eq(success: true, remote: 'delivery')
    fixture_git(arguments: %w[remote set-url delivery git@example.invalid:Team/Project.git.git])
    expect(described_class.push_remote(workspace_path: workspace, expected_head: head, destinations: [destination, ssh],
                                       remote: 'delivery', path_case_sensitive: false)).to eq(success: false, reason: :remote_mismatch)
    expect(described_class.repository_identity(url: 'git@example.invalid:Team/Project.GIT', path_case_sensitive: false))
      .to eq(ssh)
  end

  it 'leaves readable shared checkout ownership to the existing caller and Git protections' do
    stat = File.stat(workspace)
    allow(stat).to receive(:owned?).and_return(false)
    allow(File).to receive(:stat).and_call_original
    allow(File).to receive(:stat).with(workspace).and_return(stat)

    expect(described_class.capture(workspace_path: workspace, expected_head: head)).to include(success: true, head: head)
    expect(stat).not_to have_received(:owned?)
  end

  it 'reports incomplete native command receipts as unavailable rather than a negative match' do
    fixture_git(arguments: %w[remote add delivery https://example.invalid/team/project.git])
    allow(Legion::Extensions::Exec::Runners::Shell).to receive(:execute).and_call_original
    allow(Legion::Extensions::Exec::Runners::Shell).to receive(:execute).with(command: 'git remote', cwd: workspace)
                                                                        .and_return(success: true, exit_code: 0, truncated: true, stdout: "delivery\n")

    expect(resolve).to eq(success: false, reason: :remote_unavailable)
    expect(Legion::Extensions::Exec::Runners::Git.definitions.keys).not_to include(:capture, :push_remote, :repository_identity)
  end
end
