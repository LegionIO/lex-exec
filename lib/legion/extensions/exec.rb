# frozen_string_literal: true

require 'securerandom'
require 'legion/settings/helper'
require 'legion/extensions/exec/settings'

unless defined?(Legion::Extensions::Definitions)
  module Legion
    module Extensions
      module Definitions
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

        private

        def own_definitions
          @own_definitions ||= {}
        end
      end
    end
  end
end

require_relative 'exec/version'
require_relative 'exec/helpers/constants'
require_relative 'exec/helpers/sandbox'
require_relative 'exec/helpers/result_parser'
require_relative 'exec/helpers/audit_log'
require_relative 'exec/helpers/checkpoint'
require_relative 'exec/helpers/worktree'
require_relative 'exec/helpers/repo_materializer'
require 'legion/extensions/exec/helpers/verified_write'
require 'legion/extensions/exec/helpers/checkout_identity'
require_relative 'exec/runners/shell'
require_relative 'exec/runners/git'
require_relative 'exec/runners/bundler'
require_relative 'exec/runners/filesystem'
require_relative 'exec/client'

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
