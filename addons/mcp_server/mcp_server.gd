extends Node

## Core Autoload for the Godot In-Game Model Context Protocol (MCP) Server.
## Acts as the main orchestrator, dynamically loading and managing transport,
## registry, and JSON-RPC protocol layers.

signal tools_changed()
signal tool_called(tool_name: String, arguments: Dictionary, response: Dictionary)
signal tool_call_finished(entry: Dictionary)
signal resources_changed()

## "HTTP" (Streamable HTTP, the MCP transport) or "WebSocket".
## "SSE" is the old name for "HTTP" and still works.
## Deprecated: "WebSocket" is not an MCP transport (the spec defines stdio and Streamable
## HTTP only). It keeps working but gets no new features and will be removed in a major version.
@export_enum("HTTP", "WebSocket") var transport: String = "HTTP"
@export var port: int = 9090
@export var bind_address: String = "127.0.0.1"
@export var allowed_hosts: PackedStringArray = ["localhost", "127.0.0.1", "[::1]", "::1"]
## Optional shared secret. When set, HTTP clients must send "Authorization: Bearer <token>"
## (401 otherwise). Set it whenever bind_address is not a loopback address. Prefer the
## MCP_AUTH_TOKEN environment variable over saving it in the project.
## The deprecated WebSocket transport cannot check it and refuses to start when it is set.
@export var auth_token: String = ""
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
## Validate every tool's arguments against its inputSchema before calling execute().
## Always on for register_method() tools and tools with options.validate = true.
@export var validate_tool_arguments: bool = false:
    set(val):
        validate_tool_arguments = val
        if tool_registry:
            tool_registry.validate_arguments = val
## Default timeout (seconds) for non-task tool calls (0 = no timeout).
@export var default_tool_timeout_sec: float = 0.0:
    set(val):
        default_tool_timeout_sec = maxf(0.0, val)
        if protocol_handler:
            protocol_handler.default_tool_timeout_sec = default_tool_timeout_sec
## Number of recent tool calls kept in get_call_history().
@export var call_history_size: int = 50:
    set(val):
        call_history_size = maxi(0, val)
        if protocol_handler:
            protocol_handler.call_history_size = call_history_size
## When true, only tools with annotations.readOnlyHint == true are visible or callable.
@export var read_only_mode: bool = false:
    set(val):
        read_only_mode = val
        if tool_registry:
            tool_registry.set_read_only_mode(val)
## Folders scanned at startup with register_tools_in().
@export var tool_directories: PackedStringArray = PackedStringArray()
## Show a non-interactive in-game overlay of recent MCP tool calls (skipped in headless runs).
@export var show_activity_overlay: bool = false:
    set(val):
        show_activity_overlay = val
        if is_inside_tree():
            _sync_activity_overlay()

# Helper component preloads
const MCPToolRegistryClass = preload("res://addons/mcp_server/core/mcp_tool_registry.gd")
const MCPResourceRegistryClass = preload("res://addons/mcp_server/core/mcp_resource_registry.gd")
const MCPProtocolHandlerClass = preload("res://addons/mcp_server/core/mcp_protocol_handler.gd")
const MCPWebSocketTransportClass = preload("res://addons/mcp_server/core/mcp_websocket_transport.gd")
const MCPSSETransportClass = preload("res://addons/mcp_server/core/mcp_sse_transport.gd")
const MCPCallContextClass = preload("res://addons/mcp_server/core/mcp_call_context.gd")
const MCPWebMCPBridgeClass = preload("res://addons/mcp_server/core/mcp_webmcp_bridge.gd")
const MCPExposureClass = preload("res://addons/mcp_server/core/mcp_exposure.gd")
## JSON-RPC error codes, also reachable as MCPServer.ErrorCode.REQUEST_TIMEOUT etc.
const ErrorCode = preload("res://addons/mcp_server/core/mcp_error_codes.gd")

