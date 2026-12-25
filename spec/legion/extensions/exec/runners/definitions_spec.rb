# frozen_string_literal: true

require 'spec_helper'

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
    expect(Legion::Extensions::Exec::Runners::Filesystem.definition_for(:pwd)[:mcp_prefix]).to eq('exec.filesystem.pwd')
    expect(Legion::Extensions::Exec::Runners::Bundler.definition_for(:exec_rspec)[:mcp_prefix]).to eq('exec.bundler.exec_rspec')
  end
end
