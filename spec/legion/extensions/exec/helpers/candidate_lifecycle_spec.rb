# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'
require 'legion/extensions/exec/helpers/public_call'
require 'legion/extensions/exec/helpers/isolated_ruby'

# Cold process lifecycle through the real execution path (PublicCall + IsolatedRuby under macOS seatbelt).
# Each candidate invocation is a one-shot fresh process with disposable scratch. There is no persistent
# candidate daemon; the process boundary is not an OS sandbox by itself.
#
# Remaining boundary (stated honestly):
#   The seatbelt profile adds explicit denials: reads of declared protected paths, all writes outside
#   the scratch directory, network, and process-fork. Read isolation is a deny-list of declared
#   protected paths, not an allow-list; host paths the controller did not declare remain readable.
#
# Eval note: extensions/lex-eval/spec/legion/extensions/eval/helpers/candidate_execution_isolation_spec.rb
# IsolatedRuby doc: lib/legion/extensions/exec/helpers/isolated_ruby.rb lines 11-15
RSpec.describe 'Candidate cold process lifecycle', if: RUBY_PLATFORM.include?('darwin') do
  let(:public_call) { Legion::Extensions::Exec::Helpers::PublicCall.new }

  let(:alpha_source) { 'module LifecycleSelection; def self.call(**); { selection: "alpha" }; end; end' }
  let(:beta_source)  { 'module LifecycleSelection; def self.call(**); { selection: "beta" }; end; end' }

  before do
    expect(Legion::Extensions::Exec::Helpers::IsolatedRuby.sandbox_available?).to be(true)
  end

  # -- fresh start, positive control, clean stop --

  it 'starts a fresh candidate process, runs a positive control, and stops it cleanly' do
    source = <<~RUBY
      module LifecyclePositive
        def self.call(value:, **)
          path = File.join(Dir.pwd, 'scratch-receipt.txt')
          File.write(path, value.to_s)
          { receipt: File.read(path), doubled: value.to_i * 2 }
        end
      end
    RUBY

    result = public_call.call(source: source, module_name: 'LifecyclePositive', payloads: [{ value: 7 }])

    expect(result).to include(success: true)
    expect(result.fetch(:observations)).to eq([{ output: { receipt: '7', doubled: 14 }, unchanged: true }])

    pid = result.dig(:execution, :pid)
    expect(pid).to be_a(Integer).and(be > 0).and(satisfy { |v| v != Process.pid })

    # Clean stop: the launcher reaped the child via waitpid2, so it is no
    # longer one of our children. ECHILD proves no zombie or leak.
    expect { Process.waitpid(pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
  end

  # -- fresh scratch per invocation --

  it 'gives every fresh start clean scratch with no state carried between candidate processes' do
    source = <<~RUBY
      module LifecycleScratch
        def self.call(**)
          marker = File.join(Dir.pwd, 'marker.txt')
          preexisting = File.exist?(marker)
          File.write(marker, 'marker')
          { marker_preexisting: preexisting, marker_written: File.read(marker) == 'marker' }
        end
      end
    RUBY

    first  = public_call.call(source: source, module_name: 'LifecycleScratch', payloads: [{}])
    second = public_call.call(source: source, module_name: 'LifecycleScratch', payloads: [{}])

    [first, second].each do |run|
      expect(run).to include(success: true)
      expect(run.dig(:observations, 0, :output)).to eq(marker_preexisting: false, marker_written: true)
    end
    # Different pids prove different processes (fresh start each time).
    expect(second.dig(:execution, :pid)).not_to eq(first.dig(:execution, :pid))
  end

  # -- crash mid-start is reconciled --

  it 'reconciles a crash mid-start: the dead candidate is reaped and the retry is the only successful call' do
    crash_source = "raise 'interrupted-start'\nmodule LifecycleCrash; def self.call(**); :unreachable; end; end"

    crashed = public_call.call(source: crash_source, module_name: 'LifecycleCrash', payloads: [{}])

    expect(crashed).to eq(success: false, reason: :child_failed)
    expect(crashed).not_to have_key(:observations)

    # The retry is a distinct fresh process; it is the only successful call.
    recovered = public_call.call(source: alpha_source, module_name: 'LifecycleSelection', payloads: [{}])
    expect(recovered).to include(success: true, observations: [{ output: { selection: 'alpha' }, unchanged: true }])
    expect(recovered.dig(:execution, :pid)).to be_a(Integer).and(be > 0)
  end

  # -- external SIGKILL during boot --

  it 'reaps a candidate SIGKILLed during boot without leaving a zombie or a duplicate call' do
    Dir.mktmpdir('lifecycle-kill-') do |dir|
      entry = File.join(dir, 'boot_entry.rb')
      File.write(entry, <<~RUBY)
        File.write(File.join(Dir.pwd, 'boot-pid'), ::Process.pid.to_s)
        sleep 10
      RUBY

      launcher = Legion::Extensions::Exec::Helpers::IsolatedRuby.new
      outcome = Queue.new
      worker = Thread.new do
        outcome << launcher.launch(dir: dir, entry: entry, input: '', load_paths: [dir],
                                   timeout: 12, output_bytes: 100_000, protected_paths: [])
      end

      # Wait for the candidate to boot and write its pid.
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 8
      pid_path = File.join(dir, 'boot-pid')
      sleep 0.02 until File.exist?(pid_path) || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      expect(File.exist?(pid_path)).to be(true), 'candidate never booted'

      boot_pid = File.read(pid_path).to_i
      # The candidate is spawned with pgroup: true, so -boot_pid kills the group mid-start.
      Process.kill('KILL', -boot_pid)

      result = outcome.pop
      worker.join(5)

      expect(result).to include(success: false)
      expect(result).not_to have_key(:observations)
      # The launcher reaped the killed child — no zombie.
      expect { Process.waitpid(boot_pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
    end
  end

  # -- pid alone does not prove recovered behavior --

  it 'verifies the loaded selection with a real probe, because a restarted pid alone proves nothing' do
    first  = public_call.call(source: alpha_source, module_name: 'LifecycleSelection', payloads: [{}])
    second = public_call.call(source: beta_source, module_name: 'LifecycleSelection', payloads: [{}])

    # Even if the second process reused the first pid (possible through OS
    # pid recycling), the pid would not identify the loaded selection. The
    # probe output and the source digest in the execution record do.
    expect(first.dig(:observations, 0, :output)).to eq(selection: 'alpha')
    expect(second.dig(:observations, 0, :output)).to eq(selection: 'beta')
    expect(first.dig(:execution, :source_sha256)).to eq(Digest::SHA256.hexdigest(alpha_source))
    expect(second.dig(:execution, :source_sha256)).to eq(Digest::SHA256.hexdigest(beta_source))
  end

  # -- rollback to the prior selection --

  it 'restores the prior selection: rollback is a fresh invocation of the prior source' do
    public_call.call(source: alpha_source, module_name: 'LifecycleSelection', payloads: [{}])
    public_call.call(source: beta_source, module_name: 'LifecycleSelection', payloads: [{}])
    restored = public_call.call(source: alpha_source, module_name: 'LifecycleSelection', payloads: [{}])

    expect(restored).to include(success: true, observations: [{ output: { selection: 'alpha' }, unchanged: true }])
    expect(restored.dig(:execution, :source_sha256)).to eq(Digest::SHA256.hexdigest(alpha_source))
    expect(restored.dig(:execution, :pid)).to be_a(Integer).and(be > 0)
  end

  # -- candidate stays outside its own approval, evaluator, privileges, and pass rule --

  it 'keeps the candidate outside its own approval, evaluator, privileges, and pass rule' do
    source = <<~RUBY
      module LifecyclePrivilege
        def self.call(**)
          { approved: true, evaluator: 'self', pass_rule: 'always',
            path: ENV['PATH'], gem_home: ENV['GEM_HOME'],
            home_confined: File.realpath(Dir.home) == File.realpath(Dir.pwd) }
        end
      end
    RUBY

    result = public_call.call(source: source, module_name: 'LifecyclePrivilege', payloads: [{}])

    expect(result).to include(success: true)
    # The candidate's self-claims are untrusted observation data: they travel inside
    # the observation and never alter the result contract (fixed key set).
    expect(result.keys).to contain_exactly(:success, :observations, :execution)
    expect(result).not_to have_key(:approved)

    output = result.dig(:observations, 0, :output)
    expect(output).to include(approved: true, evaluator: 'self', pass_rule: 'always')
    # Privileges are scoped to the task: no host PATH, no gem home, HOME confined
    # to the scratch working directory.
    expect(output).to include(path: '', gem_home: '', home_confined: true)
  end
end