## Core Sub-components
var tool_registry = MCPToolRegistryClass.new()
var resource_registry = MCPResourceRegistryClass.new()
var protocol_handler = MCPProtocolHandlerClass.new(tool_registry, resource_registry)
var active_transport: RefCounted
var webmcp_bridge: RefCounted
## Allowlisted node properties and methods (expose_property / expose_method).
var exposure = MCPExposureClass.new(tool_registry)
## Game events for the events extension (register_event / emit_event).
var event_hub:
    get: return protocol_handler.event_hub
## Agent Skills served as skill:// resources (register_skill_directory and friends).
var skill_registry:
    get: return protocol_handler.skill_registry
## Recent engine errors, warnings and prints (Godot 4.5+), read by the get_game_logs tool.
## null when the engine has no Logger class.
var log_capture: RefCounted
var _activity_overlay: CanvasLayer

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
    # Keep serving while the game is paused (control_time tool, pause menus).
    process_mode = Node.PROCESS_MODE_ALWAYS
    if ClassDB.class_exists("Logger") and OS.has_method("add_logger"):
        log_capture = load("res://addons/mcp_server/core/mcp_log_capture.gd").new()
        OS.call("add_logger", log_capture)
    _load_config()
    protocol_handler.server = self
    protocol_handler.conformance_mode = conformance_mode
    protocol_handler.instructions = instructions
    protocol_handler.default_tool_timeout_sec = default_tool_timeout_sec
    protocol_handler.call_history_size = call_history_size
    tool_registry.validate_arguments = validate_tool_arguments
    tool_registry.set_read_only_mode(read_only_mode)
    
    # 1. Wire internal component signals up to the Autoload's public signals
    tool_registry.tools_changed.connect(func(): tools_changed.emit())
    resource_registry.resources_changed.connect(func(): resources_changed.emit())
    
    protocol_handler.tool_called.connect(
        func(tool_name: String, arguments: Dictionary, response: Dictionary):
            tool_called.emit(tool_name, arguments, response)
    )
    protocol_handler.tool_call_finished.connect(
        func(entry: Dictionary):
            tool_call_finished.emit(entry)
    )
    protocol_handler.request_sent.connect(
        func(session_id: String, payload: Dictionary):
            if active_transport:
                active_transport.send_to_client(session_id, payload)
    )
    tools_changed.connect(_on_tools_changed)
    resources_changed.connect(_on_resources_changed)
    event_hub.list_changed.connect(
        func(): protocol_handler.notify_listeners("eventsListChanged", "notifications/events/list_changed"))
    # Skill files are resources, so a skill change is a resource list change.
    skill_registry.changed.connect(func(): resources_changed.emit())
    
    # 2. Load any configured tool directories and optional debug overlay
    for dir_path in tool_directories:
        var trimmed := dir_path.strip_edges()
        if trimmed != "":
            register_tools_in(trimmed)
    _sync_activity_overlay()

    # 3. Automatically start the server if configured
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
    if ProjectSettings.has_setting("mcp_server/auth_token"):
        auth_token = ProjectSettings.get_setting("mcp_server/auth_token")
    if ProjectSettings.has_setting("mcp_server/validate_tool_arguments"):
        validate_tool_arguments = ProjectSettings.get_setting("mcp_server/validate_tool_arguments")
    if ProjectSettings.has_setting("mcp_server/default_tool_timeout_sec"):
        default_tool_timeout_sec = float(ProjectSettings.get_setting("mcp_server/default_tool_timeout_sec"))
    if ProjectSettings.has_setting("mcp_server/read_only_mode"):
        read_only_mode = ProjectSettings.get_setting("mcp_server/read_only_mode")
    if ProjectSettings.has_setting("mcp_server/tool_directories"):
        tool_directories = ProjectSettings.get_setting("mcp_server/tool_directories")
    if ProjectSettings.has_setting("mcp_server/show_activity_overlay"):
        show_activity_overlay = ProjectSettings.get_setting("mcp_server/show_activity_overlay")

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
    if OS.has_environment("MCP_AUTH_TOKEN"):
        auth_token = OS.get_environment("MCP_AUTH_TOKEN")
    if OS.has_environment("MCP_VALIDATE_ARGUMENTS"):
        validate_tool_arguments = OS.get_environment("MCP_VALIDATE_ARGUMENTS").to_lower() in ["true", "1", "yes"]
    if OS.has_environment("MCP_TOOL_TIMEOUT_SEC"):
        default_tool_timeout_sec = OS.get_environment("MCP_TOOL_TIMEOUT_SEC").to_float()
    if OS.has_environment("MCP_READ_ONLY"):
        read_only_mode = OS.get_environment("MCP_READ_ONLY").to_lower() in ["true", "1", "yes"]
    if OS.has_environment("MCP_TOOL_DIRECTORIES"):
        tool_directories = OS.get_environment("MCP_TOOL_DIRECTORIES").split(",", false)
    if OS.has_environment("MCP_ACTIVITY_OVERLAY"):
        show_activity_overlay = OS.get_environment("MCP_ACTIVITY_OVERLAY").to_lower() in ["true", "1", "yes"]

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
        elif arg.begins_with("--mcp-auth-token="):
            auth_token = arg.substr("--mcp-auth-token=".length())
        elif arg.begins_with("--mcp-conformance-mode="):
            var val = arg.substr("--mcp-conformance-mode=".length()).to_lower()
            conformance_mode = val in ["true", "1", "yes"]
        elif arg == "--mcp-validate-arguments":
            validate_tool_arguments = true
        elif arg.begins_with("--mcp-validate-arguments="):
            var val = arg.substr("--mcp-validate-arguments=".length()).to_lower()
            validate_tool_arguments = val in ["true", "1", "yes"]
        elif arg.begins_with("--mcp-tool-timeout-sec="):
            default_tool_timeout_sec = arg.substr("--mcp-tool-timeout-sec=".length()).to_float()
        elif arg == "--mcp-read-only":
            read_only_mode = true
        elif arg.begins_with("--mcp-read-only="):
            var val = arg.substr("--mcp-read-only=".length()).to_lower()
            read_only_mode = val in ["true", "1", "yes"]
        elif arg == "--mcp-activity-overlay":
            show_activity_overlay = true
        elif arg.begins_with("--mcp-activity-overlay="):
            var val = arg.substr("--mcp-activity-overlay=".length()).to_lower()
            show_activity_overlay = val in ["true", "1", "yes"]

