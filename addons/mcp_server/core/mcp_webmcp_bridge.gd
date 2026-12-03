extends RefCounted

## Exposes registered MCP tools to the browser through WebMCP (document.modelContext,
## https://webmachinelearning.github.io/webmcp/). Only works in Web exports.
## - Tools only: WebMCP has no resources, prompts, tasks or input requests. Tools that
##   require tasks are left out; tools that ask for input get a tool error.
## - Calls go through MCPProtocolHandler (one internal session), so they behave like calls
##   over SSE or WebSocket, including the Execution Rule (they run on the next frame).
## - Tools are synced incrementally: only added, changed or removed tools are (un)registered.
##   A registration is removed by aborting its AbortSignal, as the spec defines.
## The pure helpers (to_webmcp_tool, to_js_result) are tested headless; the JS glue is
## tested in Node with a mock modelContext (tests/webmcp_test.mjs).

const SESSION_ID := "webmcp"

# JS glue. GDScript only passes plain strings across the bridge.
const JS_GLUE := """
(function () {
    var g = window.__godotWebMCP = window.__godotWebMCP || {};
    g.pending = {};           // call id -> { resolve, reject }
    g.nextId = 1;
    g.registered = {};        // tool name -> { json, controller }
    g.call = null;            // set by Godot: function (name, argsJson, id)
    g.context = function () {
        if (typeof document !== 'undefined' && document.modelContext) return document.modelContext;
        if (typeof navigator !== 'undefined' && navigator.modelContext) return navigator.modelContext;
        return null;
    };
    g.available = function () {
        var c = g.context();
        return !!(c && typeof c.registerTool === 'function');
    };
    g.resolve = function (id, resultJson) {
        var p = g.pending[id];
        if (!p) return;       // cancelled meanwhile
        delete g.pending[id];
        p.resolve(JSON.parse(resultJson));
    };
    g.reject = function (id, message) {
        var p = g.pending[id];
        if (!p) return;
        delete g.pending[id];
        p.reject(new Error(message));
    };
    g.unregister = function (name) {
        var entry = g.registered[name];
        if (!entry) return;
        delete g.registered[name];
        if (entry.controller) entry.controller.abort();
        var c = g.context();
        // Early implementations had unregisterTool() instead of the abort signal.
        if (c && typeof c.unregisterTool === 'function') {
            try { c.unregisterTool(name); } catch (e) {}
        }
    };
    g.register = function (tool, json) {
        var c = g.context();
        var controller = typeof AbortController === 'function' ? new AbortController() : null;
        g.registered[tool.name] = { json: json, controller: controller };
        var definition = {
            name: tool.name,
            description: tool.description,
            inputSchema: tool.inputSchema,
            execute: function (input, options) {
                return new Promise(function (resolve, reject) {
                    var id = g.nextId++;
                    g.pending[id] = { resolve: resolve, reject: reject };
                    if (options && options.signal) {
                        options.signal.addEventListener('abort', function () {
                            if (g.pending[id]) {
                                delete g.pending[id];
                                reject(options.signal.reason || new Error('Cancelled'));
                            }
                        });
                    }
                    g.call(tool.name, JSON.stringify(input || {}), id);
                });
            }
        };
        if (tool.title) definition.title = tool.title;
        if (tool.outputSchema) definition.outputSchema = tool.outputSchema;
        if (tool.annotations) definition.annotations = tool.annotations;
        var result;
        try {
            result = c.registerTool(definition, controller ? { signal: controller.signal } : undefined);
        } catch (e) {
            result = Promise.reject(e);
        }
        return Promise.resolve(result).catch(function (e) {
            if (g.registered[tool.name] && g.registered[tool.name].controller === controller) {
                delete g.registered[tool.name];
            }
            console.warn('[MCP WebMCP] Could not register ' + tool.name + ': ' + e);
        });
    };
    // Makes the registered tools match the given list (JSON array of tool definitions).
    g.sync = function (toolsJson) {
        if (!g.available()) return 0;
        var tools = JSON.parse(toolsJson);
        var wanted = {};
        var work = [];
        tools.forEach(function (tool) {
            var json = JSON.stringify(tool);
            wanted[tool.name] = true;
            var entry = g.registered[tool.name];
            if (entry && entry.json === json) return;
            if (entry) g.unregister(tool.name);
            work.push(g.register(tool, json));
        });
        Object.keys(g.registered).forEach(function (name) {
            if (!wanted[name]) g.unregister(name);
        });
        var c = g.context();
        if (work.length && typeof c.waitForToolsUntil === 'function') {
            c.waitForToolsUntil(Promise.all(work));
        }
        return work.length;
    };
    g.clear = function () {
        Object.keys(g.registered).forEach(g.unregister);
    };
})();
"""

## Annotation mapping from MCP hints to WebMCP hints.
const ANNOTATION_MAP := { "readOnlyHint": "readOnlyHint", "destructiveHint": "consequentialHint" }

var _tool_registry: RefCounted
var _protocol_handler: RefCounted
var _js_call_cb: JavaScriptObject  # Must stay referenced or JS calls are dropped.
var _active := false


func _init(p_tool_registry: RefCounted, p_protocol_handler: RefCounted) -> void:
    _tool_registry = p_tool_registry
    _protocol_handler = p_protocol_handler


