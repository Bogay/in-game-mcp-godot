extends RefCounted

# Emitted when a client message is received.
# The responder callable should be called with the response string (if any).
signal message_received(session_id: String, text: String, responder: Callable)

# Emitted when a session ends (client disconnect or HTTP DELETE),
# so the protocol layer can drop its per-session state.
signal session_closed(session_id: String)

func start(_port: int, _bind_address: String) -> bool:
    return false

func stop() -> void:
    pass

func poll() -> void:
    pass

func send_to_client(_session_id: String, _message: Dictionary) -> void:
    pass
