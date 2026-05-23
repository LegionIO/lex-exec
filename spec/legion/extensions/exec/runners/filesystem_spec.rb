# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Exec::Runners::Filesystem do
  subject(:runner) { described_class }

  let(:success_result) { { success: true, stdout: '', stderr: '', exit_code: 0, duration_ms: 5, truncated: false } }

  before do
    allow(Legion::Extensions::Exec::Runners::Shell).to receive(:execute).and_return(success_result)
  end

  describe '.pwd' do
    it 'runs pwd from the requested path' do
      runner.pwd(path: '/tmp/repo')
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'pwd', cwd: '/tmp/repo')
    end
  end

  describe '.ls' do
    it 'lists the requested path' do
      runner.ls(path: '/tmp/repo')
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'ls /tmp/repo', cwd: Dir.pwd)
    end

    it 'supports all and long flags together' do
      runner.ls(path: '/tmp/repo', all: true, long: true)
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'ls -al /tmp/repo', cwd: Dir.pwd)
    end
  end

  describe '.mkdir' do
    it 'creates parent directories by default' do
      runner.mkdir(path: '/tmp/new dir')
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'mkdir -p /tmp/new\\ dir', cwd: Dir.pwd)
    end
  end

  describe '.touch' do
    it 'touches the requested path' do
      runner.touch(path: '/tmp/file.txt')
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'touch /tmp/file.txt', cwd: Dir.pwd)
    end
  end

  describe '.cat' do
    it 'cats the requested path' do
      runner.cat(path: '/tmp/file.txt')
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'cat /tmp/file.txt', cwd: Dir.pwd)
    end
  end

  describe '.head' do
    it 'reads the first requested number of lines' do
      runner.head(path: '/tmp/file.txt', lines: 5)
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'head -n 5 /tmp/file.txt', cwd: Dir.pwd)
    end
  end

  describe '.tail' do
    it 'reads the last requested number of lines' do
      runner.tail(path: '/tmp/file.txt', lines: 7)
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'tail -n 7 /tmp/file.txt', cwd: Dir.pwd)
    end
  end

  describe '.wc' do
    it 'counts the requested path' do
      runner.wc(path: '/tmp/file.txt')
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'wc /tmp/file.txt', cwd: Dir.pwd)
    end
  end

  describe '.cp' do
    it 'copies source to destination' do
      runner.cp(source: '/tmp/a.txt', destination: '/tmp/b.txt')
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'cp /tmp/a.txt /tmp/b.txt', cwd: Dir.pwd)
    end

    it 'supports recursive copy' do
      runner.cp(source: '/tmp/a', destination: '/tmp/b', recursive: true)
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'cp -R /tmp/a /tmp/b', cwd: Dir.pwd)
    end
  end

  describe '.mv' do
    it 'moves source to destination' do
      runner.mv(source: '/tmp/a.txt', destination: '/tmp/b.txt')
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'mv /tmp/a.txt /tmp/b.txt', cwd: Dir.pwd)
    end
  end

  describe '.rm' do
    it 'removes a path without force by default' do
      runner.rm(path: '/tmp/a.txt')
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'rm /tmp/a.txt', cwd: Dir.pwd)
    end

    it 'supports recursive and force flags' do
      runner.rm(path: '/tmp/a', recursive: true, force: true)
      expect(Legion::Extensions::Exec::Runners::Shell).to have_received(:execute)
        .with(command: 'rm -rf /tmp/a', cwd: Dir.pwd)
    end
  end
end
