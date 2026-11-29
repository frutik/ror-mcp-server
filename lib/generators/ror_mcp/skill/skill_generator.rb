# frozen_string_literal: true

require "rails/generators"
require "mcp"

module RorMcp
  module Generators
    # rails generate ror_mcp:skill order-report [--server sales]
    class SkillGenerator < Rails::Generators::Base
      source_root File.expand_path("templates", __dir__)
      desc "Creates app/mcp/skills/<server>/<name>/SKILL.md, a playbook MCP clients load when a task needs it."

      argument :skill_name, type: :string, desc: "lowercase-with-hyphens, e.g. order-report"
      class_option :server, type: :string, desc: "Server key (default: the default server)"

      def check_name
        return if name.match?(MCP::Skill::NAME_PATTERN) && name.length <= MCP::Skill::MAX_NAME_LENGTH

        raise Thor::Error, "Skill names are lowercase letters, digits and single hyphens " \
                           "(at most #{MCP::Skill::MAX_NAME_LENGTH} characters): #{name.inspect}"
      end

      def create_skill
        template "SKILL.md.tt", File.join(root, name, "SKILL.md")
      end

      # The SDK publishes every file in the directory, editor backups included.
      def ignore_backups
        path = "app/mcp/skills/.gitignore"
        create_file(path, "*~\n") unless File.exist?(File.join(destination_root, path))
      end

      def show_configuration
        say "Add to the #{server.inspect} server in config/initializers/ror_mcp.rb (once per server):"
        say %(  skills: Rails.root.join("#{root}"))
      end

      private

      def name
        skill_name.to_s.underscore.dasherize
      end

      def server
        options[:server] || "default"
      end

      def root
        "app/mcp/skills/#{server}"
      end
    end
  end
end
