# frozen_string_literal: true

require 'spec_helper'
require 'open3'
require 'rbconfig'
require 'timeout'

RSpec.describe 'Exec runner definition DSL wiring' do
  let(:runner_files) do
    Dir[File.expand_path('../../../../../lib/legion/extensions/exec/runners/*.rb', __dir__)]
  end

  it 'extends Definitions before calling definition in runner modules' do
    offenders = runner_files.filter_map do |path|
      source = File.read(path)
      next unless source.include?('definition :')

      extend_index = source.index('extend Legion::Extensions::Definitions')
      definition_index = source.index('definition :')
      next if extend_index && extend_index < definition_index

      File.basename(path)
    end

    expect(offenders).to eq([])
  end

  it 'registers runner definitions at load time' do
    expect(Legion::Extensions::Exec::Runners::Git.definition_for(:status)[:mcp_prefix]).to eq('exec.git.status')
    expect(Legion::Extensions::Exec::Runners::Bundler.definition_for(:exec_rspec)[:mcp_prefix]).to eq('exec.bundler.exec_rspec')
  end

  it 'uses the actual selected published native owner rather than an Exec replacement' do
    native = Gem.loaded_specs.fetch('legionio')
    source = Legion::Extensions::Exec::Runners::Git.method(:definition).source_location.first

    expect(File.realpath(source)).to eq(File.realpath(File.join(native.full_gem_path, 'lib/legion/extensions/definitions.rb')))
  end

  it 'retains the published standalone metadata and execution entry points without activating the host' do
    observed = standalone_metadata(late_owner: false)

    expect(observed).to include(host_selected: false, standalone: true, metadata_retained: true,
                                direct_execution: true, local_verification: true)
  end

  it 'retains existing metadata when the actual native owner is loaded after standalone Exec' do
    observed = standalone_metadata(late_owner: true)

    expect(observed).to include(host_selected: false, standalone: true, metadata_retained: true, native_owner: true)
  end

  it 'keeps helper computations out of runner discovery and preserves existing HTTP method surfaces' do
    singleton_only = [Legion::Extensions::Exec::Runners::Git, Legion::Extensions::Exec::Runners::Filesystem,
                      Legion::Extensions::Exec::Runners::Bundler]
    singleton_only.each do |runner|
      expect(runner.public_instance_methods(false)).to eq([])
      expect(runner.private_instance_methods(false)).to eq([])
      expect(runner.singleton_methods(false).sort).to eq((runner.definitions.keys + [:trigger_words]).sort)
    end
    expect(Legion::Extensions::Exec::Runners::Shell.public_instance_methods(false).sort).to eq(%i[audit execute])
    expect(Legion::Extensions::Exec::Runners::Shell.private_instance_methods(false)).to eq([])
  end

  def standalone_metadata(late_owner:, **)
    sdk = File.expand_path('../../../../../lib', __dir__)
    owner = Gem.loaded_specs.fetch('legionio').full_gem_path
    script = <<~RUBY
      require 'legion/extensions/exec'
      runner = Legion::Extensions::Exec::Runners::Git
      before = runner.definitions
      standalone = runner.method(:definition).source_location.first.end_with?('/legion/extensions/exec.rb')
      host_selected = Gem.loaded_specs.key?('legionio')
      if ARGV.fetch(1) == 'late'
        $LOAD_PATH.unshift(File.join(ARGV.fetch(0), 'lib'))
        require 'legion/extensions/definitions'
      end
      native_file = File.join(ARGV.fetch(0), 'lib/legion/extensions/definitions.rb')
      execution = Legion::Extensions::Exec::Runners::Shell.execute(command: "ruby -e 'exit 0'", cwd: Dir.pwd)
      observed = {
        host_selected: host_selected, standalone: standalone, metadata_retained: before == runner.definitions,
        direct_execution: execution[:success] == true && execution[:exit_code] == 0,
        local_verification: Legion::Extensions::Exec::Runners::Bundler.respond_to?(:verify_project),
        native_owner: File.realpath(runner.method(:definition).source_location.first) == File.realpath(native_file)
      }
      File.binwrite(ARGV.fetch(2), Legion::JSON.dump(observed))
    RUBY
    environment = { 'RUBYOPT' => nil, 'BUNDLE_GEMFILE' => nil, 'BUNDLE_BIN_PATH' => nil,
                    'GEM_HOME' => Gem.dir, 'GEM_PATH' => Gem.path.join(File::PATH_SEPARATOR), 'LEGION_DNS_BOOTSTRAP' => 'false' }
    Dir.mktmpdir('exec-native-metadata-') do |directory|
      result_path = File.join(directory, 'metadata.json')
      stdout, stderr, status = Bundler.with_unbundled_env do
        Timeout.timeout(15) do
          Open3.capture3(environment, RbConfig.ruby, '--disable-gems', '-I', sdk, '-e', script,
                         owner, late_owner ? 'late' : 'standalone', result_path, chdir: directory)
        end
      end
      expect(status).to be_success, "standalone child exit=#{status.exitstatus}: #{stderr}\n#{stdout}"
      Legion::JSON.load(File.binread(result_path))
    end
  end
end
