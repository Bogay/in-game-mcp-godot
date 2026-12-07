extends "res://addons/mcp_server/core/mcp_base_transport.gd"

const ProtocolHandler = preload("res://addons/mcp_server/core/mcp_protocol_handler.gd")
const RequestContext = preload("res://addons/mcp_server/core/mcp_request_context.gd")

var tcp_server := TCPServer.new()
var pending_http_clients: Array = []
## Open SSE streams: session_id -> StreamPeerTCP (legacy and Streamable HTTP GET streams)
var sse_sessions: Dictionary = {}
## Streamable HTTP sessions issued by this server: session_id -> true
var http_sessions: Dictionary = {}
## Streamable HTTP POSTs still being answered (polled for disconnects and keep-alives).
var open_requests: Array = []
var _crypto := Crypto.new()
## Deprecation warnings are logged once per server run.
var _warned_sse_path := false
var _warned_legacy_sse := false

## Streamable HTTP endpoint. "/sse" is a deprecated alias and the only path that
## still serves the deprecated HTTP+SSE transport (GET without a session, then
## POST /message). Both deprecated routes go away in 3.0.
const MCP_PATH := "/mcp"
const DEPRECATED_SSE_PATH := "/sse"
const LEGACY_MESSAGE_PATH := "/message"

func start(port: int, bind_address: String) -> bool:
    if tcp_server.is_listening():
        return true
    var err = tcp_server.listen(port, bind_address)
    if err != OK:
        push_error("[MCP HTTP Transport] Failed to listen on %s:%d (error code %d)" % [bind_address, port, err])
        return false
    print("[MCP HTTP Transport] Listening on http://%s:%d%s" % [bind_address, port, MCP_PATH])
    return true

## The request path without its query string and trailing slash.
static func _route(path: String) -> String:
    var query_idx = path.find("?")
    if query_idx != -1:
        path = path.substr(0, query_idx)
    if path.length() > 1 and path.ends_with("/"):
        path = path.substr(0, path.length() - 1)
    return path

func _warn_sse_path() -> void:
    if not _warned_sse_path:
        _warned_sse_path = true
        push_warning("[MCP HTTP Transport] The /sse endpoint is deprecated and will be removed in 3.0. Point your client at %s." % MCP_PATH)

func _warn_legacy_sse() -> void:
    if not _warned_legacy_sse:
        _warned_legacy_sse = true
        push_warning("[MCP HTTP Transport] A client uses the HTTP+SSE transport (GET /sse, POST /message), deprecated since MCP 2025-03-26. It will be removed in 3.0; use Streamable HTTP on %s." % MCP_PATH)

func stop() -> void:
    tcp_server.stop()
    for client in pending_http_clients:
        var socket = client.socket as StreamPeerTCP
        socket.disconnect_from_host()
    pending_http_clients.clear()
    
    for sid in sse_sessions:
        var peer = sse_sessions[sid] as StreamPeerTCP
        peer.disconnect_from_host()
    sse_sessions.clear()
    for context in open_requests:
        context.abort()
    open_requests.clear()
    http_sessions.clear()
    print("[MCP HTTP Transport] Stopped.")

