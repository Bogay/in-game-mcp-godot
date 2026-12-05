extends RefCounted

## JSON-RPC protocol layer. Speaks two protocol eras on the same endpoint:
## - legacy (2024-11-05 ... 2025-11-25): initialize handshake, sessions, server->client requests.
## - modern (2026-07-28): stateless. Every request carries its protocol version and client
##   capabilities in params._meta; the client opens subscriptions/listen streams for
##   notifications; servers ask for input with InputRequiredResult (MRTR) instead of requests.
## A request with modern _meta (or a modern MCP-Protocol-Version header) is served statelessly;
## everything else follows the legacy rules of its session.

signal tool_called(tool_name: String, arguments: Dictionary, response: Dictionary)
signal tool_call_finished(entry: Dictionary)
signal request_sent(session_id: String, payload: Dictionary)

## Legacy protocol revisions (initialize handshake), newest first.
const SUPPORTED_PROTOCOL_VERSIONS: PackedStringArray = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
const LATEST_PROTOCOL_VERSION := "2025-11-25"
## Stateless protocol revisions (per-request _meta), newest first.
const MODERN_PROTOCOL_VERSIONS: PackedStringArray = ["2026-07-28"]
## First revision that removed JSON-RPC batching.
const NO_BATCHING_SINCE := "2025-06-18"
## First revision with tasks (experimental).
const TASKS_SINCE := "2025-11-25"
## _meta key that links a message to its task.
const RELATED_TASK_META_KEY := "io.modelcontextprotocol/related-task"

# Per-request _meta keys (2026-07-28).
const META_PROTOCOL_VERSION := "io.modelcontextprotocol/protocolVersion"
const META_CLIENT_CAPABILITIES := "io.modelcontextprotocol/clientCapabilities"
const META_CLIENT_INFO := "io.modelcontextprotocol/clientInfo"
const META_LOG_LEVEL := "io.modelcontextprotocol/logLevel"
const META_SERVER_INFO := "io.modelcontextprotocol/serverInfo"
const META_SUBSCRIPTION_ID := "io.modelcontextprotocol/subscriptionId"

## Tasks extension identifier (2026-07-28).
const TASKS_EXTENSION := "io.modelcontextprotocol/tasks"

## Keep the version in step with plugin.cfg (tests/spec_features_test.mjs checks it).
const SERVER_INFO := { "name": "godot-in-game-mcp-server", "version": "2.0.0" }

## Caching hints (ttlMs) for modern results. Tools and resources change with the
## game scene, so lists are cached briefly and reads not at all.
const CACHE_TTL_DISCOVER_MS := 60000
const CACHE_TTL_LIST_MS := 5000
const CACHE_TTL_READ_MS := 0

## Marker key in a tool result built by MCPServer.protocol_error().
const PROTOCOL_ERROR_KEY := "__mcp_protocol_error"
## Marker key holding the plain state of MCPServer.input_required().
const STATE_KEY := "__mcp_request_state"
## Most input rounds one call may go through (legacy bridge and tasks).
const MAX_INPUT_ROUNDS := 10
## How long a signed requestState stays valid.
const REQUEST_STATE_TTL_SEC := 600

## Client capability each input request method needs.
const INPUT_CAPABILITIES := {
    "elicitation/create": "elicitation",
    "sampling/createMessage": "sampling",
    "roots/list": "roots",
}

const MCPTaskStore = preload("res://addons/mcp_server/core/mcp_task_store.gd")
const MCPEventHub = preload("res://addons/mcp_server/core/mcp_event_hub.gd")
const MCPSkillRegistry = preload("res://addons/mcp_server/core/mcp_skill_registry.gd")
const MCPCallContextClass = preload("res://addons/mcp_server/core/mcp_call_context.gd")
const ErrorCode = preload("res://addons/mcp_server/core/mcp_error_codes.gd")

# Handshake states: 0 = Uninitialized, 1 = Initializing, 2 = Initialized
var handshake_states: Dictionary = {}

## Negotiated protocol version per session: session_id -> String
var session_versions: Dictionary = {}

## Client capabilities sent in initialize: session_id -> Dictionary
var session_client_capabilities: Dictionary = {}

var tool_registry: RefCounted
var resource_registry: RefCounted
var server: Node = null
var conformance_mode: bool = false

## Default per-call timeout in seconds for non-task tool calls (0 = off).
var default_tool_timeout_sec: float = 0.0
## Maximum entries kept in the call history ring buffer (0 = off).
var call_history_size: int = 50
var _call_history: Array[Dictionary] = []
var _middlewares: Array[Callable] = []

## Optional text sent in initialize/server/discover to tell the model how to use this server.
var instructions: String = ""

## RFC 5424 levels, lowest first (logging/setLevel and _meta logLevel).
const LOG_LEVELS: PackedStringArray = ["debug", "info", "notice", "warning", "error", "critical", "alert", "emergency"]
## Minimum log level per session: session_id -> String. Absent means everything is sent.
var session_log_levels: Dictionary = {}

## Resource subscriptions: session_id -> { uri: true }
var subscriptions: Dictionary = {}

# Client-bound request tracking: request id -> { "promise": Promise, "session_id": String }
var pending_requests: Dictionary = {}
var _next_request_id := 1
## Default time to wait for a client to answer a server->client request.
const DEFAULT_REQUEST_TIMEOUT_SEC := 60.0

## Tasks created by tools/call (legacy task-augmented calls and the modern extension).
var task_store = MCPTaskStore.new()

## Game events (io.modelcontextprotocol/events extension, 2026-07-28 requests).
var event_hub = MCPEventHub.new()

## Agent Skills (io.modelcontextprotocol/skills). Their files are resources in both eras;
## skills/list, skills/get and resources/directory/read are 2026-07-28 methods.
var skill_registry = MCPSkillRegistry.new()

## A client request that is being handled. Tools find it through args._meta.request_key.
class RequestEntry extends RefCounted:
    var context: RefCounted          # mcp_request_context.gd, or null (WebMCP, deprecated WebSocket)
    var modern: bool
    var session_id: String
    var progress_token: Variant
    var log_level: String = ""
    var timed_out: bool = false

var _requests: Dictionary = {}       # int -> RequestEntry
var _next_request_key := 1

## An open subscriptions/listen stream.
class Listener extends RefCounted:
    signal ended()
    var context: RefCounted
    var subscription_id: Variant
    var filter: Dictionary

var listeners: Dictionary = {}       # int -> Listener
var _next_listener_key := 1

## One run of a tool. done turns true when the tool returned.
class ToolRun extends RefCounted:
    signal finished()
    var done := false
    var result: Variant

## Races a coroutine runner against a SceneTreeTimer.
class TimeoutRace extends RefCounted:
    signal settled()
    var done := false
    var timed_out := false
    var result: Dictionary = {}

    func finish(res: Dictionary) -> void:
        if done:
            return
        done = true
        result = res
        settled.emit()

    func on_timeout() -> void:
        if done:
            return
        done = true
        timed_out = true
        settled.emit()

# Simple Promise helper class for coroutine awaiting
class Promise extends RefCounted:
    signal completed(result: Dictionary)
    func resolve(result: Dictionary) -> void:
        completed.emit(result)

var _crypto := Crypto.new()
var _state_key: PackedByteArray
var _base64_regex := RegEx.create_from_string("^[A-Za-z0-9+/]*={0,2}$")

func _init(p_tool_registry: RefCounted, p_resource_registry: RefCounted) -> void:
    tool_registry = p_tool_registry
    resource_registry = p_resource_registry
    task_store.status_changed.connect(_on_task_status_changed)
    _state_key = _crypto.generate_random_bytes(32)

## Legacy tasks: notifications/tasks/status to the owning session (optional in the spec;
## we send it so clients need not poll). Modern tasks: notifications/tasks to listen
## streams that asked for this task ID.
func _on_task_status_changed(record) -> void:
    if record.era == MCPTaskStore.ERA_MODERN:
        notify_listeners("task", "notifications/tasks", task_store.to_detailed_dict(record), record.task_id)
        return
    request_sent.emit(record.session_id, {
        "jsonrpc": "2.0",
        "method": "notifications/tasks/status",
        "params": task_store.to_dict(record)
    })

func session_supports_tasks(session_id: String) -> bool:
    return get_session_version(session_id) >= TASKS_SINCE

## True for any version this server speaks (legacy or modern).
static func is_supported_version(version: String) -> bool:
    return SUPPORTED_PROTOCOL_VERSIONS.has(version) or MODERN_PROTOCOL_VERSIONS.has(version)

## Returns the requested version if it is a legacy version we support, otherwise the
## latest legacy one. The client decides whether it can continue with our answer.
static func negotiate_version(requested: Variant) -> String:
    if requested is String and SUPPORTED_PROTOCOL_VERSIONS.has(requested):
        return requested
    return LATEST_PROTOCOL_VERSION

