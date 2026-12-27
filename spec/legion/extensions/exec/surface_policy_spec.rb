# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Legion::Extensions::Exec, 'surface policy' do
  it 'declines remote and MCP discovery when included in a host' do
    host = Class.new { include Legion::Extensions::Exec }.new

    expect(host.remote_invocable?(caller: :local)).to be(false)
    expect(host.mcp_tools?(caller: :local)).to be(false)
    expect(host.mcp_tools_deferred?(caller: :local)).to be(false)
  end

  it 'preserves explicit singleton fleet settings' do
    Legion::Settings.with_overlay(extensions: { exec: { remote_invocable: true, mcp_tools: true } }) do
      expect(described_class.remote_invocable?).to be(true)
      expect(described_class.mcp_tools?).to be(true)
    end

    Legion::Settings.with_overlay(extensions: { exec: { remote_invocable: false, mcp_tools: false } }) do
      expect(described_class.remote_invocable?).to be(false)
      expect(described_class.mcp_tools?).to be(false)
    end
  end
end