func poll() -> void:
    # 1. Accept new incoming HTTP connections
    if tcp_server.is_listening() and tcp_server.is_connection_available():
        var tcp_peer = tcp_server.take_connection()
        if tcp_peer:
            pending_http_clients.append({
                "socket": tcp_peer,
                "buffer": PackedByteArray(),
                "header_parsed": false,
                "content_length": 0,
                "method": "",
                "path": "",
                "session_id": "",
                "host": "",
                "origin": "",
                "protocol_version": "",
                "headers": {}
            })
            
    # 2. Poll and parse pending HTTP client request streams
    var still_pending: Array = []
    for client in pending_http_clients:
        var socket = client.socket as StreamPeerTCP
        socket.poll()
        var status = socket.get_status()
        if status != StreamPeerTCP.STATUS_CONNECTED:
            continue
            
        var avail = socket.get_available_bytes()
        if avail > 0:
            var read_res = socket.get_partial_data(avail)
            if read_res[0] == OK:
                client.buffer.append_array(read_res[1])
                
        if not client.header_parsed:
            var header_end = _find_double_newline(client.buffer)
            if header_end != -1:
                var header_bytes = client.buffer.slice(0, header_end)
                var header_str = header_bytes.get_string_from_utf8()
                client.buffer = client.buffer.slice(header_end + 4)
                client.header_parsed = true
                _parse_http_header(client, header_str)
                
        if client.header_parsed:
            if not _validate_host_and_origin(client):
                _send_simple_response(socket, client, "403 Forbidden", "Forbidden")
                continue
                
            var is_options = (client.method == "OPTIONS")
            var route = _route(client.path)
            var is_endpoint = route == MCP_PATH or route == DEPRECATED_SSE_PATH
            var is_get_sse = (client.method == "GET" and is_endpoint)
            var is_post_msg = (client.method == "POST" and (is_endpoint or route == LEGACY_MESSAGE_PATH))
            var is_delete = (client.method == "DELETE" and is_endpoint)
            
            if is_options:
                _send_http_options_response(socket, client)
                continue
            if auth_token != "" and not _is_authorized(client):
                _send_simple_response(socket, client, "401 Unauthorized", "Missing or wrong bearer token",
                    "WWW-Authenticate: Bearer realm=\"godot-mcp\"\r\n")
                continue
            elif not (is_get_sse or is_post_msg or is_delete):
                _send_simple_response(socket, client, "404 Not Found", "Not Found")
                continue
            # The HTTP+SSE transport (a GET that opens a new session) only lives on /sse.
            if is_get_sse and route == MCP_PATH and _get_session_id(client) == "":
                _send_simple_response(socket, client, "400 Bad Request", "Missing Mcp-Session-Id")
                continue
            if route == DEPRECATED_SSE_PATH:
                _warn_sse_path()
            if route == LEGACY_MESSAGE_PATH or (is_get_sse and _get_session_id(client) == ""):
                _warn_legacy_sse()

            # GET and DELETE belong to legacy sessions. POST bodies are checked once read,
            # because stateless (2026-07-28) requests have no session.
            if not is_post_msg and not _check_legacy_session(socket, client):
                continue
            
            if is_delete:
                _handle_http_delete(socket, client)
                continue
            elif is_get_sse:
                _upgrade_to_sse(client)
                continue
            elif is_post_msg:
                if client.buffer.size() >= client.content_length:
                    var body_bytes = client.buffer.slice(0, client.content_length)
                    var body_str = body_bytes.get_string_from_utf8()
                    _handle_http_post_async(client, body_str)
                    continue
                    
        still_pending.append(client)
        
    pending_http_clients = still_pending
    
    # 3. Watch open Streamable HTTP responses (client hang-ups cancel requests)
    var still_open: Array = []
    for context in open_requests:
        context.poll()
        if context.is_open():
            still_open.append(context)
    open_requests = still_open
    
    # 4. Monitor active SSE streams to drop closed ones
    var active_sse = {}
    for sid in sse_sessions:
        var peer = sse_sessions[sid] as StreamPeerTCP
        peer.poll()
        if peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
            active_sse[sid] = peer
        elif not http_sessions.has(sid):
            # A legacy SSE session lives exactly as long as its stream.
            session_closed.emit(sid)
    sse_sessions = active_sse

func _find_double_newline(buf: PackedByteArray) -> int:
    var limit = buf.size() - 3
    for i in range(0, limit):
        if buf[i] == 13 and buf[i+1] == 10 and buf[i+2] == 13 and buf[i+3] == 10:
            return i
    return -1

func _parse_http_header(client: Dictionary, header_str: String) -> void:
    var lines = header_str.split("\r\n")
    if lines.size() > 0:
        var req_line = lines[0].split(" ")
        if req_line.size() >= 2:
            client.method = req_line[0]
            client.path = req_line[1]
            
    for i in range(1, lines.size()):
        var line = lines[i]
        var colon = line.find(":")
        if colon != -1:
            var key = line.substr(0, colon).strip_edges().to_lower()
            var val = line.substr(colon + 1).strip_edges()
            client.headers[key] = val
            if key == "content-length":
                client.content_length = int(val)
            elif key == "mcp-session-id":
                client.session_id = val
            elif key == "host":
                client.host = val
            elif key == "origin":
                client.origin = val
            elif key == "mcp-protocol-version":
                client.protocol_version = val

func _send_http_options_response(socket: StreamPeerTCP, client: Dictionary) -> void:
    var origin = client.get("origin", "*") as String
    if origin == "":
        origin = "*"
    var resp = (
        "HTTP/1.1 204 No Content\r\n" +
        "Access-Control-Allow-Origin: " + origin + "\r\n" +
        "Access-Control-Allow-Methods: GET, POST, DELETE, OPTIONS\r\n" +
        "Access-Control-Allow-Headers: *\r\n" +
        "Access-Control-Expose-Headers: Mcp-Session-Id\r\n" +
        "Access-Control-Allow-Credentials: true\r\n" +
        "Content-Length: 0\r\n" +
        "Connection: close\r\n\r\n"
    )
    socket.put_data(resp.to_utf8_buffer())
    socket.disconnect_from_host()