## Whether a message must be served statelessly (2026-07-28 rules): it carries the
## per-request protocol version in _meta, or the HTTP header names a non-legacy version.
static func is_modern_message(message: Variant, header_version: String) -> bool:
    if header_version != "" and not SUPPORTED_PROTOCOL_VERSIONS.has(header_version):
        return true
    if message is Dictionary:
        var params = message.get("params")
        if params is Dictionary:
            var meta = params.get("_meta")
            if meta is Dictionary and meta.has(META_PROTOCOL_VERSION):
                return true
    return false

## Negotiated version of a session, or "" before initialize.
func get_session_version(session_id: String) -> String:
    return session_versions.get(session_id, "")

## Forgets all per-session state (handshake, version).
func close_session(session_id: String) -> void:
    task_store.drop_session(session_id)
    handshake_states.erase(session_id)
    session_versions.erase(session_id)
    session_client_capabilities.erase(session_id)
    session_log_levels.erase(session_id)
    subscriptions.erase(session_id)
    for req_id in pending_requests.keys():
        if pending_requests[req_id]["session_id"] == session_id:
            _fail_request(req_id, ErrorCode.CONNECTION_CLOSED, "Session closed")

## Server stops: ends listen streams (they get a graceful final response),
## fails pending requests and drops every task and session.
func reset_sessions() -> void:
    for key in listeners.keys():
        var listener = listeners.get(key)
        if listener:
            listener.ended.emit()
    listeners.clear()
    event_hub.close_all()
    task_store.clear()
    handshake_states.clear()
    session_versions.clear()
    session_client_capabilities.clear()
    session_log_levels.clear()
    subscriptions.clear()
    for req_id in pending_requests.keys():
        _fail_request(req_id, ErrorCode.CONNECTION_CLOSED, "Server stopped")

## Sessions that finished the initialize handshake.
func initialized_sessions() -> Array:
    var out: Array = []
    for session_id in handshake_states:
        if handshake_states[session_id] == 2:
            out.append(session_id)
    return out

## Whether a log message of `level` should go to this session (logging/setLevel).
func should_log(session_id: String, level: String) -> bool:
    var minimum = session_log_levels.get(session_id, "")
    if minimum == "":
        return true
    return LOG_LEVELS.find(level) >= LOG_LEVELS.find(minimum)

## Sessions subscribed to a resource URI.
func subscribers(uri: String) -> Array:
    var out: Array = []
    for session_id in subscriptions:
        if subscriptions[session_id].has(uri):
            out.append(session_id)
    return out

# --- Requests in flight (progress, logs, cancellation) ---

func _begin_request(context: RefCounted, modern: bool, session_id: String, meta: Dictionary) -> int:
    var entry := RequestEntry.new()
    entry.context = context
    entry.modern = modern
    entry.session_id = session_id
    entry.progress_token = meta.get("progressToken")
    if modern:
        var level = meta.get(META_LOG_LEVEL)
        if level is String and LOG_LEVELS.has(level):
            entry.log_level = level
    var key := _next_request_key
    _next_request_key += 1
    _requests[key] = entry
    return key

func _end_request(key: int) -> void:
    _requests.erase(key)

## False once a modern request's client hung up (closing the response stream cancels
## the request in 2026-07-28) or the request finished. Legacy requests stay active
## until they finish.
func is_request_active(meta: Dictionary) -> bool:
    if meta.get("_timed_out", false):
        return false
    var entry: RequestEntry = _requests.get(meta.get("request_key", 0))
    if entry == null:
        return false
    if entry.timed_out:
        return false
    if entry.modern and entry.context != null:
        return entry.context.is_open()
    return true

## Sends notifications/progress on the response stream of the modern request that
## carries this progress token. Returns false when no such request is open.
func send_progress_to_request(progress_token: Variant, message: Dictionary) -> bool:
    for entry in _requests.values():
        if entry.modern and entry.context != null and entry.progress_token != null \
                and typeof(entry.progress_token) == typeof(progress_token) and entry.progress_token == progress_token:
            entry.context.send(message)
            return true
    return false

## Sends a log message that belongs to one tool call: legacy calls go to their session
## (if its logging/setLevel allows it), modern calls go on their response stream only if
## the request asked for logs with _meta logLevel.
func send_scoped_log(meta: Dictionary, level: String, message: Dictionary) -> void:
    var session_id := str(meta.get("session_id", ""))
    if session_id != "":
        if handshake_states.get(session_id, 0) == 2 and should_log(session_id, level):
            request_sent.emit(session_id, message)
        return
    var entry: RequestEntry = _requests.get(meta.get("request_key", 0))
    if entry == null or entry.context == null or entry.log_level == "":
        return
    if LOG_LEVELS.find(level) >= LOG_LEVELS.find(entry.log_level):
        entry.context.send(message)

# --- subscriptions/listen streams ---

## Sends a notification to every listen stream whose filter wants it.
## kind: "toolsListChanged", "promptsListChanged", "resourcesListChanged",
## "resource" (key = URI) or "task" (key = task ID).
func notify_listeners(kind: String, method: String, params: Dictionary = {}, key: String = "") -> void:
    for listener_key in listener_keys_for(kind, key):
        send_to_listener(listener_key, method, params)

func listener_keys_for(kind: String, key: String = "") -> Array:
    var out: Array = []
    for listener_key in listeners:
        var filter: Dictionary = listeners[listener_key].filter
        var wanted := false
        match kind:
            "resource":
                wanted = filter.get("resourceSubscriptions", []).has(key)
            "task":
                wanted = filter.get("taskIds", []).has(key)
            _:
                wanted = filter.get(kind, false) == true
        if wanted:
            out.append(listener_key)
    return out

func send_to_listener(listener_key: int, method: String, params: Dictionary = {}) -> void:
    var listener: Listener = listeners.get(listener_key)
    if listener == null:
        return
    var payload := params.duplicate()
    var meta = payload.get("_meta", {})
    meta = meta.duplicate() if meta is Dictionary else {}
    meta[META_SUBSCRIPTION_ID] = listener.subscription_id
    payload["_meta"] = meta
    listener.context.send({ "jsonrpc": "2.0", "method": method, "params": payload })

# --- Server -> client requests (legacy sessions only) ---

## Sends a request from server to a specific client session and awaits the response.
## Returns the client's JSON-RPC response, or one with an "error" when it times out
## (then the client gets notifications/cancelled) or the session ends.
## Modern (2026-07-28) requests have no session: tools return MCPServer.input_required() instead.
func send_request(session_id: String, method: String, params: Dictionary, timeout_sec: float = DEFAULT_REQUEST_TIMEOUT_SEC) -> Dictionary:
    if session_id == "" or not handshake_states.has(session_id):
        return { "jsonrpc": "2.0", "id": null, "error": {
            "code": ErrorCode.INVALID_REQUEST,
            "message": "No client session to send '%s' to. Requests on protocol 2026-07-28 cannot receive server requests; return MCPServer.input_required(...) instead." % method
        } }
    var req_id = "srv-%d" % _next_request_id
    _next_request_id += 1
    var promise = Promise.new()
    pending_requests[req_id] = { "promise": promise, "session_id": session_id }
    
    var req_payload = {
        "jsonrpc": "2.0",
        "id": req_id,
        "method": method,
        "params": params
    }
    request_sent.emit(session_id, req_payload)
    
    var tree = Engine.get_main_loop() as SceneTree
    if tree and timeout_sec > 0.0:
        tree.create_timer(timeout_sec, true, false, true).timeout.connect(
            func():
                if pending_requests.has(req_id):
                    request_sent.emit(session_id, {
                        "jsonrpc": "2.0",
                        "method": "notifications/cancelled",
                        "params": { "requestId": req_id, "reason": "Timed out after %.0f s" % timeout_sec }
                    })
                    _fail_request(req_id, ErrorCode.REQUEST_TIMEOUT, "Request timed out")
        )
    
    var resp = await promise.completed
    return resp

func _fail_request(req_id: String, code: int, message: String) -> void:
    var pending = pending_requests.get(req_id)
    if pending == null:
        return
    pending_requests.erase(req_id)
    pending["promise"].resolve({ "jsonrpc": "2.0", "id": req_id, "error": { "code": code, "message": message } })

# --- Message entry point ---

## Handles one JSON-RPC message (or legacy batch) and returns the response text ("" for none).
## context: mcp_request_context.gd for Streamable HTTP POSTs (headers, response stream,
## HTTP status), or null for other transports.
func process_message(session_id: String, text: String, context: RefCounted = null) -> String:
    var json = JSON.new()
    var err = json.parse(text)
    if err != OK:
        var err_dict = _make_error_dict(null, ErrorCode.PARSE_ERROR, "Parse error: " + json.get_error_message())
        if context:
            context.http_status = 400
        return JSON.stringify(err_dict)
        
    var data = json.get_data()
    if data is Array:
        # Batching was removed in 2025-06-18; older sessions may still use it.
        var version = get_session_version(session_id)
        if is_modern_message(null, _header_version(context)):
            version = MODERN_PROTOCOL_VERSIONS[0]
            if context:
                context.http_status = 400
        if version != "" and version >= NO_BATCHING_SINCE:
            return JSON.stringify(_make_error_dict(null, ErrorCode.INVALID_REQUEST, "Invalid Request: JSON-RPC batching is not supported in protocol version %s" % version))
        # Batch Request processing
        var responses: Array = []
        for item in data:
            if item is Dictionary:
                var resp = await _process_single_message(session_id, item, null)
                if resp != null:
                    responses.append(resp)
        if not responses.is_empty():
            return JSON.stringify(responses)
    elif data is Dictionary:
        # Single Request/Notification/Response processing
        var resp = await _process_single_message(session_id, data, context)
        if resp != null:
            return JSON.stringify(resp)
            
    return ""

