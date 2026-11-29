# frozen_string_literal: true

require "rack/test"
require "tmpdir"

# `skills:` publishes SKILL.md playbooks through the MCP Skills extension (SEP-2640, ADR 0016).
RSpec.describe "skills:" do
  include Rack::Test::Methods

  let(:app) do
    Rack::Builder.new do
      map("/mcp/ops") { run RorMcp.endpoint(:ops) }
      map("/mcp/plain") { run RorMcp.endpoint(:plain) }
    end
  end

  let(:skills_root) { Pathname.new(Dir.mktmpdir("ror_mcp_skills")) }

  after do
    FileUtils.rm_rf(skills_root)
    RorMcp.reset!
  end

  def skill(name, frontmatter: "name: #{name}\ndescription: How to #{name}.", body: "Steps.", root: skills_root)
    FileUtils.mkdir_p(root.join(name))
    File.write(root.join(name, "SKILL.md"), "---\n#{frontmatter}\n---\n\n#{body}\n")
  end

  def configure(skills = skills_root)
    RorMcp.reset!
    RorMcp.configure do |c|
      c.server :ops, stateless: true, skills: skills
      c.server :plain, stateless: true
    end
  end

  def rpc(method, params = {}, path: "/mcp/ops", name: nil)
    meta = { "io.modelcontextprotocol/protocolVersion" => "2026-07-28", "io.modelcontextprotocol/clientCapabilities" => {},
             "io.modelcontextprotocol/clientInfo" => { name: "spec", version: "0" } }
    env = { "CONTENT_TYPE" => "application/json", "HTTP_ACCEPT" => "application/json, text/event-stream",
            "HTTP_MCP_PROTOCOL_VERSION" => "2026-07-28", "HTTP_MCP_METHOD" => method }
    env["HTTP_MCP_NAME"] = name if name
    post path, JSON.generate(jsonrpc: "2.0", id: 1, method: method, params: params.merge(_meta: meta)), env
    JSON.parse(last_response.body)
  end

  it "advertises the extension and lists, describes and serves the skill" do
    skill("order-report", body: "Group orders by status.")
    configure

    expect(rpc("server/discover").dig("result", "capabilities", "extensions")).to have_key("io.modelcontextprotocol/skills")

    listed = rpc("skills/list").dig("result", "skills")
    expect(listed.map { |s| s["uri"] }).to eq(["skill://order-report/SKILL.md"])
    expect(listed.first["frontmatter"]).to eq("name" => "order-report", "description" => "How to order-report.")

    read = rpc("resources/read", { uri: "skill://order-report/SKILL.md" }, name: "skill://order-report/SKILL.md")
    expect(read.dig("result", "contents", 0, "text")).to include("Group orders by status.")
  end

  it "serves supporting files with the skill" do
    skill("order-report")
    File.write(skills_root.join("order-report", "example.json"), '{"status": "paid"}')
    configure

    entry = rpc("skills/list").dig("result", "skills", 0)
    expect(entry["resources"].map { |r| r["uri"] }).to contain_exactly("skill://order-report/SKILL.md",
                                                                       "skill://order-report/example.json")
  end

  it "leaves a server without skills: as it was" do
    skill("order-report")
    configure

    expect(rpc("server/discover", path: "/mcp/plain").dig("result", "capabilities")).not_to have_key("extensions")
  end

  it "takes a String path and an Array of MCP::Skill" do
    skill("order-report")
    configure(skills_root.to_s)
    expect(RorMcp.server(:ops).resolved_skills.map(&:name)).to eq(["order-report"])

    configure(MCP::Skill.from_directory(skills_root.to_s))
    expect(rpc("skills/list").dig("result", "skills").size).to eq(1)
  end

  it "lets two servers publish a skill of the same name" do
    other = skills_root.join("other")
    skill("order-report", root: skills_root.join("ops"))
    skill("order-report", root: other)
    RorMcp.reset!
    RorMcp.configure do |c|
      c.server :ops, stateless: true, skills: skills_root.join("ops")
      c.server :plain, stateless: true, skills: other
    end

    expect(rpc("skills/list").dig("result", "skills").size).to eq(1)
    expect(rpc("skills/list", path: "/mcp/plain").dig("result", "skills").size).to eq(1)
  end

  it "refuses anything but a path or MCP::Skill objects at configure time" do
    expect { RorMcp.configure { |c| c.server :ops, skills: [:nope] } }
      .to raise_error(RorMcp::ConfigurationError, /skills: takes a directory path/)
  end

  {
    "a name that differs from its directory" => ["order-report", "name: other-name\ndescription: x."],
    "no description" => ["order-report", "name: order-report"],
    "a name breaking the naming rules" => ["Order_Report", "name: Order_Report\ndescription: x."],
  }.each do |problem, (dir, frontmatter)|
    it "fails the boot check for #{problem}, naming the server" do
      skill(dir, frontmatter: frontmatter)
      configure

      expect { RorMcp.server(:ops).check_skills! }.to raise_error(RorMcp::ConfigurationError, /MCP server :ops skills:/)
    end
  end

  it "fails the boot check for a directory without skills" do
    configure

    expect { RorMcp.server(:ops).check_skills! }.to raise_error(RorMcp::ConfigurationError, /No directory holding a SKILL.md/)
  end

  it "fails the boot check for a SKILL.md at the root" do
    File.write(skills_root.join("SKILL.md"), "---\nname: x\ndescription: x.\n---\n")
    configure

    expect { RorMcp.server(:ops).check_skills! }.to raise_error(RorMcp::ConfigurationError, /holds a SKILL.md itself/)
  end

  describe "rake tasks" do
    it "ror_mcp:describe lists the skills" do
      skill("order-report")
      configure
      io = StringIO.new

      RorMcp::Inspector.describe([:ops], io: io)

      expect(io.string).to match(/skill order-report — 1 files, \d+ bytes/)
    end

    it "ror_mcp:check reports a broken skill" do
      skill("order-report", frontmatter: "name: order-report")
      configure
      io = StringIO.new

      expect(RorMcp::Inspector.check([:ops], io: io)).to be(false)
      expect(io.string).to include("✗ ops: MCP server :ops skills:")
    end
  end
end
