# frozen_string_literal: true

require "json"

module RorMcp
  class Toolset
    # Asks the user before a `confirm:` tool runs (ADR 0016), through an SEP-2322
    # `input_required` result. The SDK keeps nothing between the two rounds: the
    # client calls the tool again with our request state (sealed by the SDK and
    # bound to this tool and these arguments) and the user's answer.
    #
    # The tool runs only on a retry that carries our state and an `accept`.
    # An answer without our state is ignored and the user is asked again, so a
    # client can't skip the question. This guards against model mistakes; it is
    # not authorization: a client can always answer "accept" itself.
    class Confirmation
      STATE_PREFIX = "ror_mcp.confirm:"
      # The user must see every argument that will run; longer ones are refused, not cut.
      MAX_ARGUMENTS_BYTES = 2048
      # No fields: accept / decline is the answer. Claude Code could not submit a form with a required field.
      SCHEMA = { type: "object", properties: {} }.freeze

      def initialize(tool, arguments, server_context)
        @tool = tool
        @arguments = arguments
        @server_context = server_context
      end

      # nil when the tool may run; otherwise the result to return instead.
      def check(payload)
        return answered(payload) if retry?
        return nil unless needed?(payload)

        request = ask
        missing = request.missing_client_capabilities(client_capabilities) if modern?
        if !modern? || missing.any?
          return refuse(payload, :refused_client, "needs a client that supports elicitation (MCP 2026-07-28)")
        end
        if too_long?
          return refuse(payload, :refused_too_long, "has arguments too long to show for confirmation " \
                                                    "(over #{MAX_ARGUMENTS_BYTES} bytes)")
        end

        payload[:confirmation] = :asked
        request
      end

      private

      def state
        "#{STATE_PREFIX}#{@tool.name}"
      end

      def retry?
        @server_context.respond_to?(:request_state) && @server_context.request_state == state
      end

      def modern?
        @server_context.respond_to?(:modern?) && @server_context.modern?
      end

      def client_capabilities
        @server_context.client_capabilities || {}
      end

      # Only the first round asks the callable; a retry keeps the user's answer.
      def needed?(payload)
        return true if @tool.confirm == true

        @tool.confirm.call(@arguments.transform_keys(&:to_sym)) ? true : false
      rescue StandardError
        payload[:confirmation] = :proc_error
        raise
      end

      def too_long?
        JSON.generate(@arguments).bytesize > MAX_ARGUMENTS_BYTES
      end

      def ask
        MCP::Server::InputRequiredResult.new(
          input_requests: {
            "confirm" => {
              method: MCP::Methods::ELICITATION_CREATE,
              params: { mode: "form", message: message, requestedSchema: SCHEMA },
            },
          },
          request_state: state,
        )
      end

      def message
        "Run #{@tool.name} with these arguments?\n```json\n#{JSON.pretty_generate(@arguments)}\n```"
      end

      def answered(payload)
        answer = @server_context.input_response("confirm")
        action = answer.is_a?(Hash) ? (answer[:action] || answer["action"]) : nil
        if action == "accept"
          payload[:confirmation] = :accepted
          return nil
        end

        payload[:confirmation] = :declined
        # A normal result, not an error: a model retries a tool that failed.
        MCP::Tool::Response.new([{ type: "text", text: "The user declined #{@tool.name}." }])
      end

      def refuse(payload, outcome, reason)
        payload[:confirmation] = outcome
        MCP::Tool::Response.new([{ type: "text", text: "#{@tool.name} #{reason}." }], error: true)
      end
    end
  end
end