static func _header_version(context: RefCounted) -> String:
    return context.header("mcp-protocol-version") if context != null else ""

func _process_single_message(session_id: String, message: Dictionary, context: RefCounted = null) -> Variant:
    if message.get("jsonrpc", "") != "2.0":
        return _make_error_dict(message.get("id"), ErrorCode.INVALID_REQUEST, "Invalid Request: Missing or invalid jsonrpc version")
        
    var has_id = message.has("id")
    var id = message.get("id")
    var method = message.get("method", "")
    if not (method is String):
        method = ""
    
    # Check if this is a response to a request we sent
    if method == "":
        # Only the session we asked may answer.
        if has_id and id is String and pending_requests.has(id) and pending_requests[id]["session_id"] == session_id:
            var promise = pending_requests[id]["promise"]
            pending_requests.erase(id)
            promise.resolve(message)
        return null
    
    if is_modern_message(message, _header_version(context)):
        return await _process_modern(message, context)
        
    # Determine current handshake state
    var current_state = handshake_states.get(session_id, 0)
        
    # Enforce initialization handshake
    if method != "initialize" and method != "notifications/initialized":
        if current_state != 2:
            if has_id:
                return _make_error_dict(id, ErrorCode.SERVER_NOT_INITIALIZED, "Server is not initialized. Complete initialization handshake first.")
            else:
                return null
    
    var params = message.get("params")
    if not (params is Dictionary):
        params = {}
    
    match method:
        "initialize":
            if not has_id:
                return null
            
            handshake_states[session_id] = 1
            var protocol_version = negotiate_version(params.get("protocolVersion"))
            session_versions[session_id] = protocol_version
            var client_caps = params.get("capabilities")
            session_client_capabilities[session_id] = client_caps if client_caps is Dictionary else {}
                
            var init_result = {
                "protocolVersion": protocol_version,
                "capabilities": _capabilities(false, protocol_version),
                "serverInfo": SERVER_INFO.duplicate()
            }
            if instructions != "":
                init_result["instructions"] = instructions
            return { "jsonrpc": "2.0", "id": id, "result": init_result }
        "notifications/initialized":
            handshake_states[session_id] = 2
            return null
        "ping":
            if not has_id:
                return null
            return { "jsonrpc": "2.0", "id": id, "result": {} }
        "logging/setLevel":
            if not has_id:
                return null
            var level = params.get("level")
            if not (level is String) or not LOG_LEVELS.has(level):
                return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Invalid params: level must be one of %s" % ", ".join(LOG_LEVELS))
            session_log_levels[session_id] = level
            return { "jsonrpc": "2.0", "id": id, "result": {} }
        "completion/complete":
            if not has_id:
                return null
            var completion = await _complete(params)
            if completion.has("error"):
                return _make_error_dict(id, ErrorCode.INVALID_PARAMS, completion["error"])
            return { "jsonrpc": "2.0", "id": id, "result": { "completion": completion } }
        "tools/list":
            if not has_id:
                return null
            return { "jsonrpc": "2.0", "id": id, "result": { "tools": tool_registry.cached_manifests } }
        "tools/call":
            if not has_id:
                return null
            return await _legacy_tools_call(session_id, id, params, context)
        "tasks/get", "tasks/result", "tasks/list", "tasks/cancel":
            if not has_id:
                return null
            if not session_supports_tasks(session_id):
                return _make_error_dict(id, ErrorCode.METHOD_NOT_FOUND, "Method not found: %s (tasks need protocol version %s)" % [method, TASKS_SINCE])
            return await _handle_task_method(session_id, id, method, params)
        "resources/list":
            if not has_id:
                return null
            return { "jsonrpc": "2.0", "id": id, "result": { "resources": _list_resources() } }
        "resources/read":
            if not has_id:
                return null
            var uri = params.get("uri", "")
            if not (uri is String):
                uri = ""
            var contents = await _read_resource(uri)
            if contents.is_empty():
                return _make_error_dict(id, ErrorCode.RESOURCE_NOT_FOUND, "Resource not found: %s" % uri)
            return { "jsonrpc": "2.0", "id": id, "result": { "contents": contents } }
        "resources/templates/list":
            if not has_id:
                return null
            return { "jsonrpc": "2.0", "id": id, "result": { "resourceTemplates": resource_registry.cached_template_manifests } }
        "resources/subscribe", "resources/unsubscribe":
            if not has_id:
                return null
            var sub_uri = params.get("uri")
            if not (sub_uri is String) or sub_uri == "":
                return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Invalid params: missing uri")
            if method == "resources/subscribe":
                # The conformance suite subscribes to mock test:// URIs that are not registered.
                var is_mock = conformance_mode and sub_uri.begins_with("test://")
                if not is_mock and not resource_registry.has_uri(sub_uri):
                    return _make_error_dict(id, ErrorCode.RESOURCE_NOT_FOUND, "Resource not found: %s" % sub_uri)
                if not subscriptions.has(session_id):
                    subscriptions[session_id] = {}
                subscriptions[session_id][sub_uri] = true
            elif subscriptions.has(session_id):
                subscriptions[session_id].erase(sub_uri)
            return { "jsonrpc": "2.0", "id": id, "result": {} }
        "prompts/list":
            if not has_id:
                return null
            return { "jsonrpc": "2.0", "id": id, "result": { "prompts": _list_prompts() } }
        "prompts/get":
            if not has_id:
                return null
            var prompt_name = params.get("name", "")
            var args = params.get("arguments")
            var prompt = _get_prompt(prompt_name if prompt_name is String else "", args if args is Dictionary else {}, null)
            return { "jsonrpc": "2.0", "id": id, "result": { "messages": prompt.get("messages", []) } }
        _:
            if has_id:
                return _make_error_dict(id, ErrorCode.METHOD_NOT_FOUND, "Method not found: %s" % method)
            return null

# --- Shared method helpers (both eras) ---

func _capabilities(modern: bool, legacy_version: String = "") -> Dictionary:
    var capabilities = {
        "tools": { "listChanged": true },
        "resources": { "subscribe": true, "listChanged": true }
    }
    if modern:
        capabilities["completions"] = {}
        capabilities["logging"] = {}
        capabilities["extensions"] = {
            TASKS_EXTENSION: {},
            MCPEventHub.EXTENSION_ID: { "listChanged": true },
            MCPSkillRegistry.EXTENSION_ID: { "directoryRead": true },
        }
    elif legacy_version >= TASKS_SINCE:
        capabilities["tasks"] = {
            "list": {},
            "cancel": {},
            "requests": { "tools": { "call": {} } }
        }
    # The mock prompts (and legacy logging) only exist in conformance mode.
    if conformance_mode:
        capabilities["prompts"] = { "listChanged": true }
        capabilities["logging"] = {}
    return capabilities

func _list_resources() -> Array:
    var res_list = []
    if conformance_mode:
        res_list = [
            { "uri": "test://static-text", "name": "Static Text Resource", "mimeType": "text/plain" },
            { "uri": "test://static-binary", "name": "Static Binary Resource", "mimeType": "application/octet-stream" },
            { "uri": "test://watched-resource", "name": "Watched Resource", "mimeType": "text/plain" }
        ]
    for manifest in resource_registry.cached_manifests:
        res_list.append(manifest)
    res_list.append_array(skill_registry.resource_manifests())
    return res_list

## Contents of a resource, or [] when the URI is unknown.
func _read_resource(uri: String) -> Array:
    var contents = []
    if uri.begins_with("skill://"):
        contents = skill_registry.read(uri)
    if contents.is_empty() and conformance_mode:
        if uri == "test://static-text":
            contents = [{ "uri": "test://static-text", "mimeType": "text/plain", "text": "This is static text resource content." }]
        elif uri == "test://static-binary":
            contents = [{ "uri": "test://static-binary", "mimeType": "application/octet-stream", "blob": "YmluYXJ5IGRhdGE=" }] # "binary data" base64
        elif uri.begins_with("test://template/"):
            # Extract template parameter (e.g. test://template/123/data)
            var param = "data"
            var parts = uri.split("/")
            if parts.size() >= 4:
                param = parts[3]
            contents = [{ "uri": uri, "mimeType": "text/plain", "text": "Template content for parameter " + param }]
    
    if contents.is_empty() and not resource_registry.available_resources.has(uri):
        var matched = resource_registry.match_template(uri)
        if not matched.is_empty():
            var entry = matched["entry"]
            var raw = await resource_registry.read_template(entry, matched["params"])
            var item = { "uri": uri, "mimeType": entry.mime_type }
            if raw.has("blob"):
                item["blob"] = raw["blob"]
            else:
                item["text"] = str(raw.get("text", ""))
            contents = [item]
    
    if contents.is_empty() and resource_registry.available_resources.has(uri):
        var res = resource_registry.available_resources[uri]
        var raw_content = await resource_registry.read_duck_resource(res)
        var content_entry = { "uri": uri, "mimeType": resource_registry._get_duck_mime_type(res) }
        if raw_content.has("text"):
            content_entry["text"] = raw_content["text"]
        elif raw_content.has("blob"):
            content_entry["blob"] = raw_content["blob"]
        contents = [content_entry]
    return contents

