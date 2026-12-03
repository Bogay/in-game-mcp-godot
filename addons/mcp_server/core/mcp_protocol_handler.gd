extends RefCounted

signal tool_called(tool_name: String, arguments: Dictionary, response: Dictionary)
signal request_sent(session_id: String, payload: Dictionary)

## Protocol revisions this server can speak, newest first.
const SUPPORTED_PROTOCOL_VERSIONS: PackedStringArray = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
const LATEST_PROTOCOL_VERSION := "2025-11-25"
## First revision that removed JSON-RPC batching.
const NO_BATCHING_SINCE := "2025-06-18"
## First revision with tasks (experimental).
const TASKS_SINCE := "2025-11-25"
## _meta key that links a message to its task.
const RELATED_TASK_META_KEY := "io.modelcontextprotocol/related-task"

const MCPTaskStore = preload("res://addons/mcp_server/core/mcp_task_store.gd")
const ErrorCode = preload("res://addons/mcp_server/core/mcp_error_codes.gd")

# Handshake states: 0 = Uninitialized, 1 = Initializing, 2 = Initialized
var handshake_states: Dictionary = {}

## Negotiated protocol version per session: session_id -> String
var session_versions: Dictionary = {}

var tool_registry: RefCounted
var resource_registry: RefCounted
var conformance_mode: bool = false

## Optional text sent in the initialize result to tell the model how to use this server.
var instructions: String = ""

## RFC 5424 levels, lowest first (logging/setLevel).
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

## Tasks created by task-augmented tools/call requests.
var task_store = MCPTaskStore.new()

# Simple Promise helper class for coroutine awaiting
class Promise extends RefCounted:
    signal completed(result: Dictionary)
    func resolve(result: Dictionary) -> void:
        completed.emit(result)

func _init(p_tool_registry: RefCounted, p_resource_registry: RefCounted) -> void:
    tool_registry = p_tool_registry
    resource_registry = p_resource_registry
    task_store.status_changed.connect(_on_task_status_changed)

## notifications/tasks/status is optional; we send it so clients need not poll.
func _on_task_status_changed(session_id: String, task: Dictionary) -> void:
    request_sent.emit(session_id, {
        "jsonrpc": "2.0",
        "method": "notifications/tasks/status",
        "params": task
    })

func session_supports_tasks(session_id: String) -> bool:
    return get_session_version(session_id) >= TASKS_SINCE

static func is_supported_version(version: String) -> bool:
    return SUPPORTED_PROTOCOL_VERSIONS.has(version)

## Returns the requested version if supported, otherwise the latest one we support.
## The client decides whether it can continue with our answer.
static func negotiate_version(requested: Variant) -> String:
    if requested is String and is_supported_version(requested):
        return requested
    return LATEST_PROTOCOL_VERSION

## Negotiated version of a session, or "" before initialize.
func get_session_version(session_id: String) -> String:
    return session_versions.get(session_id, "")

## Forgets all per-session state (handshake, version).
func close_session(session_id: String) -> void:
    task_store.drop_session(session_id)
    handshake_states.erase(session_id)
    session_versions.erase(session_id)
    session_log_levels.erase(session_id)
    subscriptions.erase(session_id)
    for req_id in pending_requests.keys():
        if pending_requests[req_id]["session_id"] == session_id:
            _fail_request(req_id, ErrorCode.CONNECTION_CLOSED, "Session closed")

func reset_sessions() -> void:
    task_store.clear()
    handshake_states.clear()
    session_versions.clear()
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

## Sends a request from server to a specific client session and awaits the response.
## Returns the client's JSON-RPC response, or one with an "error" when it times out
## (then the client gets notifications/cancelled) or the session ends.
func send_request(session_id: String, method: String, params: Dictionary, timeout_sec: float = DEFAULT_REQUEST_TIMEOUT_SEC) -> Dictionary:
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

