# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/exec/helpers/public_python_call'
require 'open3'

RSpec.describe Legion::Extensions::Exec::Helpers::PublicCall do
  let(:helper) { described_class.new }
  let(:runtime) { Legion::Extensions::Exec::Helpers::IsolatedRuby.runtime }
  let(:files) do
    { 'lib/fixture.rb' => "require 'support'\nmodule ManifestFixture; module Nested; def self.call(value:); Support.echo(value); end; end; end",
      'support.rb'     => 'module Support; def self.echo(value); value; end; end' }
  end
  let(:input) { Legion::JSON.dump({ value: " λ\n " }) }
  let(:manifest) { source_manifest(files: files, entry: 'lib/fixture.rb', receiver: 'ManifestFixture::Nested') }

  def source_manifest(files:, entry:, receiver:, **)
    entries = files.map do |path, bytes|
      { path: path, role: 'source', mode: 0o644, byte_length: bytes.bytesize,
        sha256: Digest::SHA256.hexdigest(bytes), bytes: bytes }
    end
    document = { schema_version: 1, entries: entries, source_set_digest: nil,
                 entry: entry, receiver: receiver, method: 'call', calling_convention: 'keyword', dependencies: [] }
    document[:source_set_digest] = Legion::Extensions::Exec::Helpers::SourceManifest.new(document: document).source_set_digest
    document
  end

  def invoke(document: manifest, bytes: input, selected_runtime: runtime, cancellation: nil, **)
    helper.call_manifest(manifest: document, runtime: selected_runtime, public_input: bytes,
                         input_digest: Digest::SHA256.hexdigest(bytes), cancellation: cancellation)
  end

  it 'refuses changed or omitted siblings, escaping/duplicate paths, invalid modes and wrong source commitments before launch' do
    expect(Process).not_to receive(:spawn)
    changed = Marshal.load(Marshal.dump(manifest))
    changed[:entries].last[:bytes] += ' '
    expect(invoke(document: changed)).to include(status: :refused, reason: :unsupported_manifest)
    omitted = manifest.merge(entries: manifest[:entries].first(1))
    expect(invoke(document: omitted)).to include(status: :refused)
    ['../escape.rb', '/absolute.rb', 'bad\\entry.rb', 'a//b.rb', "e\u0301.rb"].each do |path|
      altered = Marshal.load(Marshal.dump(manifest))
      altered[:entries].first[:path] = path
      expect(invoke(document: altered)).to include(status: :refused)
    end
    expect(invoke(document: manifest.merge(entries: manifest[:entries] * 2))).to include(status: :refused)
    manifest[:entries].first[:mode] = 0o755
    expect(invoke).to include(status: :refused)
  end

  it 'rejects changed exact input bytes, duplicate JSON keys and unsupported runtimes without a launch' do
    expect(Process).not_to receive(:spawn)
    result = helper.call_manifest(manifest: manifest, runtime: runtime, public_input: input, input_digest: '0' * 64)
    expect(result).to include(status: :refused, reason: :invalid_input, execution: { started: false, terminal: false })
    expect(invoke(bytes: '{"a":1,"a":2}')).to include(status: :refused, reason: :invalid_input)
    expect(invoke(bytes: '{}{}')).to include(status: :refused, reason: :invalid_input)
    expect(invoke(selected_runtime: runtime.merge(version: 'wrong'))).to include(status: :unavailable)
  end

  it 'keeps Python unavailable with no configured runtime and no child' do
    expect(Process).not_to receive(:spawn)
    python = Legion::Extensions::Exec::Helpers::PublicPythonCall.new
    document = source_manifest(files: { 'fixture.py' => 'def call(**kwargs): return 1' }, entry: 'fixture.py', receiver: 'fixture')
    result = python.call_manifest(manifest: document, runtime: nil, public_input: '{}', input_digest: Digest::SHA256.hexdigest('{}'))
    expect(result).to include(status: :unavailable, reason: :runtime_unavailable, execution: { started: false, terminal: false })
  end

  context 'with actual native supervision', if: RUBY_PLATFORM.include?('darwin') do
    it 'validates a supplied runtime before direct supervisor launch without a source subtree' do
      expect(Process).not_to receive(:spawn)
      Dir.mktmpdir('runtime-refusal-') do |directory|
        scratch = File.realpath(directory)
        result = Legion::Extensions::Exec::Helpers::IsolatedProcess.new.launch(
          dir: scratch, entry: described_class::ENTRY, input: '{}', runtime: { adapter: 'ruby' },
          load_paths: [scratch], timeout: 1, output_bytes: 64
        )
        expect(result).to include(success: false, reason: :runtime_unavailable)
      end
    end

    it 'loads nested Ruby and its complete sibling, binds exact bytes and starts a fresh child for each input' do
      first = invoke
      second = invoke
      [first, second].each do |result|
        expect(result).to include(success: true, status: :observed)
        observation = result.fetch(:observation)
        expect(observation).to include(output: " λ\n ", unchanged: true, input_digest: Digest::SHA256.hexdigest(input),
                                       raw_string_sha256: Digest::SHA256.hexdigest(" λ\n "))
        expect(observation[:output_digest]).to eq(Digest::SHA256.hexdigest(Legion::JSON.dump(" λ\n ")))
        expect(observation[:observation_digest]).to eq(
          Legion::Extensions::Exec::Helpers::SourceManifest.digest(value: observation.except(:observation_digest))
        )
        expect(result[:execution]).to include(started: true, terminal: true, exit_code: 0,
                                              package_version: Gem.loaded_specs.fetch('lex-exec').version.to_s)
        expect(result[:execution][:stdout_base64].unpack1('m0')).to start_with('{')
        expect { Process.waitpid(result[:execution][:pid], Process::WNOHANG) }.to raise_error(Errno::ECHILD)
      end
      expect(first[:execution][:start_id]).not_to eq(second[:execution][:start_id])
      expect(Object.const_defined?(:ManifestFixture, false)).to be(false)
      [nil, false, { nested: [1, true, 'exact'] }].each do |value|
        result = invoke(bytes: Legion::JSON.dump({ value: value }))
        expect(result).to include(status: :observed)
        expect(result[:observation][:output]).to eq(value)
      end
    end

    it 'retains start/terminal proof and reaps cancellation, crashes, malformed and excessive output' do
      calls = 0
      cancelled = invoke(cancellation: lambda {
        calls += 1
        calls > 1
      })
      expect(cancelled).to include(status: :unassessed, reason: :cancelled)
      expect(cancelled[:execution]).to include(started: true, terminal: true,
                                               package_version: Gem.loaded_specs.fetch('lex-exec').version.to_s)
      expect(cancelled[:execution][:invocation]).to include(source_set_digest: manifest[:source_set_digest],
                                                            input_digest:      Digest::SHA256.hexdigest(input))
      expect { Process.waitpid(cancelled[:execution][:pid], Process::WNOHANG) }.to raise_error(Errno::ECHILD)
      ['exit! 7', "puts '{}'; exit! 0", "$stdout.write('x' * 1_100_000); $stdout.flush; exit! 0"].each do |body|
        document = source_manifest(files: { 'bad.rb' => body }, entry: 'bad.rb', receiver: 'Absent')
        result = invoke(document: document)
        expect(result).to include(status: :unassessed)
        expect(result[:execution]).to include(started: true, terminal: true)
        expect(result[:execution][:invocation]).to include(source_set_digest: document[:source_set_digest],
                                                           input_digest:      Digest::SHA256.hexdigest(input))
        expect { Process.waitpid(result[:execution][:pid], Process::WNOHANG) }.to raise_error(Errno::ECHILD)
      end
    end

    it 'retains a known start without inventing terminal proof or launching again when the receipt is lost' do
      launcher = Legion::Extensions::Exec::Helpers::IsolatedProcess.new
      allow(Legion::Extensions::Exec::Helpers::IsolatedProcess).to receive(:new).and_return(launcher)
      allow(launcher).to receive(:wait_for).and_return(nil)
      allow(launcher).to(receive(:stop).and_wrap_original do |original, **args|
        original.call(**args)
        nil
      end)
      expect(Process).to receive(:spawn).once.and_call_original
      result = invoke
      expect(result).to include(status: :unassessed)
      expect(result[:execution]).to include(started: true, terminal: false)
      expect(result[:execution][:invocation]).to include(source_set_digest: manifest[:source_set_digest],
                                                         input_digest:      Digest::SHA256.hexdigest(input))
      expect { Process.waitpid(result[:execution][:pid], Process::WNOHANG) }.to raise_error(Errno::ECHILD)
    end

    it 'keeps source, undeclared files, network, forks and external writes outside the manifest boundary' do
      operations = ["File.write(__FILE__, 'changed')", "File.read(#{File.expand_path(__FILE__).inspect})",
                    "require 'socket'; TCPSocket.new('127.0.0.1', 9)", 'Process.fork {}',
                    "File.write('/private/tmp/exec-manifest-external', 'changed')"]
      operations.each do |operation|
        source = "module DeniedManifest; def self.call(**); #{operation}; end; end"
        document = source_manifest(files: { 'denied.rb' => source }, entry: 'denied.rb', receiver: 'DeniedManifest')
        expect(invoke(document: document)).to include(status: :unassessed, reason: :child_failed)
      end
    end

    it 'applies one total deadline and cleans up the timed out group' do
      document = source_manifest(files: { 'slow.rb' => 'sleep 5' }, entry: 'slow.rb', receiver: 'Absent')
      result = Legion::Settings.with_overlay(extensions: { exec: { isolation: { timeout_seconds: 1 } } }) { invoke(document: document) }
      expect(result).to include(status: :unassessed, reason: :timeout)
      expect(result[:execution][:elapsed_seconds]).to be < 3
      expect { Process.waitpid(result[:execution][:pid], Process::WNOHANG) }.to raise_error(Errno::ECHILD)
    end
  end

  context 'with configured native CPython', if: RUBY_PLATFORM.include?('darwin') do
    let(:helper) { Legion::Extensions::Exec::Helpers::PublicPythonCall.new }
    let(:files) do
      { 'pkg/__init__.py' => '', 'pkg/support.py' => 'def echo(value): return value',
                   'pkg/entry.py' => "from .support import echo\ndef call(value): return echo(value)\n" }
    end
    let(:manifest) { source_manifest(files: files, entry: 'pkg/entry.py', receiver: 'pkg.entry') }
    let(:runtime) do
      # Trusted runtime discovery is test setup, never candidate evaluation or a PATH search.
      executable = '/usr/bin/python3'
      skip 'fixed system CPython is absent' unless File.executable?(executable)
      program = 'import sys,json; print(json.dumps({"version":sys.version.split()[0],"prefix":sys.base_prefix,"executable":sys.executable}))'
      stdout, _stderr, status = Open3.capture3(executable, '-I', '-S', '-c', program)
      skip 'fixed system CPython cannot start' unless status.success?
      info = Legion::JSON.load(stdout)
      { adapter: 'python', executable: File.realpath(info[:executable]), executable_sha256: Digest::SHA256.file(info[:executable]).hexdigest,
        version: info[:version], read_roots: [File.realpath(info[:prefix])] }
    end

    around do |example|
      selected = runtime
      Legion::Settings.with_overlay(extensions: { exec: { isolation: { python_runtime: selected } } }) { example.run }
    end

    it 'preserves package siblings, exact string bytes and distinct single-input starts' do
      first = invoke
      second = invoke
      expect(first).to include(status: :observed, success: true)
      expect(first[:observation]).to include(output: " λ\n ", raw_string_sha256: Digest::SHA256.hexdigest(" λ\n "))
      expect(second[:execution][:start_id]).not_to eq(first[:execution][:start_id])
    end

    it 'records plausible wrong answers as observed data and bounds malformed/crashed/output/timeout cases' do
      files['pkg/entry.py'] = 'def call(value): return "plausible but wrong"'
      expect(invoke).to include(status: :observed)
      ["print('{}'); raise SystemExit(0)", 'raise SystemExit(9)', 'print("x" * 1100000)', 'import time; time.sleep(5)'].each do |body|
        document = source_manifest(files: { 'bad.py' => body }, entry: 'bad.py', receiver: 'bad')
        result = Legion::Settings.with_overlay(extensions: { exec: { isolation: { timeout_seconds: 1 } } }) { invoke(document: document) }
        expect(result).to include(status: :unassessed)
        expect(result[:execution]).to include(started: true, terminal: true)
      end
    end

    it 'denies writes, undeclared reads, network and forks through the same supervisor' do
      ["open(__file__, 'w').write('changed')", "open(#{File.expand_path(__FILE__).inspect}).read()",
       "__import__('socket').create_connection(('127.0.0.1', 9))", "__import__('os').fork()",
       "open('/private/tmp/exec-python-external', 'w').write('changed')"].each do |operation|
        document = source_manifest(files: { 'denied.py' => "def call(**kwargs): return #{operation}" }, entry: 'denied.py', receiver: 'denied')
        expect(invoke(document: document)).to include(status: :unassessed, reason: :child_failed)
      end
    end
  end
end
