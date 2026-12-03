extends RefCounted

# Emitted when a client message is received.
# The responder callable should be called with the response string (if any).
signal message_received(session_id: String, text: String, responder: Callable)

# Emitted for a Streamable HTTP POST. context (mcp_request_context.gd) gives the
# headers, the response stream and the HTTP status; answer with context.respond(text).
# session_id is "" for stateless (2026-07-28) requests.
signal request_received(session_id: String, text: String, context: RefCounted)

# Emitted when a session ends (client disconnect or HTTP DELETE),
# so the protocol layer can drop its per-session state.
signal session_closed(session_id: String)

## When not empty, HTTP requests must send "Authorization: Bearer <auth_token>".
var auth_token: String = ""

func start(_port: int, _bind_address: String) -> bool:
    return false

func stop() -> void:
    pass

func poll() -> void:
    pass

func send_to_client(_session_id: String, _message: Dictionary) -> void:
    pass