func _list_prompts() -> Array:
    if not conformance_mode:
        return []
    return [
        { "name": "test_simple_prompt", "description": "Simple test prompt" },
        {
            "name": "test_prompt_with_arguments",
            "description": "Prompt with arguments",
            "arguments": [
                { "name": "arg1", "description": "First argument", "required": true },
                { "name": "arg2", "description": "Second argument", "required": true }
            ]
        },
        {
            "name": "test_prompt_with_embedded_resource",
            "description": "Prompt with embedded resource",
            "arguments": [ { "name": "resourceUri", "description": "Resource URI", "required": true } ]
        },
        { "name": "test_prompt_with_image", "description": "Prompt with image" },
        { "name": "test_input_required_result_prompt", "description": "Asks the client for context first (MRTR, 2026-07-28)" }
    ]

## Conformance mock prompts. Returns { "messages": Array } for a known prompt,
## { "input_required": Dictionary } when the prompt needs client input first (modern only),
## or {} for an unknown prompt. input_responses is null on legacy requests.
func _get_prompt(prompt_name: String, args: Dictionary, input_responses: Variant) -> Dictionary:
    if not conformance_mode:
        return {}
    match prompt_name:
        "test_simple_prompt":
            return { "messages": [{ "role": "user", "content": { "type": "text", "text": "This is a simple prompt" } }] }
        "test_prompt_with_arguments":
            return { "messages": [{ "role": "user", "content": {
                "type": "text",
                "text": "Arguments: " + str(args.get("arg1", "")) + " and " + str(args.get("arg2", ""))
            } }] }
        "test_prompt_with_embedded_resource":
            return { "messages": [{ "role": "user", "content": {
                "type": "resource",
                "resource": { "uri": "test://example-resource", "mimeType": "text/plain", "text": "Resource content" }
            } }] }
        "test_prompt_with_image":
            return { "messages": [{ "role": "user", "content": {
                "type": "image",
                "data": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
                "mimeType": "image/png"
            } }] }
        "test_input_required_result_prompt":
            var context_text := "(no context)"
            if input_responses is Dictionary:
                var answer = input_responses.get("user_context")
                var content = answer.get("content") if answer is Dictionary else null
                if not (content is Dictionary) or not (content.get("context") is String):
                    return { "input_required": {
                        "user_context": {
                            "method": "elicitation/create",
                            "params": {
                                "message": "What context should the prompt use?",
                                "requestedSchema": {
                                    "type": "object",
                                    "properties": { "context": { "type": "string" } },
                                    "required": ["context"]
                                }
                            }
                        }
                    } }
                context_text = content["context"]
            return { "messages": [{ "role": "user", "content": { "type": "text", "text": "Prompt with context: " + context_text } }] }
    return {}

## completion/complete. Returns the "completion" object or { "error": message }.
func _complete(params: Dictionary) -> Dictionary:
    var ref = params.get("ref")
    var argument = params.get("argument")
    if not (ref is Dictionary) or not (argument is Dictionary):
        return { "error": "Invalid params: ref and argument are required" }
    if ref.get("type") == "ref/resource":
        return await resource_registry.complete_template_argument(
            str(ref.get("uri", "")), str(argument.get("name", "")), str(argument.get("value", "")))
    elif conformance_mode:
        return { "values": ["completedValue1", "completedValue2"] }
    # No prompts are registered outside conformance mode.
    return resource_registry.make_completion([])

## Arguments a tool receives: the client's arguments plus "_meta" with the client's
## _meta and server-side context (session_id, request_key, client_capabilities).
func _tool_arguments(params: Dictionary, session_id: String, request_key: int, client_caps: Dictionary) -> Dictionary:
    var meta = {}
    var raw_meta = params.get("_meta")
    if raw_meta is Dictionary:
        meta = raw_meta.duplicate()
    meta["session_id"] = session_id
    meta["request_key"] = request_key
    meta["tool_name"] = str(params.get("name", ""))
    meta["client_capabilities"] = client_caps
    var arguments = {}
    var raw_args = params.get("arguments")
    if raw_args is Dictionary:
        arguments = raw_args.duplicate()
    arguments["_meta"] = meta
    return arguments

## Copy of arguments carrying the client's answers and the state for the next round.
static func _with_inputs(arguments: Dictionary, responses: Dictionary, state: Variant) -> Dictionary:
    var next := arguments.duplicate()
    var meta: Dictionary = next["_meta"].duplicate()
    meta["input_responses"] = responses
    meta["request_state"] = state if state is Dictionary else {}
    next["_meta"] = meta
    return next

# --- Middleware & call history ---

func add_middleware(middleware: Callable) -> void:
    if not middleware.is_valid():
        push_error("[MCP Protocol] add_middleware(): callable is not valid.")
        return
    if not _middlewares.has(middleware):
        _middlewares.append(middleware)

func remove_middleware(middleware: Callable) -> void:
    _middlewares.erase(middleware)

func get_call_history() -> Array:
    return _call_history.duplicate()

func clear_call_history() -> void:
    _call_history.clear()

func _record_call(tool_name: String, arguments: Dictionary, raw: Dictionary, status: String, started_at: float, duration_ms: int) -> void:
    var clean_args := arguments.duplicate()
    var meta = clean_args.get("_meta", {})
    clean_args.erase("_meta")
    var era := "legacy"
    if meta is Dictionary and meta.has(MCPCallContextClass.MODERN_VERSION_META):
        era = str(meta[MCPCallContextClass.MODERN_VERSION_META])
    var entry := {
        "tool": tool_name,
        "era": era,
        "started_at": started_at,
        "duration_ms": duration_ms,
        "status": status,
        "arguments": _truncate_str(JSON.stringify(clean_args), 200),
        "result": _summarize_result(raw, status),
    }
    if call_history_size > 0:
        _call_history.append(entry)
        while _call_history.size() > call_history_size:
            _call_history.pop_front()
    tool_call_finished.emit(entry)

static func _truncate_str(text: String, max_len: int) -> String:
    if text.length() <= max_len:
        return text
    return text.substr(0, max_len - 3) + "..."

static func _summarize_result(raw: Dictionary, status: String) -> String:
    if status == "protocol_error":
        var err = raw.get(PROTOCOL_ERROR_KEY, {})
        return _truncate_str(str(err.get("message", "protocol error")) if err is Dictionary else "protocol error", 200)
    if status == "input_required":
        var reqs = raw.get("inputRequests", {})
        return "input_required(%s)" % ", ".join(PackedStringArray(reqs.keys())) if reqs is Dictionary else "input_required"
    var content = raw.get("content")
    if content is Array and not content.is_empty():
        var first = content[0]
        if first is Dictionary and first.get("type") == "text":
            return _truncate_str(str(first.get("text", "")), 200)
        if first is Dictionary:
            return "[%s]" % str(first.get("type", "content"))
    if raw.has("structuredContent"):
        return _truncate_str(JSON.stringify(raw["structuredContent"]), 200)
    return status

## Runs a tool through middleware, validation, timeout and call history.
## Returns its raw result (markers untouched).
func _execute_tool(tool: Object, arguments: Dictionary) -> Dictionary:
    var start_ms := Time.get_ticks_msec()
    var started_at := Time.get_unix_time_from_system()
    var meta = arguments.get("_meta", {})
    var tool_name := str(meta.get("tool_name", "")) if meta is Dictionary else ""
    if tool_name == "":
        tool_name = tool_registry._get_duck_tool_name(tool)

    var core_runner := func() -> Dictionary:
        if tool_registry.should_validate_tool(tool):
            var validation_error: Dictionary = tool_registry.validate_tool_arguments(tool, arguments)
            if not validation_error.is_empty():
                return validation_error
        var res = await tool_registry.execute_duck_tool(tool, arguments)
        if not (res is Dictionary):
            return MCPTaskStore._error_result("Tool did not return a valid dictionary response")
        return res

    var chain_runner := core_runner
    if not _middlewares.is_empty():
        var ctx := MCPCallContextClass.new(server, arguments)
        var mws := _middlewares.duplicate()
        chain_runner = func() -> Dictionary:
            return await _run_middleware_step(mws, 0, ctx, core_runner)

    var is_task: bool = meta is Dictionary and meta.has(RELATED_TASK_META_KEY)
    var timeout_sec: float = tool_registry.get_tool_timeout_sec(tool)
    if timeout_sec <= 0.0:
        timeout_sec = default_tool_timeout_sec

    var raw: Dictionary
    var timed_out := false
    if not is_task and timeout_sec > 0.0:
        var race := TimeoutRace.new()
        _run_into_race(race, chain_runner)
        if not race.done:
            var loop = Engine.get_main_loop()
            if loop is SceneTree:
                var timer: SceneTreeTimer = loop.create_timer(timeout_sec)
                timer.timeout.connect(race.on_timeout, CONNECT_ONE_SHOT)
                await race.settled
            else:
                await race.settled
        if race.timed_out:
            timed_out = true
            if meta is Dictionary:
                meta["_timed_out"] = true
                var req_entry: RequestEntry = _requests.get(meta.get("request_key", 0))
                if req_entry != null:
                    req_entry.timed_out = true
            raw = MCPTaskStore._error_result("Tool '%s' timed out after %s s" % [tool_name, str(timeout_sec)])
        else:
            raw = race.result
    else:
        raw = await chain_runner.call()

    var status := "ok"
    if timed_out:
        status = "timeout"
    elif is_protocol_error(raw):
        status = "protocol_error"
    elif is_input_required(raw):
        status = "input_required"
    elif raw.get("isError", false) == true:
        status = "error"

    _record_call(tool_name, arguments, raw, status, started_at, Time.get_ticks_msec() - start_ms)
    return raw