## How often (ms) tasks are checked for expiry and for removed tools.
const TASK_SWEEP_INTERVAL_MS := 500
var _next_task_sweep_ms := 0

func _exit_tree() -> void:
    if log_capture and OS.has_method("remove_logger"):
        OS.call("remove_logger", log_capture)

func _sync_activity_overlay() -> void:
    if not show_activity_overlay or DisplayServer.get_name() == "headless":
        if is_instance_valid(_activity_overlay):
            _activity_overlay.queue_free()
            _activity_overlay = null
        return
    if is_instance_valid(_activity_overlay):
        return
    var overlay_script = load("res://addons/mcp_server/debug/mcp_activity_overlay.gd")
    if overlay_script == null:
        return
    _activity_overlay = overlay_script.new()
    add_child(_activity_overlay)
    _activity_overlay.attach(self)

func _process(_delta: float) -> void:
    if active_transport:
        active_transport.poll()
    var now = Time.get_ticks_msec()
    _flush_resource_updates(now)
    event_hub.tick(now)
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
        
    if transport == "WebSocket":
        push_warning("[MCP Server] The WebSocket transport is deprecated and not part of the MCP spec. Use HTTP (Streamable HTTP).")
    if transport == "WebSocket" and auth_token != "":
        push_error("[MCP Server] The WebSocket transport cannot check auth_token. Use the HTTP transport, or clear the token.")
        return false
    if auth_token == "" and not is_loopback_address(bind_address):
        push_warning("[MCP Server] Listening on %s without auth_token: anyone who can reach this port can control the game. Set MCP_AUTH_TOKEN." % bind_address)
    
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
    # Streamable HTTP POSTs come with a request context (headers, response stream, status).
    active_transport.request_received.connect(
        func(session_id: String, text: String, context: RefCounted):
            var response_text = await protocol_handler.process_message(session_id, text, context)
            context.respond(response_text)
    )
    
    active_transport.session_closed.connect(protocol_handler.close_session)
    active_transport.auth_token = auth_token
    
    var success = active_transport.start(port, bind_address)
    if not success:
        active_transport = null
        return false
    return true