## Legacy checks for a request: the MCP-Protocol-Version header must be a version we speak,
## and a Streamable HTTP session ID must be one we issued (404 tells the client to
## initialize again). Sends the error response and returns false when a check fails.
func _check_legacy_session(socket: StreamPeerTCP, client: Dictionary) -> bool:
    var header_version = client.protocol_version as String
    if header_version != "" and not ProtocolHandler.is_supported_version(header_version):
        _send_simple_response(socket, client, "400 Bad Request", "Unsupported MCP-Protocol-Version: " + header_version)
        return false
    var header_session = client.session_id as String
    var is_streamable = _route(client.path) != LEGACY_MESSAGE_PATH
    if is_streamable and header_session != "" and not http_sessions.has(header_session):
        _send_simple_response(socket, client, "404 Not Found", "Session not found")
        return false
    return true

func _cors_headers(client: Dictionary) -> String:
    var origin = client.get("origin", "*") as String
    if origin == "":
        origin = "*"
    return (
        "Access-Control-Allow-Origin: " + origin + "\r\n" +
        "Access-Control-Allow-Headers: *\r\n" +
        "Access-Control-Allow-Methods: *\r\n" +
        "Access-Control-Expose-Headers: Mcp-Session-Id\r\n" +
        "Access-Control-Allow-Credentials: true\r\n"
    )

## True when the request carries "Authorization: Bearer <auth_token>" (compared in constant time).
func _is_authorized(client: Dictionary) -> bool:
    var header := str(client.headers.get("authorization", ""))
    if not header.to_lower().begins_with("bearer "):
        return false
    var given := header.substr(7).strip_edges()
    return _crypto.constant_time_compare(auth_token.to_utf8_buffer(), given.to_utf8_buffer())

## Writes a small plain-text response and closes the connection.
func _send_simple_response(socket: StreamPeerTCP, client: Dictionary, status: String, body: String, extra_headers: String = "") -> void:
    var origin = client.get("origin", "*") as String
    if origin == "":
        origin = "*"
    var resp = (
        "HTTP/1.1 " + status + "\r\n" +
        "Content-Type: text/plain; charset=utf-8\r\n" +
        extra_headers +
        "Access-Control-Allow-Origin: " + origin + "\r\n" +
        "Access-Control-Allow-Headers: *\r\n" +
        "Access-Control-Allow-Methods: *\r\n" +
        "Access-Control-Expose-Headers: Mcp-Session-Id\r\n" +
        "Access-Control-Allow-Credentials: true\r\n" +
        "Content-Length: " + str(body.to_utf8_buffer().size()) + "\r\n" +
        "Connection: close\r\n\r\n" +
        body
    )
    socket.put_data(resp.to_utf8_buffer())
    socket.disconnect_from_host()

## Unguessable session ID (spec: MUST be globally unique and cryptographically secure).
func _new_session_id() -> String:
    return _crypto.generate_random_bytes(16).hex_encode()

## Streamable HTTP: the client explicitly ends its session.
func _handle_http_delete(socket: StreamPeerTCP, client: Dictionary) -> void:
    var session_id = client.session_id as String
    if session_id == "":
        _send_simple_response(socket, client, "400 Bad Request", "Missing Mcp-Session-Id header")
        return
    http_sessions.erase(session_id)
    if sse_sessions.has(session_id):
        (sse_sessions[session_id] as StreamPeerTCP).disconnect_from_host()
        sse_sessions.erase(session_id)
    session_closed.emit(session_id)
    _send_simple_response(socket, client, "200 OK", "")
    print("[MCP HTTP Transport] Session closed by client: ", session_id)

func _get_session_id(client: Dictionary) -> String:
    var session_id = ""
    if client.has("session_id") and client.session_id != "":
        session_id = client.session_id
    else:
        var path = client.get("path", "") as String
        var query_idx = path.find("?")
        if query_idx != -1:
            var query = path.substr(query_idx + 1)
            var params = query.split("&")
            for param in params:
                var pair = param.split("=")
                if pair.size() == 2 and (pair[0] == "session_id" or pair[0] == "sessionId"):
                    session_id = pair[1]
    return session_id

func _upgrade_to_sse(client: Dictionary) -> void:
    var socket = client.socket as StreamPeerTCP
    var session_id = _get_session_id(client)
    if session_id == "":
        session_id = _new_session_id()
        
    var origin = client.get("origin", "*") as String
    if origin == "":
        origin = "*"
        
    var resp = (
        "HTTP/1.1 200 OK\r\n" +
        "Content-Type: text/event-stream\r\n" +
        "Cache-Control: no-cache\r\n" +
        "Connection: keep-alive\r\n" +
        "Access-Control-Allow-Origin: " + origin + "\r\n" +
        "Access-Control-Allow-Headers: *\r\n" +
        "Access-Control-Allow-Methods: *\r\n" +
        "Access-Control-Expose-Headers: Mcp-Session-Id\r\n" +
        "Access-Control-Allow-Credentials: true\r\n\r\n"
    )
    socket.put_data(resp.to_utf8_buffer())
    
    var is_new_legacy = (_get_session_id(client) == "")
    if is_new_legacy:
        var endpoint_event = "event: endpoint\ndata: /message?sessionId=" + session_id + "\n\n"
        socket.put_data(endpoint_event.to_utf8_buffer())
        
    sse_sessions[session_id] = socket
    print("[MCP HTTP Transport] Upgraded client connection to HTTP/SSE. Session ID: ", session_id)