func _run_into_race(race: TimeoutRace, runner: Callable) -> void:
    var res = await runner.call()
    race.finish(res if res is Dictionary else MCPTaskStore._error_result("Tool did not return a valid dictionary response"))

func _run_middleware_step(mws: Array, index: int, ctx: MCPCallContext, core_runner: Callable) -> Dictionary:
    if index >= mws.size():
        return await core_runner.call()
    var mw: Callable = mws[index]
    if not mw.is_valid():
        return await _run_middleware_step(mws, index + 1, ctx, core_runner)
    var next := func() -> Dictionary:
        return await _run_middleware_step(mws, index + 1, ctx, core_runner)
    @warning_ignore("redundant_await")
    var res = await mw.call(ctx, next)
    if res is Dictionary:
        return res
    var msg := "Middleware returned %s instead of a Dictionary." % type_string(typeof(res))
    push_error("[MCP] " + msg)
    return MCPTaskStore._error_result(msg)

## Starts a tool without waiting. If the tool never awaits, the run is done on return.
func _start_run(tool: Object, arguments: Dictionary) -> ToolRun:
    var run := ToolRun.new()
    _finish_run(run, tool, arguments)
    return run

func _finish_run(run: ToolRun, tool: Object, arguments: Dictionary) -> void:
    run.result = await _execute_tool(tool, arguments)
    run.done = true
    run.finished.emit()

static func is_input_required(raw: Variant) -> bool:
    return raw is Dictionary and raw.get("resultType") == "input_required"

static func is_protocol_error(raw: Variant) -> bool:
    return raw is Dictionary and raw.get(PROTOCOL_ERROR_KEY) is Dictionary

static func _client_has_extension(caps: Dictionary, extension_id: String) -> bool:
    var extensions = caps.get("extensions")
    return extensions is Dictionary and extensions.has(extension_id)

## Capabilities the client lacks for these input requests ({} when all are declared).
static func _missing_input_capabilities(requests: Dictionary, caps: Dictionary) -> Dictionary:
    var missing := {}
    for key in requests:
        var request = requests[key]
        var cap: String = INPUT_CAPABILITIES.get(request.get("method", "") if request is Dictionary else "", "")
        if cap != "" and not caps.has(cap):
            missing[cap] = {}
    return missing

# --- Legacy tools/call ---

func _legacy_tools_call(session_id: String, id: Variant, params: Dictionary, context: RefCounted) -> Dictionary:
    var tool_name = params.get("name", "")
    if not (tool_name is String):
        tool_name = ""
    if tool_name == "":
        return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Invalid params: Missing tool name")
    if not tool_registry.available_tools.has(tool_name):
        return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Unknown tool: %s" % tool_name)
    var tool = tool_registry.available_tools[tool_name]
    
    # Task-augmented call (2025-11-25): answer now, run the tool in the background.
    var task_params = params.get("task")
    var wants_task = task_params is Dictionary and session_supports_tasks(session_id)
    var task_support = tool_registry.get_task_support(tool)
    if wants_task and task_support == "forbidden":
        return _make_error_dict(id, ErrorCode.METHOD_NOT_FOUND, "Tool '%s' does not support task-augmented execution" % tool_name)
    if not wants_task and task_support == "required":
        return _make_error_dict(id, ErrorCode.METHOD_NOT_FOUND, "Tool '%s' requires task-augmented execution (taskSupport: 'required')" % tool_name)
    
    var raw_meta = params.get("_meta")
    var key = _begin_request(context, false, session_id, raw_meta if raw_meta is Dictionary else {})
    var arguments = _tool_arguments(params, session_id, key, session_client_capabilities.get(session_id, {}))
    
    if wants_task:
        var record = task_store.create(session_id, tool_name, tool, task_params.get("ttl"))
        arguments["_meta"][RELATED_TASK_META_KEY] = { "taskId": record.task_id }
        _drive_task(record, tool, tool_name, arguments, _start_run(tool, arguments))
        _end_request(key)
        return { "jsonrpc": "2.0", "id": id, "result": { "task": task_store.to_dict(record) } }
    
    var raw = await _execute_tool(tool, arguments)
    # MRTR bridge: legacy clients answer input requests as server->client requests.
    var rounds := 0
    while is_input_required(raw) and rounds < MAX_INPUT_ROUNDS:
        rounds += 1
        var requests = raw.get("inputRequests", {})
        requests = requests if requests is Dictionary else {}
        var responses = await _collect_session_input(session_id, requests, {})
        if responses.is_empty() and not requests.is_empty():
            break
        arguments = _with_inputs(arguments, responses, raw.get(STATE_KEY))
        raw = await _execute_tool(tool, arguments)
    _end_request(key)
    
    if is_protocol_error(raw):
        var error: Dictionary = raw[PROTOCOL_ERROR_KEY]
        return { "jsonrpc": "2.0", "id": id, "error": error }
    if is_input_required(raw):
        raw = MCPTaskStore._error_result("Tool '%s' needs input (elicitation, sampling or roots) that this client did not provide." % tool_name)
    var result = tool_registry.finalize_tool_result(tool, raw)
    tool_called.emit(tool_name, arguments, result)
    return { "jsonrpc": "2.0", "id": id, "result": result }

## Asks a legacy session for each input request (server->client requests), skipping
## methods the client did not declare at initialize. Returns { key: result }.
func _collect_session_input(session_id: String, requests: Dictionary, extra_meta: Dictionary) -> Dictionary:
    var caps: Dictionary = session_client_capabilities.get(session_id, {})
    var responses := {}
    for key in requests:
        var request = requests[key]
        if not (request is Dictionary):
            continue
        var method := str(request.get("method", ""))
        var cap: String = INPUT_CAPABILITIES.get(method, "")
        if cap != "" and not caps.has(cap):
            continue
        var request_params = request.get("params", {})
        request_params = request_params.duplicate(true) if request_params is Dictionary else {}
        if not extra_meta.is_empty():
            var meta = request_params.get("_meta", {})
            meta = meta.duplicate() if meta is Dictionary else {}
            meta.merge(extra_meta, true)
            request_params["_meta"] = meta
        var resp = await send_request(session_id, method, request_params)
        if resp.get("result") is Dictionary:
            responses[key] = resp["result"]
    return responses

## Waits for client input inside a tool call: tasks park in input_required (modern:
## answered by tasks/update; legacy: server->client requests), legacy calls send requests
## right away. Returns { key: response } for the answered requests.
func request_input(args: Dictionary, requests: Dictionary) -> Dictionary:
    var meta = args.get("_meta", {})
    meta = meta if meta is Dictionary else {}
    var related = meta.get(RELATED_TASK_META_KEY, {})
    if related is Dictionary and related.has("taskId"):
        var record = task_store.get_task_any_session(str(related["taskId"]))
        if record == null or MCPTaskStore.is_terminal(record.status):
            return {}
        return await _collect_task_input(record, requests)
    var session_id := str(meta.get("session_id", ""))
    if session_id != "" and handshake_states.get(session_id, 0) == 2:
        return await _collect_session_input(session_id, requests, {})
    push_error("[MCP] request_input(): this 2026-07-28 call is not a task, so it cannot wait for client input. Return MCPServer.input_required(...) from the tool instead.")
    return {}

# --- Tasks (both eras) ---

