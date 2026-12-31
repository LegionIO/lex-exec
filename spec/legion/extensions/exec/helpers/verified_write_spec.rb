# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe Legion::Extensions::Exec::Helpers::VerifiedWrite do
  let(:workspace) { @workspace }
  let(:content) { "exact café\n\x00" }
  let(:path) { 'lib/example.rb' }

  around do |example|
    Dir.mktmpdir('owned-write-') do |directory|
      @workspace = File.realpath(directory)
      File.binwrite(File.join(workspace, 'untouched'), 'keep')
      File.chmod(0o600, File.join(workspace, 'untouched'))
      example.run
    end
  end

  def write(path: self.path, content: self.content, expected: nil, root: workspace, **)
    described_class.write(workspace_path: root, path: path, content: content, expected_sha256: expected)
  end

  def tree
    Dir.glob('**/*', File::FNM_DOTMATCH, base: workspace).reject { |entry| entry == '.' }.sort
  end

  it 'writes exact bounded bytes and makes an identical replay a nonmutating observation' do
    expected = { success: true, path: path, byte_length: content.bytesize, sha256: Digest::SHA256.hexdigest(content) }

    expect(write).to eq(expected.merge(changed: true))
    target = File.join(workspace, path)
    identity = File.stat(target).ino
    expect(File.binread(target)).to eq(content.b)
    expect(File.stat(target).mode & 0o7777).to eq(0o644)
    expect(write).to eq(expected.merge(changed: false))
    expect(File.stat(target).ino).to eq(identity)
    expect(File.binread(File.join(workspace, 'untouched'))).to eq('keep')
    expect(File.stat(File.join(workspace, 'untouched')).mode & 0o7777).to eq(0o600)
    expect(tree).to eq(['lib', path, 'untouched'])
  end

  it 'replaces only matching prior bytes while preserving existing permission bits' do
    target = File.join(workspace, 'existing.rb')
    File.binwrite(target, 'before')
    File.chmod(0o444, target)
    expected = Digest::SHA256.hexdigest('before')

    expect(write(path: 'existing.rb', expected: expected)).to include(success: true, changed: true)
    expect(File.binread(target)).to eq(content.b)
    expect(File.stat(target).mode & 0o7777).to eq(0o444)
    expect(write(path: 'existing.rb', expected: expected)).to include(success: true, changed: false)
  end

  it 'refuses conflicting current state without overwriting or creating directories' do
    target = File.join(workspace, 'existing.rb')
    File.binwrite(target, 'changed by owner')
    before = File.stat(target)

    [nil, Digest::SHA256.hexdigest('frozen before')].each do |expected|
      expect(write(path: 'existing.rb', expected: expected)).to include(success: false, error: :conflict, changed: false)
      expect(File.binread(target)).to eq('changed by owner')
      expect(File.stat(target).ino).to eq(before.ino)
    end
    expect(write(expected: Digest::SHA256.hexdigest('missing'))).to include(success: false, error: :conflict)
    expect(tree).to eq(%w[existing.rb untouched])
  end

  it 'reuses manifest path rules and rejects metadata before touching the workspace' do
    invalid = [nil, '', '/outside.rb', '../outside.rb', 'lib/../outside.rb', './file.rb', 'lib//file.rb',
               'lib\\file.rb', "file\0.rb", "e\u0301.rb", '.git/config', 'nested/.GIT/config', '.hg/store', '.svn/entries']
    invalid.each do |relative|
      expect(write(path: relative)).to include(success: false, error: :invalid_write, changed: false)
    end
    expect(tree).to eq(['untouched'])
  end

  it 'requires an existing canonical owned root and does not follow root aliases' do
    File.symlink(workspace, File.join(workspace, 'alias'))
    [nil, '.', '/', "#{workspace}/.", File.join(workspace, 'missing'), File.join(workspace, 'alias')].each do |root|
      expect(write(root: root)).to include(success: false, error: :invalid_workspace, changed: false)
    end
    expect(tree).to eq(%w[alias untouched])
  end

  it 'refuses symlink parents and targets, hardlinks and nonregular targets without following them' do
    Dir.mktmpdir('outside-write-') do |directory|
      outside = File.realpath(directory)
      external = File.join(outside, 'external.rb')
      File.binwrite(external, 'outside')
      File.symlink(outside, File.join(workspace, 'linked'))
      File.symlink(external, File.join(workspace, 'alias.rb'))
      File.link(external, File.join(workspace, 'hard.rb'))
      Dir.mkdir(File.join(workspace, 'directory.rb'))

      expect(write(path: 'linked/external.rb')).to include(success: false, error: :unsafe_path)
      %w[alias.rb hard.rb directory.rb].each do |relative|
        expect(write(path: relative)).to include(success: false, error: :unsafe_target, changed: false)
      end
      expect(File.binread(external)).to eq('outside')
      expect(tree).to eq(%w[alias.rb directory.rb hard.rb linked untouched])
    end
  end

  it 'applies the native source byte limit without truncation and handles an empty file exactly' do
    Legion::Settings.with_overlay(extensions: { exec: { isolation: { source_bytes: 4 } } }) do
      expect(write(content: '12345')).to include(success: false, error: :invalid_write)
      expect(tree).to eq(['untouched'])
      expect(write(content: '1234')).to include(success: true, byte_length: 4, sha256: Digest::SHA256.hexdigest('1234'))
      expect(write(content: '', expected: Digest::SHA256.hexdigest('1234'))).to include(success: true, byte_length: 0,
                                                                                        sha256: Digest::SHA256.hexdigest(''))
      expect(write(content: '', expected: Digest::SHA256.hexdigest('1234'))).to include(success: true, changed: false)
    end
  end

  it 'rejects invalid expected digests and invalid native bounds before a write' do
    expect(write(expected: 'wrong')).to include(success: false, error: :invalid_write)
    Legion::Settings.with_overlay(extensions: { exec: { isolation: { source_bytes: 65_537 } } }) do
      expect(write).to include(success: false, error: :invalid_write)
    end
    expect(tree).to eq(['untouched'])
  end

  it 'preserves the existing target and cleans its temporary file when replacement fails' do
    File.binwrite(File.join(workspace, 'existing.rb'), 'before')
    allow(File).to receive(:rename).and_raise(Errno::EACCES)

    expect(write(path: 'existing.rb', expected: Digest::SHA256.hexdigest('before')))
      .to include(success: false, error: :write_unavailable, changed: false)
    expect(File.binread(File.join(workspace, 'existing.rb'))).to eq('before')
    expect(tree).to eq(%w[existing.rb untouched])
  end

  it 'removes only its own empty new parents when a staged creation fails' do
    allow(File).to receive(:link).and_raise(Errno::EACCES)

    expect(write).to include(success: false, error: :write_unavailable, changed: false)
    expect(tree).to eq(['untouched'])
  end

  it 'reports a changed but unverified target honestly when readback fails after replacement' do
    allow(described_class).to receive(:target_state).and_call_original
    allow(described_class).to receive(:target_state).with(path: File.join(workspace, path))
                                                    .and_return({ exists: false }, { exists: false }, { error: :conflict })

    expect(write).to include(success: false, error: :readback_failed, changed: true)
    expect(File.binread(File.join(workspace, path))).to eq(content.b)
  end

  it 'adds no discovered runner, client or definition surface' do
    expect(Legion::Extensions::Exec::Client.instance_methods(false)).not_to include(:write, :verified_write)
    expect(Legion::Extensions::Exec::Runners::Filesystem.definitions.keys).not_to include(:write, :verified_write)
    expect(described_class).not_to respond_to(:definitions)
    expect(Legion::Extensions::Exec::Runners.constants(false)).not_to include(:VerifiedWrite)
  end
end
