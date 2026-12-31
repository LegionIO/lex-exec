# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Exec
      def self.default_settings(**)
        {
          remote_invocable: true,
          mcp_tools:        true,
          python:           { virtualenv: ENV.fetch('LEGION_PYTHON_VENV', File.expand_path('~/.legionio/python')) },
          worktree:         { base_dir: '.legion-worktrees' },
          materialization:  { strategy: :clone, repo_base: '/tmp/legion-repos' },
          git:              { depth: nil },
          isolation:        {
            timeout_seconds: 15, output_bytes: 1_048_576, input_bytes: 1_048_576,
            source_bytes: 65_536, max_files: 512, python_runtime: nil
          },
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
