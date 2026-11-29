# frozen_string_literal: true

require "rack/test"

# `confirm:` tools (ADR 0016): the user is asked through an SEP-2322
# `input_required` result on the 2026-07-28 wire, and the tool runs only after
# a retry that carries our sealed state and an accept.
RSpec.describe "confirm: tools" do
  include Rack::Test::Methods

  let(:app) do
    Rack::Builder.new do
      map("/mcp/ops") { run RorMcp.endpoint(:ops) }
      map("/mcp/other") { run RorMcp.endpoint(:other) }
    end
  end
  let(:runs) { [] }
  let(:modern_caps) { { elicitation: { form: {} } } }

  before do
    RorMcp.reset!
    RorMcp.registry.clear
    RorMcp.configure do |c|
      c.server :ops, stateless: true
      c.server :other, stateless: true
      c.server :stateful
      c.request_state_key = "k" * 32
    end
    define_tools(:ops)
    define_tools(:other)
  end

  after do
    RorMcp.registry.clear
    RorMcp.reset!
  end

  def define_tools(server, const = "#{server.to_s.capitalize}ConfirmTools")
    calls = runs
    klass = Class.new(RorMcp::Toolset)
    stub_const(const, klass)
    klass.server(server)
    klass.tool(:refund, description: "Refund an order.", writes: true, confirm: true) do
      param :order_id, :integer, required: true
      param :note, :string
    end
    klass.define_method(:refund) { |order_id:, note: nil| (calls << [server, order_id, note]) && "refunded #{order_id}" }
    klass.tool(:maybe_refund, description: "Asks above 100.", writes: true,
                              confirm: ->(args) { args[:amount] > 100 }) do
      param :amount, :integer, required: true
    end
    klass.define_method(:maybe_refund) { |amount:| (calls << [server, :maybe, amount]) && "refunded #{amount}" }
    klass.tool(:broken_rule, description: "Callable raises.", writes: true, confirm: ->(_) { raise "rule failed" })
    klass.define_method(:broken_rule) { (calls << [server, :broken]) && "ran" }
    klass
  end

  def meta(version: "2026-07-28", caps: modern_caps)
    { "io.modelcontextprotocol/protocolVersion" => version,
      "io.modelcontextprotocol/clientCapabilities" => caps,
      "io.modelcontextprotocol/clientInfo" => { name: "spec", version: "0" } }
  end

  # A tools/call on the 2026-07-28 wire. Returns the parsed JSON-RPC message.
  def call_tool(name, arguments, path: "/mcp/ops", caps: modern_caps, state: nil, responses: nil)
    params = { name: name, arguments: arguments, _meta: meta(caps: caps) }
    params[:requestState] = state if state
    params[:inputResponses] = responses if responses
    env = { "CONTENT_TYPE" => "application/json", "HTTP_ACCEPT" => "application/json, text/event-stream",
            "HTTP_MCP_PROTOCOL_VERSION" => "2026-07-28", "HTTP_MCP_METHOD" => "tools/call", "HTTP_MCP_NAME" => name }
    post path, JSON.generate(jsonrpc: "2.0", id: 1, method: "tools/call", params: params), env
    JSON.parse(last_response.body)
  end

  def ask(name = "refund", arguments = { order_id: 7 }, **options)
    result = call_tool(name, arguments, **options).fetch("result")
    expect(result["resultType"]).to eq("input_required")
    result
  end

  def text(message) = message.dig("result", "content", 0, "text")

  it "asks first, with a field-less form showing the arguments, and does not run the tool" do
    result = ask("refund", { order_id: 7, note: "damaged" })

    request = result.dig("inputRequests", "confirm")
    expect(request["method"]).to eq("elicitation/create")
    expect(request.dig("params", "mode")).to eq("form")
    expect(request.dig("params", "requestedSchema")).to eq("type" => "object", "properties" => {})
    expect(request.dig("params", "message")).to include("refund", '"order_id": 7', '"note": "damaged"')
    expect(result["requestState"]).to start_with("v1.") # sealed by the SDK, not our plain state
    expect(runs).to be_empty
  end

  it "runs the tool once on a retry with the state and accept" do
    state = ask["requestState"]

    message = call_tool("refund", { order_id: 7 }, state: state, responses: { confirm: { action: "accept", content: {} } })

    expect(text(message)).to eq("refunded 7")
    expect(runs).to eq([[:ops, 7, nil]])
  end

  %w[decline cancel].each do |action|
    it "answers #{action} with a normal result and does not run the tool" do
      state = ask["requestState"]

      message = call_tool("refund", { order_id: 7 }, state: state, responses: { confirm: { action: action } })

      expect(text(message)).to eq("The user declined refund.")
      expect(message.dig("result", "isError")).to be(false)
      expect(runs).to be_empty
    end
  end

  it "asks again when an accept arrives without our state" do
    result = ask("refund", { order_id: 7 }, responses: { confirm: { action: "accept", content: {} } })

    expect(result["resultType"]).to eq("input_required")
    expect(runs).to be_empty
  end

  # The SDK keeps nothing between rounds, so an accepted state is not single-use: a client that
  # resends the accepted retry (e.g. after a timeout) runs the tool again. confirm: tools must be
  # safe to repeat. This pins that behaviour so a change to it is noticed.
  it "runs again when the accepted retry is resent: confirmation is not idempotence" do
    state = ask["requestState"]
    accept = { confirm: { action: "accept", content: {} } }

    2.times { call_tool("refund", { order_id: 7 }, state: state, responses: accept) }

    expect(runs).to eq([[:ops, 7, nil], [:ops, 7, nil]])
  end

  it "refuses a state issued for other arguments" do
    state = ask["requestState"]

    message = call_tool("refund", { order_id: 8 }, state: state, responses: { confirm: { action: "accept" } })

    expect(message["error"]).to be_a(Hash)
    expect(runs).to be_empty
  end

  it "refuses a state issued by another server" do
    state = ask["requestState"]

    message = call_tool("refund", { order_id: 7 }, path: "/mcp/other", state: state,
                                                   responses: { confirm: { action: "accept" } })

    expect(message["error"]).to be_a(Hash)
    expect(runs).to be_empty
  end

  it "refuses a forged state" do
    message = call_tool("refund", { order_id: 7 }, state: "ror_mcp.confirm:refund",
                                                   responses: { confirm: { action: "accept" } })

    expect(message["error"]).to be_a(Hash)
    expect(runs).to be_empty
  end

  it "refuses an expired state" do
    state = ask["requestState"]
    later = Time.now + RorMcp::Server::CONFIRM_TTL + 1
    allow(Time).to receive(:now).and_return(later)

    message = call_tool("refund", { order_id: 7 }, state: state, responses: { confirm: { action: "accept" } })

    expect(message["error"]).to be_a(Hash)
    expect(runs).to be_empty
  end

  it "refuses a client that does not declare form elicitation" do
    message = call_tool("refund", { order_id: 7 }, caps: {})

    expect(message.dig("result", "isError")).to be(true)
    expect(text(message)).to include("needs a client that supports elicitation")
    expect(runs).to be_empty
  end

  it "refuses a request on the 2025 wire" do
    tool = OpsConfirmTools.tools.fetch("refund")
    legacy = Struct.new(:auth_info).new(nil)

    response = OpsConfirmTools.call(tool, { "order_id" => 7 }, legacy)

    expect(response.error?).to be(true)
    expect(response.content.first[:text]).to include("needs a client that supports elicitation")
    expect(runs).to be_empty
  end

  it "refuses arguments too long to show instead of cutting them" do
    message = call_tool("refund", { order_id: 7, note: "x" * 3000 })

    expect(message.dig("result", "isError")).to be(true)
    expect(text(message)).to include("too long")
    expect(runs).to be_empty
  end

  it "runs without asking when the callable says no" do
    message = call_tool("maybe_refund", { amount: 50 })

    expect(text(message)).to eq("refunded 50")
  end

  it "asks when the callable says yes, and keeps the user's answer on the retry" do
    state = ask("maybe_refund", { amount: 500 })["requestState"]

    message = call_tool("maybe_refund", { amount: 500 }, state: state, responses: { confirm: { action: "accept" } })

    expect(text(message)).to eq("refunded 500")
    expect(runs).to eq([[:ops, :maybe, 500]])
  end

  it "does not run the tool when the callable raises" do
    message = call_tool("broken_rule", {})

    expect(message.dig("result", "isError")).to be(true)
    expect(runs).to be_empty
  end

  it "reports each outcome to on_tool subscribers" do
    events = []
    RorMcp.configuration.on_tool { |event| events << event.confirmation }

    state = ask["requestState"]
    call_tool("refund", { order_id: 7 }, state: state, responses: { confirm: { action: "accept" } })
    state = ask["requestState"]
    call_tool("refund", { order_id: 7 }, state: state, responses: { confirm: { action: "decline" } })
    call_tool("refund", { order_id: 7 }, caps: {})
    call_tool("refund", { order_id: 7, note: "x" * 3000 })
    call_tool("broken_rule", {})

    expect(events).to eq(%i[asked accepted asked declined refused_client refused_too_long proc_error])
  end

  describe "validation" do
    def toolset(server: :ops, writes: true, confirm: true)
      klass = Class.new(RorMcp::Toolset)
      stub_const("BadConfirmTools", klass)
      klass.server(server)
      klass.tool(:act, description: "Acts.", writes: writes, confirm: confirm)
      klass.define_method(:act) { "ok" }
      klass
    end

    it "needs writes: true" do
      expect { toolset(writes: false).validate! }.to raise_error(RorMcp::ConfigurationError, /needs writes: true/)
    end

    it "needs a stateless server" do
      expect { toolset(server: :stateful).validate! }.to raise_error(RorMcp::ConfigurationError, /stateless: true/)
    end

    it "takes true or a callable" do
      expect { toolset(confirm: "yes").validate! }.to raise_error(RorMcp::ConfigurationError, /true or a callable/)
    end
  end
end