## Runs a task's tool call to completion. Not awaited by the caller.
## A tool that returns input_required parks the task until the client answers,
## then runs again with the answers (args._meta.input_responses).
func _drive_task(record, tool: Object, tool_name: String, arguments: Dictionary, run: ToolRun) -> void:
    var rounds := 0
    while true:
        if not run.done:
            await run.finished
        if MCPTaskStore.is_terminal(record.status):
            return # cancelled, expired or tool removed while running
        var raw = run.result
        if is_input_required(raw):
            rounds += 1
            var requests = raw.get("inputRequests", {})
            requests = requests if requests is Dictionary else {}
            if rounds > MAX_INPUT_ROUNDS:
                task_store.fail(record, "Tool '%s' asked for input more than %d times." % [tool_name, MAX_INPUT_ROUNDS])
                return
            var responses = await _collect_task_input(record, requests)
            if MCPTaskStore.is_terminal(record.status):
                return
            if record.era == MCPTaskStore.ERA_LEGACY and responses.is_empty() and not requests.is_empty():
                task_store.fail(record, "Tool '%s' needs input that this client did not provide." % tool_name)
                return
            arguments = _with_inputs(arguments, responses, raw.get(STATE_KEY))
            run = _start_run(tool, arguments)
            continue
        if is_protocol_error(raw):
            var error: Dictionary = raw[PROTOCOL_ERROR_KEY]
            if record.era == MCPTaskStore.ERA_MODERN:
                record.error = error
            task_store.set_status(record, MCPTaskStore.STATUS_FAILED, str(error.get("message", "")),
                MCPTaskStore._error_result(str(error.get("message", ""))))
            return
        var result = tool_registry.finalize_tool_result(tool, raw)
        tool_called.emit(tool_name, arguments, result)
        # Legacy tasks report tool errors as failed; the tasks extension keeps "failed"
        # for protocol errors and reports tool errors as completed with isError.
        if record.era == MCPTaskStore.ERA_LEGACY and result.get("isError", false) == true:
            task_store.set_status(record, MCPTaskStore.STATUS_FAILED, _first_text(result), result)
        else:
            task_store.set_status(record, MCPTaskStore.STATUS_COMPLETED, "", result)
        return

## Moves a task to input_required until its requests are answered.
func _collect_task_input(record, requests: Dictionary) -> Dictionary:
    if record.era == MCPTaskStore.ERA_LEGACY:
        task_store.set_status(record, MCPTaskStore.STATUS_INPUT_REQUIRED, "Waiting for client input.")
        var answers = await _collect_session_input(record.session_id, requests,
            { RELATED_TASK_META_KEY: { "taskId": record.task_id } })
        if not MCPTaskStore.is_terminal(record.status):
            task_store.set_status(record, MCPTaskStore.STATUS_WORKING)
        return answers
    record.input_requests = requests.duplicate(true)
    record.input_responses = {}
    task_store.set_status(record, MCPTaskStore.STATUS_INPUT_REQUIRED, "Waiting for client input.")
    while not record.input_requests.is_empty() and not MCPTaskStore.is_terminal(record.status) \
            and task_store.has_task(record.task_id):
        await record.changed
    if MCPTaskStore.is_terminal(record.status) or not task_store.has_task(record.task_id):
        return {}
    var responses: Dictionary = record.input_responses
    record.input_responses = {}
    task_store.set_status(record, MCPTaskStore.STATUS_WORKING)
    return responses

func _handle_task_method(session_id: String, id: Variant, method: String, params: Dictionary) -> Dictionary:
    if method == "tasks/list":
        var page = task_store.list_tasks(session_id, params.get("cursor"))
        if page.is_empty():
            return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Invalid cursor")
        var list_result = { "tasks": page["tasks"] }
        if page["nextCursor"] != "":
            list_result["nextCursor"] = page["nextCursor"]
        return { "jsonrpc": "2.0", "id": id, "result": list_result }
    
    var task_id = params.get("taskId")
    if not (task_id is String) or task_id == "":
        return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Invalid params: missing taskId")
    var record = task_store.get_task(session_id, task_id)
    if record == null:
        return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Task not found: %s" % task_id)
    
    match method:
        "tasks/get":
            return { "jsonrpc": "2.0", "id": id, "result": task_store.to_dict(record) }
        "tasks/cancel":
            if MCPTaskStore.is_terminal(record.status):
                return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Cannot cancel task in terminal status: %s" % record.status)
            task_store.set_status(record, MCPTaskStore.STATUS_CANCELLED, "Client cancelled the task.",
                MCPTaskStore._error_result("Task was cancelled by the client."))
            return { "jsonrpc": "2.0", "id": id, "result": task_store.to_dict(record) }
        _: # tasks/result blocks until the task is terminal
            while not MCPTaskStore.is_terminal(record.status) and task_store.has_task(record.task_id):
                await record.changed
            if not MCPTaskStore.is_terminal(record.status):
                return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Task not found: %s (expired)" % task_id)
            var payload: Dictionary = record.result.duplicate(true)
            var result_meta = payload.get("_meta", {})
            if not (result_meta is Dictionary):
                result_meta = {}
            result_meta[RELATED_TASK_META_KEY] = { "taskId": record.task_id }
            payload["_meta"] = result_meta
            return { "jsonrpc": "2.0", "id": id, "result": payload }

# --- Modern (2026-07-28) requests ---

func _process_modern(message: Dictionary, context: RefCounted) -> Variant:
    var id = message.get("id")
    var method: String = message.get("method", "")
    var params = message.get("params")
    if not (params is Dictionary):
        params = {}
    if not message.has("id"):
        # No client notifications are defined on 2026-07-28 Streamable HTTP; accept and ignore.
        return null
    
    var meta = params.get("_meta")
    var header_version := _header_version(context)
    var body_version = meta.get(META_PROTOCOL_VERSION) if meta is Dictionary else null
    var requested = body_version if body_version is String else header_version
    # A header that disagrees with the body is a HeaderMismatch, even for unknown versions.
    if context != null and body_version is String and context.has_header("mcp-protocol-version") \
            and header_version != body_version:
        return _modern_error(id, ErrorCode.HEADER_MISMATCH, "MCP-Protocol-Version header does not match _meta %s" % META_PROTOCOL_VERSION, null, context)
    if (body_version is String and not MODERN_PROTOCOL_VERSIONS.has(body_version)) \
            or (body_version == null and header_version != "" and not is_supported_version(header_version)):
        return _modern_error(id, ErrorCode.UNSUPPORTED_PROTOCOL_VERSION, "Unsupported protocol version: %s" % requested,
            { "supported": Array(MODERN_PROTOCOL_VERSIONS), "requested": requested }, context)
    if not (meta is Dictionary):
        return _modern_error(id, ErrorCode.INVALID_PARAMS, "Invalid params: missing _meta with %s and %s" % [META_PROTOCOL_VERSION, META_CLIENT_CAPABILITIES], null, context, 400)
    if not (body_version is String):
        return _modern_error(id, ErrorCode.INVALID_PARAMS, "Invalid params: _meta is missing %s" % META_PROTOCOL_VERSION, null, context, 400)
    var caps = meta.get(META_CLIENT_CAPABILITIES)
    if not (caps is Dictionary):
        return _modern_error(id, ErrorCode.INVALID_PARAMS, "Invalid params: _meta is missing %s" % META_CLIENT_CAPABILITIES, null, context, 400)
    
    if context != null:
        var header_error := _validate_headers(method, params, body_version, context)
        if header_error != "":
            return _modern_error(id, ErrorCode.HEADER_MISMATCH, header_error, null, context)
    
    match method:
        "server/discover":
            var discover := {
                "supportedVersions": Array(MODERN_PROTOCOL_VERSIONS),
                "capabilities": _capabilities(true)
            }
            if instructions != "":
                discover["instructions"] = instructions
            return _modern_ok(id, discover, CACHE_TTL_DISCOVER_MS)
        "subscriptions/listen":
            return await _listen(id, params, caps, context)
        "tools/list":
            return _modern_ok(id, { "tools": tool_registry.cached_manifests }, CACHE_TTL_LIST_MS)
        "tools/call":
            return await _modern_tools_call(id, params, meta, caps, context)
        "resources/list":
            return _modern_ok(id, { "resources": _list_resources() }, CACHE_TTL_LIST_MS)
        "resources/templates/list":
            return _modern_ok(id, { "resourceTemplates": resource_registry.cached_template_manifests }, CACHE_TTL_LIST_MS)
        "resources/read":
            var uri = params.get("uri", "")
            if not (uri is String):
                uri = ""
            var contents = await _read_resource(uri)
            if contents.is_empty():
                return _modern_error(id, ErrorCode.INVALID_PARAMS, "Resource not found: %s" % uri, { "uri": uri }, context)
            return _modern_ok(id, { "contents": contents }, CACHE_TTL_READ_MS)
        "prompts/list", "prompts/get":
            if not conformance_mode:
                return _modern_error(id, ErrorCode.METHOD_NOT_FOUND, "Method not found: %s" % method, null, context)
            if method == "prompts/list":
                return _modern_ok(id, { "prompts": _list_prompts() }, CACHE_TTL_LIST_MS)
            var prompt_name = params.get("name", "")
            prompt_name = prompt_name if prompt_name is String else ""
            var prompt_args = params.get("arguments")
            var responses = params.get("inputResponses", {})
            var prompt := _get_prompt(prompt_name, prompt_args if prompt_args is Dictionary else {}, responses if responses is Dictionary else {})
            if prompt.is_empty():
                return _modern_error(id, ErrorCode.INVALID_PARAMS, "Unknown prompt: %s" % prompt_name, null, context)
            if prompt.has("input_required"):
                return _modern_input_required(id, { "inputRequests": prompt["input_required"] }, "prompts/get", prompt_name, caps, context)
            return _modern_ok(id, { "messages": prompt["messages"] })
        "completion/complete":
            var completion = await _complete(params)
            if completion.has("error"):
                return _modern_error(id, ErrorCode.INVALID_PARAMS, completion["error"], null, context)
            return _modern_ok(id, { "completion": completion })
        "tasks/get", "tasks/update", "tasks/cancel":
            return _modern_task_method(id, method, params, caps, context)
        "skills/list":
            var page: Dictionary = skill_registry.list_page(params.get("cursor"))
            if page.is_empty():
                return _modern_error(id, ErrorCode.INVALID_PARAMS, "Invalid cursor", null, context)
            var listing := { "skills": page["skills"] }
            if page["nextCursor"] != "":
                listing["nextCursor"] = page["nextCursor"]
            return _modern_ok(id, listing, CACHE_TTL_LIST_MS)
        "skills/get":
            var skill_uri = params.get("uri", "")
            var skill = skill_registry.find_by_uri(skill_uri if skill_uri is String else "")
            if skill == null:
                return _modern_error(id, ErrorCode.INVALID_PARAMS, "No skill is served at %s" % str(skill_uri), { "uri": skill_uri }, context)
            return _modern_ok(id, { "skill": skill_registry.entry(skill) }, CACHE_TTL_LIST_MS)
        "resources/directory/read":
            var dir_uri = params.get("uri", "")
            var listing: Dictionary = skill_registry.read_directory(dir_uri if dir_uri is String else "", params.get("cursor"))
            if listing.has("error"):
                return _modern_error(id, ErrorCode.INVALID_PARAMS, listing["error"], { "uri": dir_uri }, context)
            var result := { "resources": listing["resources"] }
            if listing["nextCursor"] != "":
                result["nextCursor"] = listing["nextCursor"]
            return _modern_ok(id, result, CACHE_TTL_LIST_MS)
        "events/list":
            return _modern_ok(id, { "events": event_hub.manifests() })
        "events/poll", "events/stream":
            var arguments = params.get("arguments", {})
            arguments = {} if arguments == null else arguments
            var problem: Dictionary = event_hub.validate_subscription(params.get("name"), arguments)
            if not problem.is_empty():
                return _modern_error(id, problem["code"], problem["message"], problem.get("data"), context)
            if method == "events/poll":
                return _modern_ok(id, event_hub.poll(params["name"], arguments, params.get("cursor"), params.get("maxAgeMs"), params.get("maxEvents")))
            if context == null:
                return _modern_error(id, ErrorCode.METHOD_NOT_FOUND, "events/stream needs the Streamable HTTP transport", null, context)
            var closing: Dictionary = await event_hub.open_stream(context, id, params["name"], arguments,
                params.get("cursor"), params.get("maxAgeMs"), params.get("heartbeatMs"))
            if closing.has("error"):
                return _modern_error(id, closing["error"]["code"], closing["error"]["message"], closing["error"].get("data"), context)
            return _modern_ok(id, closing)
        "events/subscribe", "events/unsubscribe":
            return _modern_error(id, ErrorCode.UNSUPPORTED, "Webhook delivery is not offered; use events/poll or events/stream.",
                { "feature": "deliveryMode", "value": "webhook" }, context)
        _:
            # Includes methods removed in 2026-07-28: initialize, ping, logging/setLevel,
            # resources/subscribe, resources/unsubscribe, tasks/result, tasks/list.
            return _modern_error(id, ErrorCode.METHOD_NOT_FOUND, "Method not found: %s" % method, null, context)