## True for addresses only this machine can reach.
static func is_loopback_address(address: String) -> bool:
    return address in ["127.0.0.1", "localhost", "::1", "[::1]"] or address.begins_with("127.")

## Stops the active transport and shuts down all active client connections.
func stop_server() -> void:
    if webmcp_bridge:
        webmcp_bridge.stop()
        webmcp_bridge = null
    # First, so open subscriptions/listen streams get their final response.
    protocol_handler.reset_sessions()
    if active_transport:
        active_transport.stop()
        active_transport = null
    print("[MCP Server] Server stopped.")

# --- Tool Registration (Delegates to Tool Registry) ---

## Registers a standard MCPTool or any duck-typed object implementing execute and get_tool_name.
## options: optional "tags" (Array of Strings) and "owner" (Node).
func register_tool(tool: Object, options: Dictionary = {}) -> void:
    tool_registry.register_tool(tool, options)

## Enables or disables one tool by name.
func set_tool_enabled(tool_name: String, enabled: bool) -> void:
    tool_registry.set_tool_enabled(tool_name, enabled)

## Enables or disables every tool carrying `tag`.
func set_tag_enabled(tag: String, enabled: bool) -> void:
    tool_registry.set_tag_enabled(tag, enabled)

## True when `tool_name` is currently visible and callable.
func is_tool_enabled(tool_name: String) -> bool:
    return tool_registry.is_tool_enabled(tool_name)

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

## Registers a method on `target` as a tool, inferring its input schema from its GDScript signature.
## A parameter named `ctx` or typed `MCPCallContext` is injected at call time.
func register_method(target: Object, method: String, options: Dictionary = {}) -> void:
    tool_registry.register_method(target, method, options, self)

## Registers several methods on `target` (array of method names or { "method": ..., ... } dicts).
func register_methods(target: Object, methods: Array, options: Dictionary = {}) -> void:
    tool_registry.register_methods(target, methods, options, self)

## Registers all child tools found within an MCPCommandGroup, or any object with
## get_tools() (Array of tools) and an optional `prefix` (e.g. a GDExtension class).
func register_command_group(group: Object) -> void:
    tool_registry.register_command_group(group)

## Unregisters all child tools of an MCPCommandGroup
func unregister_command_group(group: Object) -> void:
    tool_registry.unregister_command_group(group)

## Loads every `.gd` script in `dir_path` whose instances look like a tool (get_tool_name + execute)
## or a resource (get_uri + read), instantiates it (adding Nodes as children of MCPServer),
## and registers it. Scripts whose `_init` requires arguments are skipped with a warning.
func register_tools_in(dir_path: String, recursive: bool = true) -> int:
    var dir := DirAccess.open(dir_path)
    if dir == null:
        push_warning("[MCP Server] register_tools_in(): cannot open directory '%s'." % dir_path)
        return 0
    var count := 0
    dir.list_dir_begin()
    var entry := dir.get_next()
    while entry != "":
        if not entry.begins_with("."):
            var full_path := dir_path.path_join(entry)
            if dir.current_is_dir():
                if recursive:
                    count += register_tools_in(full_path, true)
            else:
                var script_path := full_path
                if script_path.ends_with(".gd.remap"):
                    script_path = script_path.trim_suffix(".remap")
                if script_path.ends_with(".gd"):
                    count += _try_register_script(script_path)
        entry = dir.get_next()
    dir.list_dir_end()
    return count

