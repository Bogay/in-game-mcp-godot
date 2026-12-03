extends Node

## Core Autoload for the Godot In-Game Model Context Protocol (MCP) Server.
## Acts as the main orchestrator, dynamically loading and managing transport,
## registry, and JSON-RPC protocol layers.

signal tools_changed()
signal tool_called(tool_name: String, arguments: Dictionary, response: Dictionary)
signal resources_changed()

@export_enum("WebSocket", "SSE") var transport: String = "SSE"
@export var port: int = 9090
@export var bind_address: String = "127.0.0.1"
@export var allowed_hosts: PackedStringArray = ["localhost", "127.0.0.1", "[::1]", "::1"]
@export var auto_start: bool = true
## In Web exports, expose tools via WebMCP (document.modelContext) instead of a network transport.
@export var webmcp: bool = true
## Sent to clients in the initialize result. Tell the model how to use your tools
## (e.g. "Call get_state first"). Scenes may change it; clients read it when they connect.
@export_multiline var instructions: String = "":
    set(val):
        instructions = val
        if protocol_handler:
            protocol_handler.instructions = val
@export var conformance_mode: bool = false:
    set(val):
        conformance_mode = val
        if protocol_handler:
            protocol_handler.conformance_mode = val

# Helper component preloads
const MCPToolRegistryClass = preload("res://addons/mcp_server/core/mcp_tool_registry.gd")
const MCPResourceRegistryClass = preload("res://addons/mcp_server/core/mcp_resource_registry.gd")
const MCPProtocolHandlerClass = preload("res://addons/mcp_server/core/mcp_protocol_handler.gd")
const MCPWebSocketTransportClass = preload("res://addons/mcp_server/core/mcp_websocket_transport.gd")
const MCPSSETransportClass = preload("res://addons/mcp_server/core/mcp_sse_transport.gd")
const MCPWebMCPBridgeClass = preload("res://addons/mcp_server/core/mcp_webmcp_bridge.gd")
## JSON-RPC error codes, also reachable as MCPServer.ErrorCode.REQUEST_TIMEOUT etc.
const ErrorCode = preload("res://addons/mcp_server/core/mcp_error_codes.gd")

## Core Sub-components
var tool_registry = MCPToolRegistryClass.new()
var resource_registry = MCPResourceRegistryClass.new()
var protocol_handler = MCPProtocolHandlerClass.new(tool_registry, resource_registry)
var active_transport: RefCounted
var webmcp_bridge: RefCounted

## Backwards compatibility accessors for external tools and scenes
var available_tools: Dictionary:
    get: return tool_registry.available_tools

var cached_manifests: Array:
    get: return tool_registry.cached_manifests

var connected_peers: Array:
    get:
        if active_transport:
            if "connected_peers" in active_transport:
                return active_transport.connected_peers
            elif "sse_sessions" in active_transport:
                return active_transport.sse_sessions.values()
        return []

func _ready() -> void:
    _load_config()
    protocol_handler.conformance_mode = conformance_mode
    protocol_handler.instructions = instructions
    
    # 1. Wire internal component signals up to the Autoload's public signals
    tool_registry.tools_changed.connect(func(): tools_changed.emit())
    resource_registry.resources_changed.connect(func(): resources_changed.emit())
    
    protocol_handler.tool_called.connect(
        func(tool_name: String, arguments: Dictionary, response: Dictionary):
            tool_called.emit(tool_name, arguments, response)
    )
    protocol_handler.request_sent.connect(
        func(session_id: String, payload: Dictionary):
            if active_transport:
                active_transport.send_to_client(session_id, payload)
    )
    tools_changed.connect(_on_tools_changed)
    resources_changed.connect(_on_resources_changed)
    
    # 2. Automatically start the server if configured
    if auto_start:
        start_server()