func process_message(session_id: String, text: String) -> String:
    var json = JSON.new()
    var err = json.parse(text)
    if err != OK:
        var err_dict = _make_error_dict(null, ErrorCode.PARSE_ERROR, "Parse error: " + json.get_error_message())
        return JSON.stringify(err_dict)
        
    var data = json.get_data()
    if data is Array:
        # Batching was removed in 2025-06-18; older sessions may still use it.
        var version = get_session_version(session_id)
        if version != "" and version >= NO_BATCHING_SINCE:
            return JSON.stringify(_make_error_dict(null, ErrorCode.INVALID_REQUEST, "Invalid Request: JSON-RPC batching is not supported in protocol version %s" % version))
        # Batch Request processing
        var responses: Array = []
        for item in data:
            if item is Dictionary:
                var resp = await _process_single_message(session_id, item)
                if resp != null:
                    responses.append(resp)
        if not responses.is_empty():
            return JSON.stringify(responses)
    elif data is Dictionary:
        # Single Request/Notification/Response processing
        var resp = await _process_single_message(session_id, data)
        if resp != null:
            return JSON.stringify(resp)
            
    return ""

func _process_single_message(session_id: String, message: Dictionary) -> Variant:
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
        
    # Determine current handshake state
    var current_state = handshake_states.get(session_id, 0)
        
    # Enforce initialization handshake
    if method != "initialize" and method != "notifications/initialized":
        if current_state != 2:
            if has_id:
                return _make_error_dict(id, ErrorCode.SERVER_NOT_INITIALIZED, "Server is not initialized. Complete initialization handshake first.")
            else:
                return null
    
    match method:
        "initialize":
            if not has_id:
                return null
            
            handshake_states[session_id] = 1
            var init_params = message.get("params")
            if not (init_params is Dictionary):
                init_params = {}
            var protocol_version = negotiate_version(init_params.get("protocolVersion"))
            session_versions[session_id] = protocol_version
                    
            var capabilities = {
                "tools": {
                    "listChanged": true
                },
                "resources": {
                    "subscribe": true,
                    "listChanged": true
                }
            }
            if protocol_version >= TASKS_SINCE:
                capabilities["tasks"] = {
                    "list": {},
                    "cancel": {},
                    "requests": { "tools": { "call": {} } }
                }
            # Advertise additional capabilities in conformance mode to pass all checks
            if conformance_mode:
                capabilities["prompts"] = {
                    "listChanged": true
                }
                capabilities["logging"] = {}
                
            var init_result = {
                "protocolVersion": protocol_version,
                "capabilities": capabilities,
                "serverInfo": {
                    "name": "godot-in-game-mcp-server",
                    "version": "1.0.0"
                }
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
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": {}
            }
        "logging/setLevel":
            if not has_id:
                return null
            var log_params = message.get("params")
            var level = log_params.get("level") if log_params is Dictionary else null
            if not (level is String) or not LOG_LEVELS.has(level):
                return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Invalid params: level must be one of %s" % ", ".join(LOG_LEVELS))
            session_log_levels[session_id] = level
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": {}
            }
        "completion/complete":
            if not has_id:
                return null
            var comp_params = message.get("params")
            if not (comp_params is Dictionary):
                comp_params = {}
            var ref = comp_params.get("ref")
            var argument = comp_params.get("argument")
            if not (ref is Dictionary) or not (argument is Dictionary):
                return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Invalid params: ref and argument are required")
            var completion: Dictionary
            if ref.get("type") == "ref/resource":
                completion = await resource_registry.complete_template_argument(
                    str(ref.get("uri", "")), str(argument.get("name", "")), str(argument.get("value", "")))
            elif conformance_mode:
                completion = { "values": ["completedValue1", "completedValue2"] }
            else:
                # No prompts are registered outside conformance mode.
                completion = resource_registry.make_completion([])
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": { "completion": completion }
            }
        "tools/list":
            if not has_id:
                return null
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": {
                    "tools": tool_registry.cached_manifests
                }
            }
        "tools/call":
            if not has_id:
                return null
            var params = message.get("params")
            if not (params is Dictionary):
                params = {}
            var tool_name = params.get("name", "")
            if not (tool_name is String):
                tool_name = ""
            
            if tool_name == "":
                return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Invalid params: Missing tool name")
                
            if not tool_registry.available_tools.has(tool_name):
                return _make_error_dict(id, ErrorCode.INVALID_PARAMS, "Unknown tool: %s" % tool_name)
                
            # Merge _meta and session_id into arguments under special key so tools can access context
            var meta = {}
            var raw_meta = params.get("_meta")
            if raw_meta is Dictionary:
                meta = raw_meta.duplicate()
            meta["session_id"] = session_id
            
            var arguments = {}
            var raw_args = params.get("arguments")
            if raw_args is Dictionary:
                arguments = raw_args.duplicate()
            arguments["_meta"] = meta
            
            var tool = tool_registry.available_tools[tool_name]
            
            # Task-augmented call (2025-11-25): answer now, run the tool in the background.
            var task_params = params.get("task")
            var wants_task = task_params is Dictionary and session_supports_tasks(session_id)
            var task_support = tool_registry.get_task_support(tool)
            if wants_task and task_support == "forbidden":
                return _make_error_dict(id, ErrorCode.METHOD_NOT_FOUND, "Tool '%s' does not support task-augmented execution" % tool_name)
            if not wants_task and task_support == "required":
                return _make_error_dict(id, ErrorCode.METHOD_NOT_FOUND, "Tool '%s' requires task-augmented execution (taskSupport: 'required')" % tool_name)
            if wants_task:
                var record = task_store.create(session_id, tool_name, tool, task_params.get("ttl"))
                meta[RELATED_TASK_META_KEY] = { "taskId": record.task_id }
                _run_task(record, tool, tool_name, arguments)
                return {
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": { "task": task_store.to_dict(record) }
                }
            
            var execution_result = await tool_registry.execute_duck_tool(tool, arguments)
            
            if not (execution_result is Dictionary):
                execution_result = {
                    "isError": true,
                    "content": [{"type": "text", "text": "Tool did not return a valid dictionary response"}]
                }
            else:
                execution_result = tool_registry.finalize_tool_result(tool, execution_result)
            
            tool_called.emit(tool_name, arguments, execution_result)
                
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": execution_result
            }
        "tasks/get", "tasks/result", "tasks/list", "tasks/cancel":
            if not has_id:
                return null
            if not session_supports_tasks(session_id):
                return _make_error_dict(id, ErrorCode.METHOD_NOT_FOUND, "Method not found: %s (tasks need protocol version %s)" % [method, TASKS_SINCE])
            return await _handle_task_method(session_id, id, method, message.get("params"))
        "resources/list":
            if not has_id:
                return null
            var res_list = []
            if conformance_mode:
                res_list = [
                    {
                        "uri": "test://static-text",
                        "name": "Static Text Resource",
                        "mimeType": "text/plain"
                    },
                    {
                        "uri": "test://static-binary",
                        "name": "Static Binary Resource",
                        "mimeType": "application/octet-stream"
                    },
                    {
                        "uri": "test://watched-resource",
                        "name": "Watched Resource",
                        "mimeType": "text/plain"
                    }
                ]
            
            for manifest in resource_registry.cached_manifests:
                res_list.append(manifest)
                
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": {
                    "resources": res_list
                }
            }
        "resources/read":
            if not has_id:
                return null
            var params = message.get("params")
            if not (params is Dictionary):
                params = {}
            var uri = params.get("uri", "")
            if not (uri is String):
                uri = ""
            var contents = []
            
            if conformance_mode:
                if uri == "test://static-text":
                    contents = [{
                        "uri": "test://static-text",
                        "mimeType": "text/plain",
                        "text": "This is static text resource content."
                    }]
                elif uri == "test://static-binary":
                    contents = [{
                        "uri": "test://static-binary",
                        "mimeType": "application/octet-stream",
                        "blob": "YmluYXJ5IGRhdGE=" # "binary data" base64
                    }]
                elif uri.begins_with("test://template/"):
                    # Extract template parameter (e.g. test://template/123/data)
                    var param = "data"
                    var parts = uri.split("/")
                    if parts.size() >= 4:
                        param = parts[3]
                    contents = [{
                        "uri": uri,
                        "mimeType": "text/plain",
                        "text": "Template content for parameter " + param
                    }]
            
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
                var mime_type = resource_registry._get_duck_mime_type(res)
                var content_entry = {
                    "uri": uri,
                    "mimeType": mime_type
                }
                if raw_content.has("text"):
                    content_entry["text"] = raw_content["text"]
                elif raw_content.has("blob"):
                    content_entry["blob"] = raw_content["blob"]
                contents = [content_entry]
            
            if contents.is_empty():
                return _make_error_dict(id, ErrorCode.RESOURCE_NOT_FOUND, "Resource not found: %s" % uri)
                
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": {
                    "contents": contents
                }
            }
        "resources/templates/list":
            if not has_id:
                return null
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": { "resourceTemplates": resource_registry.cached_template_manifests }
            }
        "resources/subscribe", "resources/unsubscribe":
            if not has_id:
                return null
            var sub_params = message.get("params")
            var sub_uri = sub_params.get("uri") if sub_params is Dictionary else null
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
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": {}
            }
        "prompts/list":
            if not has_id:
                return null
            var prompt_list = []
            if conformance_mode:
                prompt_list = [
                    {
                        "name": "test_simple_prompt",
                        "description": "Simple test prompt"
                    },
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
                        "arguments": [
                            { "name": "resourceUri", "description": "Resource URI", "required": true }
                        ]
                    },
                    {
                        "name": "test_prompt_with_image",
                        "description": "Prompt with image"
                    }
                ]
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": {
                    "prompts": prompt_list
                }
            }
        "prompts/get":
            if not has_id:
                return null
            var params = message.get("params")
            if not (params is Dictionary):
                params = {}
            var prompt_name = params.get("name", "")
            if not (prompt_name is String):
                prompt_name = ""
            var args = params.get("arguments")
            if not (args is Dictionary):
                args = {}
            var prompt_messages = []
            
            if conformance_mode:
                if prompt_name == "test_simple_prompt":
                    prompt_messages = [{
                        "role": "user",
                        "content": { "type": "text", "text": "This is a simple prompt" }
                    }]
                elif prompt_name == "test_prompt_with_arguments":
                    prompt_messages = [{
                        "role": "user",
                        "content": {
                            "type": "text",
                            "text": "Arguments: " + str(args.get("arg1", "")) + " and " + str(args.get("arg2", ""))
                        }
                    }]
                elif prompt_name == "test_prompt_with_embedded_resource":
                    prompt_messages = [{
                        "role": "user",
                        "content": {
                            "type": "resource",
                            "resource": {
                                "uri": "test://example-resource",
                                "mimeType": "text/plain",
                                "text": "Resource content"
                            }
                        }
                    }]
                elif prompt_name == "test_prompt_with_image":
                    prompt_messages = [{
                        "role": "user",
                        "content": {
                            "type": "image",
                            "data": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
                            "mimeType": "image/png"
                        }
                    }]
                    
            return {
                "jsonrpc": "2.0",
                "id": id,
                "result": {
                    "messages": prompt_messages
                }
            }
        _:
            if has_id:
                return _make_error_dict(id, ErrorCode.METHOD_NOT_FOUND, "Method not found: %s" % method)
            return null

## Runs a task's tool call to completion. Not awaited by the caller.
func _run_task(record, tool: Object, tool_name: String, arguments: Dictionary) -> void:
    var result = await tool_registry.execute_duck_tool(tool, arguments)
    if not (result is Dictionary):
        result = MCPTaskStore._error_result("Tool did not return a valid dictionary response")
    else:
        result = tool_registry.finalize_tool_result(tool, result)
    tool_called.emit(tool_name, arguments, result)
    if result.get("isError", false) == true:
        task_store.set_status(record, MCPTaskStore.STATUS_FAILED, _first_text(result), result)
    else:
        task_store.set_status(record, MCPTaskStore.STATUS_COMPLETED, "", result)

func _handle_task_method(session_id: String, id: Variant, method: String, params: Variant) -> Dictionary:
    if not (params is Dictionary):
        params = {}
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