func _try_register_script(script_path: String) -> int:
    var script = load(script_path)
    if not (script is Script) or not script.can_instantiate():
        return 0
    for m in script.get_script_method_list():
        if m.get("name") == "_init":
            var req: int = m.get("args", []).size() - m.get("default_args", []).size()
            if req > 0:
                push_warning("[MCP Server] register_tools_in(): skipping '%s' (_init requires %d argument(s))." % [script_path, req])
                return 0
            break
    var inst = script.new()
    if inst == null:
        return 0
    var is_tool: bool = (inst.has_method("get_tool_name") or inst.has_method("GetToolName")) \
        and (inst.has_method("execute") or inst.has_method("Execute"))
    if is_tool:
        if inst is Node:
            add_child(inst)
        register_tool(inst)
        return 1
    var is_resource: bool = (inst.has_method("get_uri") or inst.has_method("GetUri")) \
        and (inst.has_method("read") or inst.has_method("Read"))
    if is_resource:
        if inst is Node:
            add_child(inst)
        register_resource(inst)
        return 1
    if inst is Node:
        inst.free()
    return 0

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

# --- Client input (2026-07-28 MRTR, bridged for older clients) ---

## Result a tool returns when it needs answers from the client before it can finish.
## input_requests maps your own keys to requests, e.g.
##     { "choice": { "method": "elicitation/create", "params": { "message": "...", "requestedSchema": {...} } } }
## (also "sampling/createMessage" and "roots/list"). The tool is called again with the
## answers: read them with get_input_response(args, key). `state` comes back on that call
## through get_request_state(args); clients cannot change it (it is signed). JSON turns
## its numbers into floats.
## Works for every client: 2026-07-28 clients get an InputRequiredResult and retry; older
## clients get elicitation/sampling/roots requests from the server. Only ask for what
## client_supports() allows. Inside a task the task waits in "input_required".
func input_required(input_requests: Dictionary, state: Dictionary = {}) -> Dictionary:
    var marker := { "resultType": "input_required", "inputRequests": input_requests }
    if not state.is_empty():
        marker[protocol_handler.STATE_KEY] = state
    return marker

## The client's answer for one input request key (e.g. { "action": "accept", "content": {...} }
## for elicitation), or null when it has not answered it.
func get_input_response(args: Dictionary, key: String) -> Variant:
    return get_input_responses(args).get(key)

## All answers of this call: { key: response }.
func get_input_responses(args: Dictionary) -> Dictionary:
    var meta = args.get("_meta", {})
    var responses = meta.get("input_responses", {}) if meta is Dictionary else {}
    return responses if responses is Dictionary else {}

## The state passed to input_required() in the previous round ({} on the first call).
func get_request_state(args: Dictionary) -> Dictionary:
    var meta = args.get("_meta", {})
    var state = meta.get("request_state", {}) if meta is Dictionary else {}
    return state if state is Dictionary else {}

## Whether the calling client declared a capability ("elicitation", "sampling", "roots")
## or an extension ID (e.g. "io.modelcontextprotocol/tasks").
func client_supports(args: Dictionary, capability: String) -> bool:
    var meta = args.get("_meta", {})
    var caps = meta.get("client_capabilities", {}) if meta is Dictionary else {}
    if not (caps is Dictionary):
        return false
    var extensions = caps.get("extensions", {})
    return caps.has(capability) or (extensions is Dictionary and extensions.has(capability))

## Waits for client answers in the middle of a tool call (same requests as input_required()).
## Use it inside tasks, which can wait as long as needed: the task shows "input_required"
## until the client answers. Returns { key: response } for the answered requests.
## Plain 2026-07-28 calls cannot wait; return input_required() from them instead.
func request_input(args: Dictionary, input_requests: Dictionary) -> Dictionary:
    return await protocol_handler.request_input(args, input_requests)

## Result a tool returns to fail with a JSON-RPC error instead of a tool error.
## Inside a 2026-07-28 task the task ends as "failed" with this error.
func protocol_error(code: int, message: String, data: Variant = null) -> Dictionary:
    var error := { "code": code, "message": message }
    if data != null:
        error["data"] = data
    return { protocol_handler.PROTOCOL_ERROR_KEY: error }

