extends RefCounted

## PROTOTYPE: Exposes registered MCP tools to the browser through WebMCP
## (`document.modelContext` / `navigator.modelContext`).
## Only works in Web exports. Tools only; resources have no WebMCP equivalent.
## Calls reuse MCPProtocolHandler, so behaviour matches the SSE/WS transports.

const SESSION_ID := "webmcp"

# JS glue. Keeps pending Promise resolvers in a table so GDScript only needs
# to pass plain strings across the bridge.
const _JS_GLUE := """
(function () {
    var g = window.__godotWebMCP = window.__godotWebMCP || {};
    g.pending = {};
    g.nextId = 1;
    g.registered = [];
    g.call = null;
    g.context = function () {
        if (document.modelContext) return document.modelContext;
        if (navigator.modelContext) return navigator.modelContext;
        return null;
    };
    g.available = function () {
        var c = g.context();
        return !!(c && typeof c.registerTool === 'function');
    };
    g.resolve = function (id, text) {
        var p = g.pending[id];
        if (!p) return;
        delete g.pending[id];
        try { p(JSON.parse(text)); }
        catch (e) { p({ isError: true, content: [{ type: 'text', text: String(e) }] }); }
    };
    g.clear = function () {
        var c = g.context();
        if (c && typeof c.unregisterTool === 'function') {
            g.registered.forEach(function (n) { try { c.unregisterTool(n); } catch (e) {} });
        }
        g.registered = [];
    };
    g.register = function (name, description, schemaText) {
        var c = g.context();
        if (!c) return false;
        var schema = JSON.parse(schemaText);
        c.registerTool({
            name: name,
            description: description,
            inputSchema: schema,
            execute: function (args) {
                return new Promise(function (resolve) {
                    var id = g.nextId++;
                    g.pending[id] = resolve;
                    g.call(name, JSON.stringify(args || {}), id);
                });
            }
        });
        g.registered.push(name);
        return true;
    };
})();
"""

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
    JavaScriptBridge.eval(_JS_GLUE, true)
    var glue = JavaScriptBridge.get_interface("__godotWebMCP")
    if glue == null or not glue.available():
        push_warning("[MCP WebMCP] No modelContext found in this browser/frame.")
        return false

    _js_call_cb = JavaScriptBridge.create_callback(_on_js_call)
    glue.call = _js_call_cb

    # Complete the handshake once for our internal session.
    await _protocol_handler.process_message(SESSION_ID, JSON.stringify({
        "jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {}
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


## Re-registers every tool. Simple and robust for a prototype.
func sync_tools() -> void:
    if not _active:
        return
    var glue = JavaScriptBridge.get_interface("__godotWebMCP")
    glue.clear()
    for manifest: Dictionary in _tool_registry.cached_manifests:
        var schema = manifest.get("inputSchema", {})
        if not (schema is Dictionary) or schema.is_empty():
            schema = {"type": "object", "properties": {}}
        glue.register(
            manifest.get("name", ""),
            manifest.get("description", ""),
            JSON.stringify(schema)
        )


# JS -> Godot. args = [tool_name, args_json, call_id]
func _on_js_call(args: Array) -> void:
    var tool_name := str(args[0])
    var args_json := str(args[1])
    var call_id = args[2]

    var parsed = JSON.parse_string(args_json)
    var arguments: Dictionary = parsed if parsed is Dictionary else {}

    # Honor the frame-lifecycle rule: never mutate nodes inside the JS callback.
    var tree := Engine.get_main_loop() as SceneTree
    await tree.process_frame

    var request := JSON.stringify({
        "jsonrpc": "2.0",
        "id": call_id,
        "method": "tools/call",
        "params": {"name": tool_name, "arguments": arguments},
    })
    var response_text: String = await _protocol_handler.process_message(SESSION_ID, request)
    var response = JSON.parse_string(response_text)

    var result: Dictionary
    if response is Dictionary and response.has("result"):
        result = response["result"]
    elif response is Dictionary and response.has("error"):
        result = {"isError": true, "content": [{"type": "text", "text": str(response["error"].get("message", "Error"))}]}
    else:
        result = {"isError": true, "content": [{"type": "text", "text": "Empty response"}]}

    var glue = JavaScriptBridge.get_interface("__godotWebMCP")
    glue.resolve(call_id, JSON.stringify(result))
