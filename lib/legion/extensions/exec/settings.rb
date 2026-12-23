# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Exec
      def self.default_settings(**)
        {
          remote_invocable: true,
          mcp_tools:        true,
          verification:     {
            timeout_seconds: 300,
            report_bytes:    16_777_216
          }
        }
      end
    end
  end
end

Legion::Settings.get.load_module_settings(extensions: { exec: Legion::Extensions::Exec.default_settings })