func _load_config() -> void:
    # 1. Load from ProjectSettings if defined
    if ProjectSettings.has_setting("mcp_server/transport"):
        transport = ProjectSettings.get_setting("mcp_server/transport")
    if ProjectSettings.has_setting("mcp_server/port"):
        port = ProjectSettings.get_setting("mcp_server/port")
    if ProjectSettings.has_setting("mcp_server/bind_address"):
        bind_address = ProjectSettings.get_setting("mcp_server/bind_address")
    if ProjectSettings.has_setting("mcp_server/allowed_hosts"):
        allowed_hosts = ProjectSettings.get_setting("mcp_server/allowed_hosts")
    if ProjectSettings.has_setting("mcp_server/auto_start"):
        auto_start = ProjectSettings.get_setting("mcp_server/auto_start")
    if ProjectSettings.has_setting("mcp_server/conformance_mode"):
        conformance_mode = ProjectSettings.get_setting("mcp_server/conformance_mode")

    # 2. Load from Environment Variables (higher priority)
    if OS.has_environment("MCP_TRANSPORT"):
        transport = OS.get_environment("MCP_TRANSPORT")
    if OS.has_environment("MCP_PORT"):
        port = OS.get_environment("MCP_PORT").to_int()
    if OS.has_environment("MCP_BIND_ADDRESS"):
        bind_address = OS.get_environment("MCP_BIND_ADDRESS")
    if OS.has_environment("MCP_ALLOWED_HOSTS"):
        allowed_hosts = OS.get_environment("MCP_ALLOWED_HOSTS").split(",")
    if OS.has_environment("MCP_AUTO_START"):
        auto_start = OS.get_environment("MCP_AUTO_START").to_lower() in ["true", "1", "yes"]
    if OS.has_environment("MCP_CONFORMANCE_MODE"):
        conformance_mode = OS.get_environment("MCP_CONFORMANCE_MODE").to_lower() in ["true", "1", "yes"]

    # 3. Load from Command-line Arguments (highest priority)
    for arg in OS.get_cmdline_args():
        if arg.begins_with("--mcp-transport="):
            transport = arg.substr("--mcp-transport=".length())
        elif arg.begins_with("--mcp-port="):
            port = arg.substr("--mcp-port=".length()).to_int()
        elif arg.begins_with("--mcp-bind-address="):
            bind_address = arg.substr("--mcp-bind-address=".length())
        elif arg.begins_with("--mcp-allowed-hosts="):
            allowed_hosts = arg.substr("--mcp-allowed-hosts=".length()).split(",")
        elif arg.begins_with("--mcp-auto-start="):
            var val = arg.substr("--mcp-auto-start=".length()).to_lower()
            auto_start = val in ["true", "1", "yes"]
        elif arg.begins_with("--mcp-conformance-mode="):
            var val = arg.substr("--mcp-conformance-mode=".length()).to_lower()
            conformance_mode = val in ["true", "1", "yes"]

## How often (ms) tasks are checked for expiry and for removed tools.
const TASK_SWEEP_INTERVAL_MS := 500
var _next_task_sweep_ms := 0

func _process(_delta: float) -> void:
    if active_transport:
        active_transport.poll()
    var now = Time.get_ticks_msec()
    _flush_resource_updates(now)
    if now >= _next_task_sweep_ms:
        _next_task_sweep_ms = now + TASK_SWEEP_INTERVAL_MS
        protocol_handler.task_store.sweep(
            func(tool_name: String, tool: Object) -> bool:
                return tool_registry.available_tools.get(tool_name) == tool
        )

## Starts the active transport and begins listening for incoming client connections.
func start_server() -> bool:
    if OS.has_feature("web") and webmcp:
        if webmcp_bridge == null:
            webmcp_bridge = MCPWebMCPBridgeClass.new(tool_registry, protocol_handler)
            return await webmcp_bridge.start()
        return true
    if active_transport:
        return true
        
    # Instantiate the correct transport layer
    if transport == "WebSocket":
        active_transport = MCPWebSocketTransportClass.new()
    else:
        active_transport = MCPSSETransportClass.new()
        
    # Wire incoming transport messages to the protocol processor
    active_transport.message_received.connect(
        func(session_id: String, text: String, responder: Callable):
            var response_text = await protocol_handler.process_message(session_id, text)
            responder.call(response_text)
    )
    
    active_transport.session_closed.connect(protocol_handler.close_session)
    
    var success = active_transport.start(port, bind_address)
    if not success:
        active_transport = null
        return false
    return true

