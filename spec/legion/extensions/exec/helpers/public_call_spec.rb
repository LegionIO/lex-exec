# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/exec/helpers/public_call'

RSpec.describe Legion::Extensions::Exec::Helpers::PublicCall do
  subject(:public_call) { described_class.new }

  let(:source) { 'module PublicCallFixture; def self.call(value:, **); value; end; end' }
  let(:payloads) { [{ value: { sample: [1, false] } }] }

  it 'returns observations with the execution record from the exact public fixture', if: RUBY_PLATFORM.include?('darwin') do
    result = public_call.call(source: source, module_name: 'PublicCallFixture', payloads: payloads)

    expect(result).to include(success:      true,
                              observations: [{ output: { sample: [1, false] }, unchanged: true }])
    execution = result.fetch(:execution)
    expect(execution).to include(boundary: :seatbelt, uid: Process.euid, protected_paths: [])
    expect(execution.fetch(:pid)).to be_a(Integer).and(be > 0).and(satisfy { |pid| pid != Process.pid })
    expect(execution.fetch(:profile_sha256)).to match(/\A[0-9a-f]{64}\z/)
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

  it 'rejects a launch when the OS-level seatbelt runtime is unavailable' do
    allow(Legion::Extensions::Exec::Helpers::IsolatedRuby).to receive(:sandbox_available?).and_return(false)

    expect(Process).not_to receive(:spawn)
    result = public_call.call(source: source, module_name: 'PublicCallFixture', payloads: payloads)

    expect(result).to eq(success: false, reason: :isolation_unavailable)
  end

  it 'rejects child output over the boundary', if: RUBY_PLATFORM.include?('darwin') do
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

  it 'rejects protected paths that reference a missing location' do
    allow(Legion::Extensions::Exec::Helpers::IsolatedRuby).to receive(:sandbox_available?).and_return(true)

    result = public_call.call(source: source, module_name: 'PublicCallFixture', payloads: payloads,
                              protected_paths: ['/nonexistent/protected-root'])

    expect(result).to eq(success: false, reason: :invalid_boundary)
  end

  context 'with OS-level isolation enforcement', if: RUBY_PLATFORM.include?('darwin') do
    it 'requires the native runtime on macOS' do
      expect(Legion::Extensions::Exec::Helpers::IsolatedRuby).to be_available
      expect(Legion::Extensions::Exec::Helpers::IsolatedRuby).to be_sandbox_available
    end

    let(:probe_source) do
      <<~RUBY
        require 'socket'

        module PublicCallBoundaryFixture
          def self.call(probe:, path: nil, **)
            attempt(probe: probe, path: path)
          rescue SystemCallError => e
            { allowed: false, error: e.class.name.split('::').last }
          end

          def self.attempt(probe:, path:)
            case probe
            when 'read'
              { allowed: true, bytes: File.read(path).bytesize }
            when 'write'
              File.write(path, 'candidate-probe')
              { allowed: true }
            when 'socket'
              s = TCPSocket.new('127.0.0.1', 1)
              s.close
              { allowed: true }
            when 'child'
              pid = Process.fork { exit 0 }
              Process.waitpid(pid)
              { allowed: true }
            else
              raise ArgumentError, 'unknown probe'
            end
          end
        end
      RUBY
    end

    it 'denies reads of protected paths from the candidate' do
      Dir.mktmpdir('boundary-spec-') do |dir|
        protected_dir = File.join(dir, 'protected')
        Dir.mkdir(protected_dir)
        File.write(File.join(protected_dir, 'secret.txt'), 'controller-only')

        result = public_call.call(
          source: probe_source, module_name: 'PublicCallBoundaryFixture',
          payloads: [{ probe: 'read', path: File.join(protected_dir, 'secret.txt') }],
          protected_paths: [protected_dir]
        )

        expect(result).to include(success: true)
        expect(result.dig(:observations, 0, :output)).to eq(allowed: false, error: 'EPERM')
        expect(File.read(File.join(protected_dir, 'secret.txt'))).to eq('controller-only')
      end
    end

    it 'denies writes outside the scratch area' do
      Dir.mktmpdir('boundary-spec-') do |dir|
        outside = File.join(dir, 'outside.txt')

        result = public_call.call(
          source: probe_source, module_name: 'PublicCallBoundaryFixture',
          payloads: [{ probe: 'write', path: outside }],
          protected_paths: [dir]
        )

        expect(result).to include(success: true)
        expect(result.dig(:observations, 0, :output)).to eq(allowed: false, error: 'EPERM')
        expect(File.exist?(outside)).to be(false)
      end
    end

    it 'denies undeclared network access and child processes' do
      result = public_call.call(
        source: probe_source, module_name: 'PublicCallBoundaryFixture',
        payloads: [{ probe: 'socket' }, { probe: 'child' }]
      )

      expect(result).to include(success: true)
      result.fetch(:observations).each do |row|
        expect(row.fetch(:output)).to eq(allowed: false, error: 'EPERM')
      end
    end

    it 'runs a legitimate candidate with its declared inputs and writable scratch' do
      source = <<~RUBY
        module PublicCallBoundaryFixture
          def self.call(value:, **)
            path = File.join(Dir.pwd, 'scratch-output.txt')
            File.write(path, value.to_s)
            { doubled: value * 2, scratch_writable: File.read(path) == value.to_s }
          end
        end
      RUBY

      result = public_call.call(source: source, module_name: 'PublicCallBoundaryFixture',
                                payloads: [{ value: 7 }])

      expect(result).to include(
        success:      true,
        observations: [{ output: { doubled: 14, scratch_writable: true }, unchanged: true }]
      )
    end

    it 'transports non-ASCII (UTF-8) payloads through the child without encoding errors' do
      source = <<~RUBY
        module PublicCallUnicodeFixture
          def self.call(text:, **)
            { echoed: text, bytes: text.bytesize, encoding: text.encoding.name }
          end
        end
      RUBY

      result = public_call.call(source: source, module_name: 'PublicCallUnicodeFixture',
                                payloads: [{ text: '北' }])

      expect(result).to include(success: true)
      expect(result.dig(:observations, 0, :output)).to include(echoed: '北', encoding: 'UTF-8')
    end
  end
end