## False when the caller no longer waits for this tool call: a task was cancelled or
## a 2026-07-28 client closed the request's response stream. Long tools check it and stop.
func is_request_active(args: Dictionary) -> bool:
    var task_id := get_task_id(args)
    if task_id != "":
        return is_task_active(task_id)
    var meta = args.get("_meta", {})
    return protocol_handler.is_request_active(meta if meta is Dictionary else {})

## A context object for this tool call (logging, progress, input, task status).
func get_context(args: Dictionary) -> MCPCallContext:
    return MCPCallContextClass.new(self, args)

# --- Middleware & Call History ---

## Adds a middleware `func(ctx: MCPCallContext, next: Callable) -> Dictionary` around tool calls.
## The first added is the outermost. Call `await next.call()` to continue the chain.
func add_middleware(middleware: Callable) -> void:
    protocol_handler.add_middleware(middleware)

## Removes a previously added middleware.
func remove_middleware(middleware: Callable) -> void:
    protocol_handler.remove_middleware(middleware)

## Recent tool calls (oldest first, capped by call_history_size).
func get_call_history() -> Array:
    return protocol_handler.get_call_history()

## Clears the recorded call history.
func clear_call_history() -> void:
    protocol_handler.clear_call_history()

# --- Allowlisted node access ---

## Lets AI clients read (and, if writable, set) one property of a node through the
## list_exposed and set_exposed_property tools. Nothing is reachable unless exposed.
func expose_property(node: Node, property: String, writable: bool = true) -> void:
    exposure.expose_property(node, property, writable)

## Lets AI clients call one method of a node through call_exposed_method.
## Arguments are converted from JSON using the method's declared types.
func expose_method(node: Node, method: String, description: String = "") -> void:
    exposure.expose_method(node, method, description)

## Removes everything exposed on a node (freed nodes drop out on their own).
func unexpose_node(node: Node) -> void:
    exposure.unexpose_node(node)

# --- Agent Skills (io.modelcontextprotocol/skills) ---

## Serves the skill in a res:// folder (a SKILL.md with name and description in its YAML
## frontmatter, plus any supporting files) as skill://<prefix>/<name>/... resources.
## The folder name must equal the skill name. Returns the skill path, or "" on errors.
## Exported games: add "*.md" (and other skill file types) to the export include filter.
func register_skill_directory(res_dir: String, prefix: String = "") -> String:
    return skill_registry.add_directory(res_dir, prefix)

## Serves every direct subfolder of res_dir that holds a SKILL.md. Returns how many.
func register_skills_in(res_dir: String, prefix: String = "") -> int:
    return skill_registry.add_directories_in(res_dir, prefix)

## Serves a skill from memory: files maps "SKILL.md" and other relative paths to
## String or PackedByteArray contents. Returns the skill path, or "".
func register_skill(prefix: String, files: Dictionary) -> String:
    return skill_registry.add_files(prefix, files)

## Serves a skill whose files are built on every read: build() returns the same kind of
## Dictionary as register_skill(). Clients see resources: "dynamic" (no digests).
func register_dynamic_skill(prefix: String, build: Callable) -> String:
    return skill_registry.add_dynamic(prefix, build)

## Stops serving a skill ("<prefix>/<name>", as returned by the register functions).
func unregister_skill(skill_path: String) -> void:
    skill_registry.remove(skill_path)

# --- Game events (io.modelcontextprotocol/events) ---

## Declares an event type clients can subscribe to (events/list, events/poll, events/stream).
## payload_schema describes the data you emit; input_schema the subscription arguments.
## By default an argument that matches a payload field filters on it (e.g. { "owner": 0 });
## pass filter = func(arguments, data) -> bool for anything else.
func register_event(event_name: String, description: String, payload_schema: Dictionary, input_schema: Dictionary = {}, filter: Callable = Callable()) -> void:
    event_hub.register_event(event_name, description, payload_schema, input_schema, filter)

func unregister_event(event_name: String) -> void:
    event_hub.unregister_event(event_name)