## Checks the Streamable HTTP routing headers against the body (SEP-2243).
## Returns "" when they match, otherwise the reason.
func _validate_headers(method: String, params: Dictionary, body_version: String, context: RefCounted) -> String:
    if not context.has_header("mcp-protocol-version"):
        return "Missing MCP-Protocol-Version header"
    if context.header("mcp-protocol-version") != body_version:
        return "MCP-Protocol-Version header does not match _meta %s" % META_PROTOCOL_VERSION
    if not context.has_header("mcp-method"):
        return "Missing Mcp-Method header"
    if context.header("mcp-method") != method:
        return "Mcp-Method header does not match the request method"
    var expected = null
    match method:
        "tools/call", "prompts/get":
            expected = params.get("name")
        "resources/read":
            expected = params.get("uri")
        "tasks/get", "tasks/update", "tasks/cancel":
            expected = params.get("taskId")
        "events/poll", "events/stream", "events/subscribe", "events/unsubscribe":
            expected = params.get("name")
    if expected is String:
        if not context.has_header("mcp-name"):
            return "Missing Mcp-Name header"
        var decoded = _decode_header_value(context.header("mcp-name"))
        if decoded == null:
            return "Mcp-Name header has invalid Base64"
        if decoded != expected:
            return "Mcp-Name header does not match the request body"
    if method == "tools/call" and expected is String:
        var arguments = params.get("arguments")
        arguments = arguments if arguments is Dictionary else {}
        for param_header in tool_registry.get_param_headers(expected):
            var value = _value_at_path(arguments, param_header["path"])
            if value == null:
                continue # no value in the body: the header is not expected
            var header_name: String = "mcp-param-" + str(param_header["name"]).to_lower()
            if not context.has_header(header_name):
                return "Missing Mcp-Param-%s header" % param_header["name"]
            var decoded = _decode_header_value(context.header(header_name))
            if decoded == null:
                return "Mcp-Param-%s header has invalid Base64" % param_header["name"]
            if decoded != _header_string(value):
                return "Mcp-Param-%s header does not match the argument value" % param_header["name"]
    return ""

## Decodes a header value that may use the =?base64?...?= sentinel.
## Returns null when the Base64 is invalid.
func _decode_header_value(raw: String) -> Variant:
    if raw.length() >= 11 and raw.begins_with("=?base64?") and raw.ends_with("?="):
        var inner := raw.substr(9, raw.length() - 11)
        if inner.length() % 4 != 0 or _base64_regex.search(inner) == null:
            return null
        return Marshalls.base64_to_raw(inner).get_string_from_utf8()
    return raw

static func _header_string(value: Variant) -> String:
    if value is bool:
        return "true" if value else "false"
    if value is float and is_equal_approx(value, roundf(value)):
        return str(int(value))
    return str(value)

static func _value_at_path(data: Dictionary, path: Array) -> Variant:
    var current: Variant = data
    for step in path:
        if not (current is Dictionary) or not current.has(step):
            return null
        current = current[step]
    return current

func _modern_tools_call(id: Variant, params: Dictionary, meta: Dictionary, caps: Dictionary, context: RefCounted) -> Dictionary:
    var tool_name = params.get("name", "")
    if not (tool_name is String) or tool_name == "":
        return _modern_error(id, ErrorCode.INVALID_PARAMS, "Invalid params: Missing tool name", null, context)
    if not tool_registry.available_tools.has(tool_name):
        return _modern_error(id, ErrorCode.INVALID_PARAMS, "Unknown tool: %s" % tool_name, null, context)
    var tool = tool_registry.available_tools[tool_name]
    
    var input_responses := {}
    if params.has("inputResponses"):
        var raw_responses = params["inputResponses"]
        if not (raw_responses is Dictionary):
            return _modern_error(id, ErrorCode.INVALID_PARAMS, "Invalid params: inputResponses must be an object", null, context)
        for key in raw_responses:
            if raw_responses[key] is Dictionary:
                input_responses[key] = raw_responses[key]
    var state := {}
    if params.has("requestState"):
        var verified = _verify_state(params["requestState"], "tools/call", tool_name)
        if verified == null:
            return _modern_error(id, ErrorCode.INVALID_PARAMS, "Invalid params: requestState failed its integrity check", null, context)
        state = verified
    
    var task_support = tool_registry.get_task_support(tool)
    var client_tasks = _client_has_extension(caps, TASKS_EXTENSION)
    if task_support == "required" and not client_tasks:
        return _modern_error(id, ErrorCode.MISSING_REQUIRED_CLIENT_CAPABILITY,
            "Tool '%s' only runs as a task; declare the %s extension." % [tool_name, TASKS_EXTENSION],
            { "requiredCapabilities": { "extensions": { TASKS_EXTENSION: {} } } }, context)
    
    var key = _begin_request(context, true, "", meta)
    var arguments = _with_inputs(_tool_arguments(params, "", key, caps), input_responses, state)
    
    if task_support != "forbidden" and client_tasks:
        # The server decides: task-capable tools become tasks, unless the tool asks
        # for input before it ever waits (then the client answers first, MRTR).
        var record = task_store.create(MCPTaskStore.MODERN_SESSION, tool_name, tool, null, MCPTaskStore.ERA_MODERN)
        arguments["_meta"][RELATED_TASK_META_KEY] = { "taskId": record.task_id }
        var run := _start_run(tool, arguments)
        if run.done and is_input_required(run.result):
            task_store.discard(record)
            _end_request(key)
            return _modern_input_required(id, run.result, "tools/call", tool_name, caps, context)
        _drive_task(record, tool, tool_name, arguments, run)
        _end_request(key)
        var created := task_store.to_basic_dict(record)
        created["resultType"] = "task"
        return _modern_ok(id, created)
    
    var raw = await _execute_tool(tool, arguments)
    _end_request(key)
    if is_protocol_error(raw):
        var error: Dictionary = raw[PROTOCOL_ERROR_KEY]
        return _modern_error(id, int(error.get("code", ErrorCode.INTERNAL_ERROR)), str(error.get("message", "")), error.get("data"), context)
    if is_input_required(raw):
        return _modern_input_required(id, raw, "tools/call", tool_name, caps, context)
    var result = tool_registry.finalize_tool_result(tool, raw)
    tool_called.emit(tool_name, arguments, result)
    return _modern_ok(id, result)

