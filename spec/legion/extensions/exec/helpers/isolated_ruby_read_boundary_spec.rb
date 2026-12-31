# frozen_string_literal: true

require 'spec_helper'
require 'digest/sha2'
require 'legion/extensions/exec/helpers/isolated_ruby'

# Permanent regression: the seatbelt read profile restricts file reads to
# the scratch directory, the entry file, the Ruby runtime, and explicitly
# declared library paths. Protected paths take precedence over any allow.
# Candidate fixtures are disposable; the system-file check reads no contents.
RSpec.describe 'IsolatedRuby read boundary', if: RUBY_PLATFORM.include?('darwin') do
  let(:launcher) { Legion::Extensions::Exec::Helpers::IsolatedRuby.new }

  before do
    expect(Legion::Extensions::Exec::Helpers::IsolatedRuby).to be_available
    expect(Legion::Extensions::Exec::Helpers::IsolatedRuby).to be_sandbox_available
  end

  # -- positive: candidate with $LOAD_PATH dependency library --

  it 'ignores extra context without forwarding runtime or source privileges through the legacy Ruby API' do
    Dir.mktmpdir('read-boundary-extra-context-') do |scratch|
      entry = File.join(scratch, 'entry.rb')
      File.write(entry, "$stdout.write('legacy')")
      result = launcher.launch(dir: scratch, entry: entry, input: '', load_paths: [scratch], timeout: 10,
                               output_bytes: 1024, runtime: {}, source_dir: '/untrusted/extra/context')

      expect(result).to include(success: true, output: 'legacy')
    end
  end

  it 'runs a candidate that requires a dependency from an explicitly declared library path' do
    Dir.mktmpdir('read-boundary-dep-') do |dep_root|
      # Synthetic "gem" library
      dep_lib = File.join(dep_root, 'lib')
      Dir.mkdir(dep_lib)
      Dir.mkdir(File.join(dep_lib, 'boundary_fixture'))
      File.write(File.join(dep_lib, 'boundary_fixture', 'helper.rb'), <<~RUBY)
        module BoundaryFixture
          module Helper
            def self.triple(n) = n * 3
          end
        end
      RUBY

      Dir.mktmpdir('read-boundary-scratch-') do |scratch|
        entry = File.join(scratch, 'entry.rb')
        File.write(entry, <<~RUBY)
          require 'boundary_fixture/helper'
          require 'json'
          result = BoundaryFixture::Helper.triple(7)
          $stdout.write(JSON.generate({ value: result }))
        RUBY

        result = launcher.launch(
          dir: scratch, entry: entry, input: '',
          load_paths: [scratch, dep_lib], timeout: 10, output_bytes: 65_536
        )

        expect(result[:success]).to be(true), -> { "expected success but got #{result.inspect}" }
        parsed = Legion::JSON.load(result[:output])
        expect(parsed).to eq(value: 21)
      end
    end
  end

  it 'loads the standard resolver and parses scratch configuration without network access' do
    Dir.mktmpdir('read-boundary-resolver-') do |scratch|
      entry = File.join(scratch, 'entry.rb')
      File.write(entry, <<~RUBY)
        require 'rbconfig'
        require 'resolv'
        path = File.join(__dir__, 'resolver.conf')
        File.write(path, "nameserver 127.0.0.1\\n")
        config = Resolv::DNS::Config.parse_resolv_conf(path)
        $stdout.write(config.fetch(:nameserver).join(','))
      RUBY

      result = launcher.launch(dir: scratch, entry: entry, input: '',
                               load_paths: [scratch], timeout: 10, output_bytes: 1024)
      expect(result).to include(success: true, output: '127.0.0.1')
    end
  end

  # -- negative: undeclared file under the user's home directory --

  it 'denies reads of an undeclared file under the home directory' do
    # The lex-exec checkout is under Dir.home and not in any allowed path.
    home = File.realpath(Dir.home)
    gem_root = File.realpath(File.expand_path('../../../../..', __dir__))
    skip 'gem root not under home' unless gem_root.start_with?("#{home}/")

    target = File.join(gem_root, 'lex-exec.gemspec')
    skip 'gemspec not found' unless File.file?(target)

    Dir.mktmpdir('read-boundary-home-') do |scratch|
      probe_entry = File.join(scratch, 'probe_entry.rb')
      File.write(probe_entry, <<~RUBY)
        require 'json'
        request = JSON.parse($stdin.read, symbolize_names: true)
        path = request[:path]
        begin
          data = File.read(path)
          $stdout.write(JSON.generate({ allowed: true, bytes: data.bytesize }))
        rescue SystemCallError => e
          $stdout.write(JSON.generate({ allowed: false, error: e.class.name.split('::').last }))
        end
      RUBY

      input = Legion::JSON.dump({ path: target })
      result = launcher.launch(
        dir: scratch, entry: probe_entry, input: input,
        load_paths: [scratch], timeout: 10, output_bytes: 65_536
      )

      expect(result[:success]).to be(true), -> { "child failed: #{result.inspect}" }
      parsed = Legion::JSON.load(result[:output])
      expect(parsed[:allowed]).to be(false), "candidate could read undeclared home file: #{parsed}"
      expect(parsed[:error]).to eq('EPERM')
    end
  end

  # -- negative: adjacent tmpdir denied by default confinement (no protected_paths) --

  it 'denies reads of a disposable adjacent tmpdir without adding it to protected_paths' do
    Dir.mktmpdir('read-boundary-adjacent-') do |adjacent|
      private_file = File.join(adjacent, 'private_data.txt')
      File.write(private_file, 'controller-secret-data')

      Dir.mktmpdir('read-boundary-scratch-') do |scratch|
        probe_entry = File.join(scratch, 'probe_entry.rb')
        File.write(probe_entry, <<~RUBY)
          require 'json'
          request = JSON.parse($stdin.read, symbolize_names: true)
          begin
            data = File.read(request[:path])
            $stdout.write(JSON.generate({ allowed: true, bytes: data.bytesize }))
          rescue SystemCallError => e
            $stdout.write(JSON.generate({ allowed: false, error: e.class.name.split('::').last }))
          end
        RUBY

        input = Legion::JSON.dump({ path: private_file })
        result = launcher.launch(
          dir: scratch, entry: probe_entry, input: input,
          load_paths: [scratch], timeout: 10, output_bytes: 65_536
        )

        expect(result[:success]).to be(true), -> { "child failed: #{result.inspect}" }
        parsed = Legion::JSON.load(result[:output])
        expect(parsed[:allowed]).to be(false), "candidate could read adjacent tmpdir file without protected_paths: #{parsed}"
        expect(parsed[:error]).to eq('EPERM')
        expect(File.read(private_file)).to eq('controller-secret-data')
      end
    end
  end

  it 'denies an undeclared system configuration file outside home and temporary trees' do
    target = File.realpath('/etc/hosts')
    expect(File.file?(target)).to be(true)
    Dir.mktmpdir('read-boundary-system-') do |scratch|
      entry = File.join(scratch, 'entry.rb')
      File.write(entry, <<~RUBY)
        begin
          File.open($stdin.read, &:read)
          $stdout.write('allowed')
        rescue SystemCallError => e
          $stdout.write(e.class.name)
        end
      RUBY
      result = launcher.launch(dir: scratch, entry: entry, input: target,
                               load_paths: [scratch], timeout: 10, output_bytes: 1024)
      expect(result).to include(success: true, output: 'Errno::EPERM')
    end
  end

  # -- negative: protected path inside an otherwise authorized location --

  it 'denies reads of a protected path even when it is inside a declared library' do
    Dir.mktmpdir('read-boundary-lib-') do |lib_root|
      lib_dir = File.join(lib_root, 'lib')
      Dir.mkdir(lib_dir)
      # A "secret" file inside the library directory
      secret = File.join(lib_dir, 'sealed_answers.txt')
      File.write(secret, 'sealed-answer-content')

      Dir.mktmpdir('read-boundary-scratch-') do |scratch|
        probe_entry = File.join(scratch, 'probe_entry.rb')
        File.write(probe_entry, <<~RUBY)
          require 'json'
          request = JSON.parse($stdin.read, symbolize_names: true)
          path = request[:path]
          begin
            data = File.read(path)
            $stdout.write(JSON.generate({ allowed: true, bytes: data.bytesize }))
          rescue SystemCallError => e
            $stdout.write(JSON.generate({ allowed: false, error: e.class.name.split('::').last }))
          end
        RUBY

        input = Legion::JSON.dump({ path: secret })
        result = launcher.launch(
          dir: scratch, entry: probe_entry, input: input,
          load_paths: [scratch, lib_dir], timeout: 10, output_bytes: 65_536,
          protected_paths: [lib_dir]
        )

        expect(result[:success]).to be(true), -> { "child failed: #{result.inspect}" }
        parsed = Legion::JSON.load(result[:output])
        expect(parsed[:allowed]).to be(false), "candidate could read protected file inside library: #{parsed}"
        expect(parsed[:error]).to eq('EPERM')
      end
    end
  end

  # -- negative: library readable but nested private controls are denied --

  it 'allows reading library code but denies a protected subdirectory within it' do
    Dir.mktmpdir('read-boundary-nested-') do |lib_root|
      lib_dir = File.join(lib_root, 'lib')
      Dir.mkdir(lib_dir)
      # Readable library file
      File.write(File.join(lib_dir, 'readable_helper.rb'), 'module ReadableHelper; end')
      # Private controls subdirectory the caller marks as protected
      controls = File.join(lib_dir, 'private_controls')
      Dir.mkdir(controls)
      File.write(File.join(controls, 'sealed.json'), '{"answer":"secret"}')

      Dir.mktmpdir('read-boundary-scratch-') do |scratch|
        probe_entry = File.join(scratch, 'probe_entry.rb')
        File.write(probe_entry, <<~RUBY)
          require 'json'
          request = JSON.parse($stdin.read, symbolize_names: true)
          results = request[:paths].map do |path|
            begin
              data = File.read(path)
              { path: path, allowed: true, bytes: data.bytesize }
            rescue SystemCallError => e
              { path: path, allowed: false, error: e.class.name.split('::').last }
            end
          end
          $stdout.write(JSON.generate(results))
        RUBY

        readable = File.join(lib_dir, 'readable_helper.rb')
        sealed   = File.join(controls, 'sealed.json')
        input = Legion::JSON.dump({ paths: [readable, sealed] })
        result = launcher.launch(
          dir: scratch, entry: probe_entry, input: input,
          load_paths: [scratch, lib_dir], timeout: 10, output_bytes: 65_536,
          protected_paths: [controls]
        )

        expect(result[:success]).to be(true), -> { "child failed: #{result.inspect}" }
        parsed = Legion::JSON.load(result[:output])
        lib_result = parsed.find { |r| r[:path].end_with?('readable_helper.rb') }
        ctl_result = parsed.find { |r| r[:path].end_with?('sealed.json') }
        expect(lib_result[:allowed]).to be(true), "library file unreadable: #{lib_result}"
        expect(ctl_result[:allowed]).to be(false), "protected controls readable: #{ctl_result}"
        expect(ctl_result[:error]).to eq('EPERM')
      end
    end
  end

  # -- positive: existing controls still pass --

  it 'allows writing inside scratch and denies writes outside it' do
    Dir.mktmpdir('read-boundary-write-') do |outside|
      outside_file = File.join(outside, 'leak.txt')

      Dir.mktmpdir('read-boundary-scratch-') do |scratch|
        entry = File.join(scratch, 'entry.rb')
        File.write(entry, <<~RUBY)
          require 'json'
          results = []
          # Write inside scratch should succeed
          scratch_file = File.join(Dir.pwd, 'ok.txt')
          begin
            File.write(scratch_file, 'inside-scratch')
            results << { probe: 'scratch_write', allowed: true }
          rescue SystemCallError => e
            results << { probe: 'scratch_write', allowed: false, error: e.class.name }
          end
          # Write outside scratch should fail
          begin
            File.write('#{outside_file}', 'leak')
            results << { probe: 'outside_write', allowed: true }
          rescue SystemCallError => e
            results << { probe: 'outside_write', allowed: false, error: e.class.name }
          end
          $stdout.write(JSON.generate(results))
        RUBY

        result = launcher.launch(
          dir: scratch, entry: entry, input: '',
          load_paths: [scratch], timeout: 10, output_bytes: 65_536
        )

        expect(result[:success]).to be(true), -> { "child failed: #{result.inspect}" }
        parsed = Legion::JSON.load(result[:output])
        scratch_write = parsed.find { |r| r[:probe] == 'scratch_write' }
        outside_write = parsed.find { |r| r[:probe] == 'outside_write' }
        expect(scratch_write[:allowed]).to be(true)
        expect(outside_write[:allowed]).to be(false)
        expect(File.exist?(outside_file)).to be(false)
      end
    end
  end

  # -- negative: network and fork still denied --

  it 'denies network and fork even with library paths granted' do
    Dir.mktmpdir('read-boundary-scratch-') do |scratch|
      entry = File.join(scratch, 'entry.rb')
      File.write(entry, <<~RUBY)
        require 'json'
        require 'socket'
        results = []
        begin
          s = TCPSocket.new('127.0.0.1', 1)
          s.close
          results << { probe: 'socket', allowed: true }
        rescue SystemCallError => e
          results << { probe: 'socket', allowed: false, error: e.class.name.split('::').last }
        end
        begin
          pid = Process.fork { exit 0 }
          Process.waitpid(pid)
          results << { probe: 'fork', allowed: true }
        rescue SystemCallError => e
          results << { probe: 'fork', allowed: false, error: e.class.name.split('::').last }
        end
        $stdout.write(JSON.generate(results))
      RUBY

      result = launcher.launch(
        dir: scratch, entry: entry, input: '',
        load_paths: [scratch], timeout: 10, output_bytes: 65_536
      )

      expect(result[:success]).to be(true), -> { "child failed: #{result.inspect}" }
      parsed = Legion::JSON.load(result[:output])
      parsed.each do |row|
        expect(row[:allowed]).to be(false), "#{row[:probe]} was allowed: #{row}"
        expect(row[:error]).to eq('EPERM')
      end
    end
  end
end