## Stops the active transport and shuts down all active client connections.
func stop_server() -> void:
    if webmcp_bridge:
        webmcp_bridge.stop()
        webmcp_bridge = null
    if active_transport:
        active_transport.stop()
        active_transport = null
        
    protocol_handler.reset_sessions()
    print("[MCP Server] Server stopped.")

# --- Tool Registration (Delegates to Tool Registry) ---

## Registers a standard MCPTool or any duck-typed object implementing execute and get_tool_name
func register_tool(tool: Object) -> void:
    tool_registry.register_tool(tool)

## Unregisters a registered tool by reference.
func unregister_tool(tool: Object) -> void:
    tool_registry.unregister_tool(tool)

## Unregisters a registered tool by its name.
func unregister_tool_name(tool_name: String) -> void:
    tool_registry.unregister_tool_name(tool_name)

## Thin wrapper registry for lambdas and inline functions.
## options: optional "title" (String), "annotations" (Dictionary with readOnlyHint,
## destructiveHint, idempotentHint, openWorldHint), "outputSchema" (Dictionary) and
## "taskSupport" ("forbidden", "optional" or "required").
func register_function(tool_name: String, desc: String, schema: Dictionary, target: Callable, metadata: Dictionary = {}, options: Dictionary = {}) -> void:
    tool_registry.register_function(tool_name, desc, schema, target, metadata, options)

## Registers all child tools found within an MCPCommandGroup
func register_command_group(group: MCPCommandGroup) -> void:
    tool_registry.register_command_group(group)

## Unregisters all child tools of an MCPCommandGroup
func unregister_command_group(group: MCPCommandGroup) -> void:
    tool_registry.unregister_command_group(group)

# --- Tasks (spec 2025-11-25, experimental) ---

## Returns the task ID when this tool call runs as a task, otherwise "".
## Tools use it to decide whether to wait for the game outcome.
func get_task_id(args: Dictionary) -> String:
    var meta = args.get("_meta", {})
    if not (meta is Dictionary):
        return ""
    var related = meta.get(protocol_handler.RELATED_TASK_META_KEY, {})
    if related is Dictionary:
        return str(related.get("taskId", ""))
    return ""

## False once the task was cancelled, expired, its session ended, or it finished.
## Long-running tools poll this and stop their game-side work when it turns false.
func is_task_active(task_id: String) -> bool:
    var record = protocol_handler.task_store.get_task_any_session(task_id)
    return record != null and not protocol_handler.MCPTaskStore.is_terminal(record.status)

## Sets the human-readable progress message of a running task (e.g. "2/3 units arrived").
func set_task_status_message(task_id: String, message: String) -> void:
    var record = protocol_handler.task_store.get_task_any_session(task_id)
    if record != null:
        protocol_handler.task_store.set_message(record, message)

# --- Broadcast and Notifications ---

func _on_tools_changed() -> void:
    var notification = {
        "jsonrpc": "2.0",
        "method": "notifications/tools/list_changed"
    }
    _broadcast(notification)

func _on_resources_changed() -> void:
    var notification = {
        "jsonrpc": "2.0",
        "method": "notifications/resources/list_changed"
    }
    _broadcast(notification)

## Registers a custom MCPResource script object in the registry
func register_resource(resource: Object) -> void:
    resource_registry.register_resource(resource)

## Unregisters an MCPResource object
func unregister_resource(resource: Object) -> void:
    resource_registry.unregister_resource(resource)

## Unregisters a resource by its URI
func unregister_resource_uri(uri: String) -> void:
    resource_registry.unregister_uri(uri)

## Registers a resource dynamically using an inline read callback lambda.
## options: optional "title" (String) and "icons" (Array, see make_icon()).
func register_dynamic_resource(uri: String, name: String, mime_type: String, desc: String, read_callback: Callable, options: Dictionary = {}) -> void:
    resource_registry.register_dynamic_resource(uri, name, mime_type, desc, read_callback, options)