## Records an occurrence and delivers it to push streams; pollers get it on their next poll.
## Keep data small (ids, names, positions); clients fetch details with tools.
func emit_event(event_name: String, data: Dictionary, event_id: String = "") -> void:
    event_hub.emit_event(event_name, data, event_id)

## Registers the poll_game_events tool, so clients without the events extension
## (most clients today) can read the same events.
func register_event_poll_tool() -> void:
    register_function("poll_game_events",
        "Reads game events. Without 'name' it lists the event types. With 'name', start with cursor null " +
        "(meaning: from now), then pass the returned cursor to get only newer events.",
        {
            "type": "object",
            "properties": {
                "name": { "type": "string", "description": "Event type, from the list this tool returns without a name." },
                "arguments": { "type": "object", "description": "Filters, e.g. { \"owner\": 0 }.", "default": {} },
                "cursor": { "type": ["string", "null"], "default": null },
                "max_events": { "type": "integer", "minimum": 1, "maximum": 200, "default": 50 }
            }
        },
        func(args: Dictionary) -> Dictionary:
            if not args.has("name"):
                var types = event_hub.manifests().map(func(m): return { "name": m.name, "description": m.description, "payloadSchema": m.payloadSchema })
                return { "content": [{ "type": "text", "text": JSON.stringify({ "eventTypes": types }) }] }
            var arguments = args.get("arguments", {})
            var problem = event_hub.validate_subscription(args["name"], arguments)
            if not problem.is_empty():
                return { "isError": true, "content": [{ "type": "text", "text": problem["message"] }] }
            var page = event_hub.poll(args["name"], arguments if arguments is Dictionary else {}, args.get("cursor"), null, args.get("max_events"))
            page.erase("nextPollMs")
            return { "content": [{ "type": "text", "text": JSON.stringify(page) }] },
        {},
        { "title": "Poll Game Events", "annotations": { "readOnlyHint": true, "openWorldHint": false } })

# --- Broadcast and Notifications ---

func _on_tools_changed() -> void:
    _broadcast({ "jsonrpc": "2.0", "method": "notifications/tools/list_changed" })
    protocol_handler.notify_listeners("toolsListChanged", "notifications/tools/list_changed")

func _on_resources_changed() -> void:
    _broadcast({ "jsonrpc": "2.0", "method": "notifications/resources/list_changed" })
    protocol_handler.notify_listeners("resourcesListChanged", "notifications/resources/list_changed")

## Tells clients the prompt list changed (notifications/prompts/list_changed).
func notify_prompts_list_changed() -> void:
    _broadcast({ "jsonrpc": "2.0", "method": "notifications/prompts/list_changed" })
    protocol_handler.notify_listeners("promptsListChanged", "notifications/prompts/list_changed")

## Registers a custom MCPResource script object in the registry.
## options: optional "owner" (Node).
func register_resource(resource: Object, options: Dictionary = {}) -> void:
    resource_registry.register_resource(resource, options)

## Unregisters an MCPResource object
func unregister_resource(resource: Object) -> void:
    resource_registry.unregister_resource(resource)

## Unregisters a resource by its URI
func unregister_resource_uri(uri: String) -> void:
    resource_registry.unregister_uri(uri)

## Registers a resource dynamically using an inline read callback lambda.
## options: optional "title" (String), "icons" (Array, see make_icon()) and "owner" (Node).
func register_dynamic_resource(uri: String, name: String, mime_type: String, desc: String, read_callback: Callable, options: Dictionary = {}) -> void:
    resource_registry.register_dynamic_resource(uri, name, mime_type, desc, read_callback, options)

## Registers an MCP App HTML resource (MIME type `text/html;profile=mcp-app`) and returns
## the tool `_meta` dictionary (`{ "ui": { "resourceUri": uri } }`).
## `html` may be a String or a Callable returning one. You can also pass `"app": uri` in
## `register_function` / `register_method` options.
func register_app(uri: String, app_name: String, html: Variant, description: String = "", options: Dictionary = {}) -> Dictionary:
    var reader: Callable
    if html is Callable:
        reader = html
    else:
        var html_text := str(html)
        reader = func(): return html_text
    register_dynamic_resource(uri, app_name, "text/html;profile=mcp-app", description, reader, options)
    return { "ui": { "resourceUri": uri } }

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
var _pending_updates: Dictionary = {}    # "session|uri" or "listener|uri" -> [session_id or listener key, uri]

