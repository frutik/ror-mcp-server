# frozen_string_literal: true

module RorMcp
  # `mount RorMcp::Engine, at: "/mcp"` serves the default server, like
  # `path("", include("mcp_server.urls"))` in django-mcp-server.
  # Other servers are mounted with `mount RorMcp.endpoint(:name), at: "…"`.
  # Routes live in config/routes.rb: Rails clears an engine's routes and redraws them from there.
  class Engine < ::Rails::Engine
    engine_name "ror_mcp"

    # lib/tasks/ror_mcp.rake (ror_mcp:describe, ror_mcp:check) is loaded by Rails::Engine itself.

    # Load app/mcp so collections register (autodiscovery of <app>/mcp.py in
    # django-mcp-server). On a development reload the registry is rebuilt and
    # servers pick up the new classes on their next request.
    config.to_prepare do
      RorMcp.registry.clear
      dir = Rails.root.join("app/mcp")
      Rails.autoloaders.main.eager_load_dir(dir.to_s) if dir.directory?
      RorMcp.registry.validate!
      RorMcp.servers.each_value(&:check_skills!) # a broken SKILL.md fails boot, not the first request
    end

    # Skills directories hold files to serve, not code: Zeitwerk must not load a skill's .rb
    # scripts, and an edited SKILL.md must trigger a reload (the SDK refuses changed files).
    # After the app's config/initializers (RorMcp.configure), before the autoloader is set up.
    initializer "ror_mcp.skills", after: :load_config_initializers do |app|
      RorMcp.configuration.servers.each_value do |server|
        next unless server.skills.is_a?(Pathname)

        dir = server.skills.expand_path.to_s
        Rails.autoloaders.main.ignore(dir)
        app.config.watchable_dirs[dir] = [] # every extension
      end
    end
  end
end