## Returns true if WebMCP is available and tools were registered.
func start() -> bool:
    if not OS.has_feature("web"):
        push_warning("[MCP WebMCP] Not a Web export; bridge disabled.")
        return false
    JavaScriptBridge.eval(JS_GLUE, true)
    var glue = JavaScriptBridge.get_interface("__godotWebMCP")
    if glue == null or not glue.available():
        push_warning("[MCP WebMCP] No document.modelContext in this browser/frame (WebMCP not enabled?).")
        return false

    _js_call_cb = JavaScriptBridge.create_callback(_on_js_call)
    glue.call = _js_call_cb

    # Complete the handshake once for our internal session.
    await _protocol_handler.process_message(SESSION_ID, JSON.stringify({
        "jsonrpc": "2.0", "id": 0, "method": "initialize",
        "params": { "protocolVersion": _protocol_handler.LATEST_PROTOCOL_VERSION, "capabilities": {},
            "clientInfo": { "name": "webmcp-bridge", "version": "1" } }
    }))
    await _protocol_handler.process_message(SESSION_ID, JSON.stringify({
        "jsonrpc": "2.0", "method": "notifications/initialized"
    }))

    _tool_registry.tools_changed.connect(sync_tools)
    _active = true
    sync_tools()
    return true


func stop() -> void:
    if not _active:
        return
    _active = false
    if _tool_registry.tools_changed.is_connected(sync_tools):
        _tool_registry.tools_changed.disconnect(sync_tools)
    var glue = JavaScriptBridge.get_interface("__godotWebMCP")
    if glue != null:
        glue.clear()


## Pushes the current tool list to the browser; the glue only touches what changed.
func sync_tools() -> void:
    if not _active:
        return
    var tools: Array = []
    for manifest: Dictionary in _tool_registry.cached_manifests:
        var tool := to_webmcp_tool(manifest)
        if not tool.is_empty():
            tools.append(tool)
    JavaScriptBridge.get_interface("__godotWebMCP").sync(JSON.stringify(tools))


## WebMCP tool definition for an MCP tool manifest, or {} when the tool cannot be offered
## (it requires tasks).
static func to_webmcp_tool(manifest: Dictionary) -> Dictionary:
    var execution = manifest.get("execution", {})
    if execution is Dictionary and execution.get("taskSupport") == "required":
        return {}
    var tool_name := str(manifest.get("name", ""))
    var description := str(manifest.get("description", "")).strip_edges()
    var schema = manifest.get("inputSchema", {})
    var tool := {
        "name": tool_name,
        "description": description if description != "" else tool_name,  # must not be empty
        "inputSchema": schema if schema is Dictionary and not schema.is_empty() else { "type": "object", "properties": {} },
    }
    if str(manifest.get("title", "")) != "":
        tool["title"] = manifest["title"]
    var output_schema = manifest.get("outputSchema")
    if output_schema is Dictionary and not output_schema.is_empty():
        tool["outputSchema"] = output_schema
    var annotations = manifest.get("annotations", {})
    if annotations is Dictionary:
        var mapped := {}
        for key in ANNOTATION_MAP:
            if annotations.get(key) is bool:
                mapped[ANNOTATION_MAP[key]] = annotations[key]
        if not mapped.is_empty():
            tool["annotations"] = mapped
    return tool


## What the JS execute() promise gets for a tools/call response:
## { "resolve": value } or { "reject": message }.
## Tools with an outputSchema resolve with their structuredContent (WebMCP checks it against
## the schema); others resolve with the whole CallToolResult, so the agent sees isError text.
static func to_js_result(response: Variant, has_output_schema: bool) -> Dictionary:
    if not (response is Dictionary):
        return { "reject": "Empty response" }
    if response.has("error"):
        var error = response["error"]
        return { "reject": str(error.get("message", "Error")) if error is Dictionary else "Error" }
    var result = response.get("result")
    if not (result is Dictionary):
        return { "reject": "Invalid tool result" }
    if has_output_schema:
        if result.get("isError", false) == true or not (result.get("structuredContent") is Dictionary):
            return { "reject": _first_text(result) if _first_text(result) != "" else "Tool failed" }
        return { "resolve": result["structuredContent"] }
    return { "resolve": result }


static func _first_text(result: Dictionary) -> String:
    for item in result.get("content", []):
        if item is Dictionary and item.get("type") == "text":
            return str(item.get("text", ""))
    return ""


# JS -> Godot. args = [tool_name, args_json, call_id]
func _on_js_call(args: Array) -> void:
    var tool_name := str(args[0])
    var call_id = args[2]
    var parsed = JSON.parse_string(str(args[1]))
    var arguments: Dictionary = parsed if parsed is Dictionary else {}

    # Honor the frame-lifecycle rule: never mutate nodes inside the JS callback.
    var tree := Engine.get_main_loop() as SceneTree
    await tree.process_frame

    var request := JSON.stringify({
        "jsonrpc": "2.0",
        "id": "webmcp-%s" % str(call_id),
        "method": "tools/call",
        "params": { "name": tool_name, "arguments": arguments },
    })
    var response_text: String = await _protocol_handler.process_message(SESSION_ID, request)
    var has_output_schema := false
    for manifest in _tool_registry.cached_manifests:
        if manifest.get("name") == tool_name:
            has_output_schema = manifest.has("outputSchema")
            break
    var outcome := to_js_result(JSON.parse_string(response_text) if response_text != "" else null, has_output_schema)

    var glue = JavaScriptBridge.get_interface("__godotWebMCP")
    if outcome.has("resolve"):
        glue.resolve(call_id, JSON.stringify(outcome["resolve"]))
    else:
        glue.reject(call_id, outcome["reject"])