func _handle_http_post_async(client: Dictionary, body_str: String) -> void:
    var socket = client.socket as StreamPeerTCP
    var path = client.path as String
    var session_id = _get_session_id(client)
    var is_legacy = _route(path) == LEGACY_MESSAGE_PATH
    
    var origin = client.get("origin", "*") as String
    if origin == "":
        origin = "*"
        
    if is_legacy:
        if not _check_legacy_session(socket, client):
            return
        if session_id == "" or not sse_sessions.has(session_id):
            _send_simple_response(socket, client, "400 Bad Request", "Missing or invalid SSE session_id\n")
            return

        # Respond immediately with 202 Accepted for legacy SSE POSTs
        var resp = (
            "HTTP/1.1 202 Accepted\r\n" +
            "Access-Control-Allow-Origin: " + origin + "\r\n" +
            "Access-Control-Allow-Headers: *\r\n" +
            "Access-Control-Allow-Methods: *\r\n" +
            "Access-Control-Expose-Headers: Mcp-Session-Id\r\n" +
            "Access-Control-Allow-Credentials: true\r\n" +
            "Content-Length: 0\r\n" +
            "Connection: close\r\n\r\n"
        )
        socket.put_data(resp.to_utf8_buffer())
        socket.disconnect_from_host()
        
        message_received.emit(
            session_id,
            body_str,
            func(response_text: String):
                var json = JSON.new()
                if json.parse(response_text) == OK:
                    _send_to_sse(session_id, json.get_data())
        )
    else:
        # Streamable HTTP (POST to /mcp, or the deprecated /sse alias)
        var context = RequestContext.new(socket, client.headers, _cors_headers(client))
        var json := JSON.new()
        var body = json.get_data() if json.parse(body_str) == OK else null
        if ProtocolHandler.is_modern_message(body, client.protocol_version):
            # 2026-07-28: stateless, no session ID.
            session_id = ""
        else:
            if not _check_legacy_session(socket, client):
                return
            if session_id == "":
                session_id = _new_session_id()
                http_sessions[session_id] = true
            context.session_id = session_id
        open_requests.append(context)
        request_received.emit(session_id, body_str, context)

func _send_to_sse(session_id: String, payload: Variant) -> void:
    var msg = "event: message\ndata: " + JSON.stringify(payload) + "\n\n"
    var raw_data = msg.to_utf8_buffer()
    
    if session_id == "":
        for sid in sse_sessions:
            var peer = sse_sessions[sid] as StreamPeerTCP
            if peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
                peer.put_data(raw_data)
        return
        
    var peer = sse_sessions.get(session_id) as StreamPeerTCP
    if peer and peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
        peer.put_data(raw_data)
    else:
        if session_id in sse_sessions:
            sse_sessions.erase(session_id)

func broadcast(message: Dictionary) -> void:
    _send_to_sse("", message)

func send_to_client(session_id: String, message: Dictionary) -> void:
    _send_to_sse(session_id, message)

func _validate_host_and_origin(client: Dictionary) -> bool:
    var host_val = client.get("host", "") as String
    var origin_val = client.get("origin", "") as String
    
    if host_val != "" and not _is_allowed_host(host_val):
        return false
    if origin_val != "" and not _is_allowed_host(origin_val):
        return false
        
    return true

func _is_allowed_host(val: String) -> bool:
    var clean = val.strip_edges().to_lower()
    if clean == "":
        return true
        
    # Strip scheme if present
    if clean.begins_with("http://"):
        clean = clean.substr(7)
    elif clean.begins_with("https://"):
        clean = clean.substr(8)
        
    # Extract host part (remove port)
    var host_part = clean
    if clean.begins_with("["):
        var close_bracket = clean.find("]")
        if close_bracket != -1:
            host_part = clean.substr(0, close_bracket + 1)
        else:
            host_part = clean
    else:
        var colon = clean.find(":")
        if colon != -1:
            host_part = clean.substr(0, colon)
            
    # Remove brackets for comparison
    var host_unbracketed = host_part
    if host_part.begins_with("[") and host_part.ends_with("]"):
        host_unbracketed = host_part.substr(1, host_part.length() - 2)
        
    for allowed in MCPServer.allowed_hosts:
        var allowed_clean = allowed.strip_edges().to_lower()
        if allowed_clean == "*" or host_part == allowed_clean or host_unbracketed == allowed_clean:
            return true
            
    return false