## Turns an input_required marker into an InputRequiredResult with a signed requestState.
## Input requests the client cannot answer (undeclared capability) give -32021.
func _modern_input_required(id: Variant, raw: Dictionary, method: String, target_name: String, caps: Dictionary, context: RefCounted) -> Dictionary:
    var requests = raw.get("inputRequests", {})
    requests = requests if requests is Dictionary else {}
    var missing := _missing_input_capabilities(requests, caps)
    if not missing.is_empty():
        return _modern_error(id, ErrorCode.MISSING_REQUIRED_CLIENT_CAPABILITY,
            "This request needs client capabilities that were not declared: %s" % ", ".join(missing.keys()),
            { "requiredCapabilities": missing }, context)
    var result := { "resultType": "input_required" }
    if not requests.is_empty():
        result["inputRequests"] = requests
    var state = raw.get(STATE_KEY)
    if state is Dictionary and not state.is_empty():
        result["requestState"] = _sign_state(method, target_name, state)
    if result.size() == 1:
        return _modern_error(id, ErrorCode.INTERNAL_ERROR, "input_required result has neither inputRequests nor state", null, context)
    return _modern_ok(id, result)

func _modern_task_method(id: Variant, method: String, params: Dictionary, caps: Dictionary, context: RefCounted) -> Dictionary:
    if not _client_has_extension(caps, TASKS_EXTENSION):
        return _modern_error(id, ErrorCode.MISSING_REQUIRED_CLIENT_CAPABILITY,
            "%s needs the %s extension." % [method, TASKS_EXTENSION],
            { "requiredCapabilities": { "extensions": { TASKS_EXTENSION: {} } } }, context)
    var task_id = params.get("taskId")
    if not (task_id is String) or task_id == "":
        return _modern_error(id, ErrorCode.INVALID_PARAMS, "Invalid params: missing taskId", null, context)
    var record = task_store.get_task(MCPTaskStore.MODERN_SESSION, task_id)
    if record == null:
        return _modern_error(id, ErrorCode.INVALID_PARAMS, "Task not found: %s" % task_id, null, context)
    match method:
        "tasks/get":
            return _modern_ok(id, task_store.to_detailed_dict(record))
        "tasks/update":
            var responses = params.get("inputResponses")
            if not (responses is Dictionary):
                return _modern_error(id, ErrorCode.INVALID_PARAMS, "Invalid params: inputResponses must be an object", null, context)
            var answered := false
            for key in responses:
                if record.input_requests.has(key) and responses[key] is Dictionary:
                    record.input_responses[key] = responses[key]
                    record.input_requests.erase(key)
                    answered = true
            if answered:
                record.changed.emit()
            return _modern_ok(id, {})
        _: # tasks/cancel: an empty ack, also for tasks that already finished
            if not MCPTaskStore.is_terminal(record.status):
                task_store.set_status(record, MCPTaskStore.STATUS_CANCELLED, "Client cancelled the task.",
                    MCPTaskStore._error_result("Task was cancelled by the client."))
            return _modern_ok(id, {})

## subscriptions/listen: keeps the response stream open and forwards the notifications
## the client asked for until it disconnects or the server stops.
func _listen(id: Variant, params: Dictionary, caps: Dictionary, context: RefCounted) -> Dictionary:
    if context == null:
        return _modern_error(id, ErrorCode.METHOD_NOT_FOUND, "subscriptions/listen needs the Streamable HTTP transport", null, context)
    var requested = params.get("notifications")
    requested = requested if requested is Dictionary else {}
    var honored := {}
    for flag in ["toolsListChanged", "resourcesListChanged", "eventsListChanged"]:
        if requested.get(flag) == true:
            honored[flag] = true
    if conformance_mode and requested.get("promptsListChanged") == true:
        honored["promptsListChanged"] = true
    for list_key in ["resourceSubscriptions", "taskIds"]:
        var values = requested.get(list_key)
        if values is Array:
            var clean: Array = []
            for value in values:
                if value is String:
                    clean.append(value)
            if list_key == "taskIds" and not _client_has_extension(caps, TASKS_EXTENSION):
                continue
            honored[list_key] = clean
    
    var listener := Listener.new()
    listener.context = context
    listener.subscription_id = id
    listener.filter = honored
    var listener_key := _next_listener_key
    _next_listener_key += 1
    listeners[listener_key] = listener
    send_to_listener(listener_key, "notifications/subscriptions/acknowledged", { "notifications": honored })
    
    context.closed.connect(func(): listener.ended.emit())
    if context.is_open():
        await listener.ended
    listeners.erase(listener_key)
    # Graceful closure (server shutdown); a closed connection drops it.
    return _modern_ok(id, { "_meta": { META_SUBSCRIPTION_ID: id } })

func _modern_ok(id: Variant, result: Dictionary, cache_ttl_ms: int = -1) -> Dictionary:
    var out := result.duplicate()
    if not out.has("resultType"):
        out["resultType"] = "complete"
    var meta = out.get("_meta")
    meta = meta.duplicate() if meta is Dictionary else {}
    meta[META_SERVER_INFO] = SERVER_INFO.duplicate()
    out["_meta"] = meta
    if cache_ttl_ms >= 0:
        out["ttlMs"] = cache_ttl_ms
        out["cacheScope"] = "private"
    return { "jsonrpc": "2.0", "id": id, "result": out }

## JSON-RPC error for a modern request. Sets the HTTP status the spec asks for:
## 400 for header, capability and version errors, 404 for unknown methods.
func _modern_error(id: Variant, code: int, message: String, data: Variant, context: RefCounted, http_status: int = -1) -> Dictionary:
    if http_status < 0:
        match code:
            ErrorCode.HEADER_MISMATCH, ErrorCode.MISSING_REQUIRED_CLIENT_CAPABILITY, ErrorCode.UNSUPPORTED_PROTOCOL_VERSION:
                http_status = 400
            ErrorCode.METHOD_NOT_FOUND:
                http_status = 404
            _:
                http_status = 200
    if context != null:
        context.http_status = http_status
    var error := { "code": code, "message": message }
    if data != null:
        error["data"] = data
    return { "jsonrpc": "2.0", "id": id, "error": error }

# --- requestState (MRTR) ---

## Signs tool state so a client cannot change it: base64(JSON) + "." + HMAC-SHA256.
## The state is bound to the method and tool/prompt name and expires.
func _sign_state(method: String, target_name: String, state: Dictionary) -> String:
    var payload := JSON.stringify({
        "m": method,
        "n": target_name,
        "s": state,
        "e": int(Time.get_unix_time_from_system()) + REQUEST_STATE_TTL_SEC
    })
    var body := Marshalls.utf8_to_base64(payload)
    return body + "." + _state_mac(body)

## The state Dictionary, or null when the token was changed, expired or belongs elsewhere.
func _verify_state(token: Variant, method: String, target_name: String) -> Variant:
    if not (token is String):
        return null
    var dot: int = token.rfind(".")
    if dot <= 0:
        return null
    var body: String = token.substr(0, dot)
    var mac: String = token.substr(dot + 1)
    if not _crypto.constant_time_compare(_state_mac(body).to_utf8_buffer(), mac.to_utf8_buffer()):
        return null
    var payload = JSON.parse_string(Marshalls.base64_to_utf8(body))
    if not (payload is Dictionary) or payload.get("m") != method or payload.get("n") != target_name:
        return null
    if float(payload.get("e", 0)) < Time.get_unix_time_from_system():
        return null
    var state = payload.get("s")
    return state if state is Dictionary else {}

func _state_mac(body: String) -> String:
    return _crypto.hmac_digest(HashingContext.HASH_SHA256, _state_key, body.to_utf8_buffer()).hex_encode()

static func _first_text(result: Dictionary) -> String:
    var content = result.get("content", [])
    if content is Array:
        for item in content:
            if item is Dictionary and item.get("type") == "text":
                return str(item.get("text", ""))
    return ""

func _make_error_dict(id: Variant, code: int, message: String) -> Dictionary:
    return {
        "jsonrpc": "2.0",
        "id": id,
        "error": {
            "code": code,
            "message": message
        }
    }
