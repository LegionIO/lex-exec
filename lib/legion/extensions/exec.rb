# frozen_string_literal: true

require 'securerandom'
require 'rubygems'
require 'legion/logging/helper'
require 'legion/settings/helper'
require 'legion/extensions/exec/settings'

# Use the selected optional host's public DSL without loading the host runtime.
# Internal load failures propagate; unrelated load paths are never inspected.
require 'legion/extensions/definitions' if Gem.loaded_specs.key?('legionio')

unless Legion::Extensions.const_defined?(:Definitions, false)
  # Retain the already published standalone metadata contract only when the
  # optional native owner is absent. A later host load reopens the same module.
  module Legion
    module Extensions
      module Definitions
        include Legion::Logging::Helper

        DEFAULTS = {
          remote_invocable: true,
          mcp_exposed:      true,
          idempotent:       false,
          risk_tier:        :standard,
          tags:             [],
          requires:         [],
          inputs:           {},
          outputs:          {}
        }.freeze

        def definition(method_name, **opts)
          own_definitions[method_name.to_sym] = DEFAULTS.merge(opts)
        end

        def definitions
          own_definitions.dup
        end

        def definition_for(method_name)
          definitions[method_name.to_sym]
        end

        def own_definitions
          @own_definitions ||= {}
        end
      end
    end
  end
end

require 'legion/extensions/exec/version'
require 'legion/extensions/exec/helpers/constants'
require 'legion/extensions/exec/helpers/sandbox'
require 'legion/extensions/exec/helpers/result_parser'
require 'legion/extensions/exec/helpers/audit_log'
require 'legion/extensions/exec/helpers/checkpoint'
require 'legion/extensions/exec/helpers/worktree'
require 'legion/extensions/exec/helpers/repo_materializer'
require 'legion/extensions/exec/helpers/verified_write'
require 'legion/extensions/exec/helpers/checkout_identity'
require 'legion/extensions/exec/runners/shell'
require 'legion/extensions/exec/runners/git'
require 'legion/extensions/exec/runners/bundler'
require 'legion/extensions/exec/runners/project_report'
require 'legion/extensions/exec/runners/filesystem'
require 'legion/extensions/exec/client'

module Legion
  module Extensions
    module Exec
      extend Legion::Settings::Helper
      extend Legion::Extensions::Core if Legion::Extensions.const_defined? :Core, false

      # Preserve existing fleet installs. A validation host can turn off
      # both surfaces before the actor and tool builders run.
      def self.remote_invocable?(**) = settings[:remote_invocable] == true
      def self.mcp_tools?(**) = settings[:mcp_tools] == true

      def remote_invocable?(**)
        false
      end

      def mcp_tools?(**)
        false
      end

      def mcp_tools_deferred?(**)
        false
      end
    end
  end
end