## Tells subscribed clients that a resource changed (notifications/resources/updated):
## legacy sessions that called resources/subscribe and 2026-07-28 subscriptions/listen
## streams with the URI in resourceSubscriptions.
## Safe to call every frame: updates are rate-limited per URI and subscriber, and the
## last change is always delivered.
func notify_resource_updated(uri: String) -> void:
    for session_id in protocol_handler.subscribers(uri):
        _pending_updates[session_id + "|" + uri] = [session_id, uri]
    for listener_key in protocol_handler.listener_keys_for("resource", uri):
        _pending_updates["~listen%d|%s" % [listener_key, uri]] = [listener_key, uri]
    _flush_resource_updates(Time.get_ticks_msec())

func _flush_resource_updates(now: int) -> void:
    if _pending_updates.is_empty():
        return
    for key in _pending_updates.keys():
        if now - _last_update_ms.get(key, -RESOURCE_UPDATE_INTERVAL_MS) < RESOURCE_UPDATE_INTERVAL_MS:
            continue
        var pair = _pending_updates[key]
        _pending_updates.erase(key)
        _last_update_ms[key] = now
        if pair[0] is int:
            protocol_handler.send_to_listener(pair[0], "notifications/resources/updated", { "uri": pair[1] })
        elif active_transport and protocol_handler.subscriptions.get(pair[0], {}).has(pair[1]):
            active_transport.send_to_client(pair[0], {
                "jsonrpc": "2.0",
                "method": "notifications/resources/updated",
                "params": { "uri": pair[1] }
            })

func _broadcast(message: Dictionary) -> void:
    if active_transport:
        active_transport.broadcast(message)

# --- Conformance and Utility APIs ---

## Sends a log message notification ("debug" ... "emergency").
## Pass the tool's args to log for that call only: legacy clients get it if their
## logging/setLevel allows it; 2026-07-28 clients get it on the call's response stream
## if the request asked for logs (_meta logLevel). Without args it goes to every
## initialized legacy session whose level allows it.
func send_log_message(level: String, data: Variant, logger: String = "", args: Dictionary = {}) -> void:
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
    var meta = args.get("_meta")
    if meta is Dictionary and not meta.is_empty():
        protocol_handler.send_scoped_log(meta, level, msg)
        return
    if active_transport == null:
        return
    for session_id in protocol_handler.initialized_sessions():
        if protocol_handler.should_log(session_id, level):
            active_transport.send_to_client(session_id, msg)

## Sends a progress notification for the request that sent this progressToken
## (args._meta.progressToken). 2026-07-28 requests get it on their response stream;
## otherwise it goes to all legacy sessions.
func send_progress(progress_token: Variant, progress: float, total: float, message: String = "") -> void:
    var params = {
        "progressToken": progress_token,
        "progress": progress,
        "total": total
    }
    if message != "":
        params["message"] = message
    var msg = { "jsonrpc": "2.0", "method": "notifications/progress", "params": params }
    if protocol_handler.send_progress_to_request(progress_token, msg):
        return
    _broadcast(msg)

## Sends a request message to a legacy client session and awaits the response.
## 2026-07-28 requests have no session (the result then has an "error" at once);
## tools should use input_required() or request_input(), which work for both.
## On timeout the result has an "error" with code ErrorCode.REQUEST_TIMEOUT and the
## client is told to cancel; if the session ends first, ErrorCode.CONNECTION_CLOSED.
func send_client_request(session_id: String, method: String, params: Dictionary, timeout_sec: float = 60.0) -> Dictionary:
    var result = await protocol_handler.send_request(session_id, method, params, timeout_sec)
    return result