## Builds an icon entry (PNG data URI) from an Image, scaled to size x size.
## Use it for the "icons" option of tools and resources.
func make_icon(image: Image, size: int = 48) -> Dictionary:
    var copy := image.duplicate() as Image
    if copy.is_compressed():
        copy.decompress()
    copy.resize(size, size, Image.INTERPOLATE_BILINEAR)
    var png := copy.save_png_to_buffer()
    return {
        "src": "data:image/png;base64," + Marshalls.raw_to_base64(png),
        "mimeType": "image/png",
        "sizes": ["%dx%d" % [size, size]]
    }

## Registers a parameterized resource such as "vn://node/{id}".
## read_callback(params: Dictionary) gets the URI variables. completions maps a variable
## name to an Array of values or a Callable(prefix: String) -> Array (for completion/complete).
func register_resource_template(uri_template: String, name: String, mime_type: String, desc: String, read_callback: Callable, completions: Dictionary = {}) -> void:
    resource_registry.register_resource_template(uri_template, name, mime_type, desc, read_callback, completions)

func unregister_resource_template(uri_template: String) -> void:
    resource_registry.unregister_resource_template(uri_template)

## Minimum time between two notifications/resources/updated for the same URI and session.
const RESOURCE_UPDATE_INTERVAL_MS := 250
var _last_update_ms: Dictionary = {}     # "session|uri" -> ticks
var _pending_updates: Dictionary = {}    # "session|uri" -> [session_id, uri]

## Tells subscribed clients that a resource changed (notifications/resources/updated).
## Safe to call every frame: updates are rate-limited per URI and session, and the
## last change is always delivered.
func notify_resource_updated(uri: String) -> void:
    for session_id in protocol_handler.subscribers(uri):
        _pending_updates[session_id + "|" + uri] = [session_id, uri]
    _flush_resource_updates(Time.get_ticks_msec())

func _flush_resource_updates(now: int) -> void:
    if _pending_updates.is_empty() or active_transport == null:
        return
    for key in _pending_updates.keys():
        if now - _last_update_ms.get(key, -RESOURCE_UPDATE_INTERVAL_MS) < RESOURCE_UPDATE_INTERVAL_MS:
            continue
        var pair = _pending_updates[key]
        _pending_updates.erase(key)
        _last_update_ms[key] = now
        if protocol_handler.subscriptions.get(pair[0], {}).has(pair[1]):
            active_transport.send_to_client(pair[0], {
                "jsonrpc": "2.0",
                "method": "notifications/resources/updated",
                "params": { "uri": pair[1] }
            })

func _broadcast(message: Dictionary) -> void:
    if active_transport:
        active_transport.broadcast(message)

# --- Conformance and Utility APIs ---

## Sends a log message notification to every initialized client whose
## logging/setLevel allows this level ("debug" ... "emergency").
func send_log_message(level: String, data: Variant, logger: String = "") -> void:
    var params = {
        "level": level,
        "data": data
    }
    if logger != "":
        params["logger"] = logger
    var msg = {
        "jsonrpc": "2.0",
        "method": "notifications/message",
        "params": params
    }
    if active_transport == null:
        return
    for session_id in protocol_handler.initialized_sessions():
        if protocol_handler.should_log(session_id, level):
            active_transport.send_to_client(session_id, msg)

## Sends a progress notification to all connected clients
func send_progress(progress_token: Variant, progress: float, total: float) -> void:
    var msg = {
        "jsonrpc": "2.0",
        "method": "notifications/progress",
        "params": {
            "progressToken": progress_token,
            "progress": progress,
            "total": total
        }
    }
    _broadcast(msg)

## Sends a request message to a client session and awaits the response.
## On timeout the result has an "error" with code ErrorCode.REQUEST_TIMEOUT and the
## client is told to cancel; if the session ends first, ErrorCode.CONNECTION_CLOSED.
func send_client_request(session_id: String, method: String, params: Dictionary, timeout_sec: float = 60.0) -> Dictionary:
    var result = await protocol_handler.send_request(session_id, method, params, timeout_sec)
    return result
