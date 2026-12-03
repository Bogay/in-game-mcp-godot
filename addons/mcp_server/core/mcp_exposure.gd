extends RefCounted

## Allowlist of node properties and methods that AI clients may read, write or call.
## Nothing is reachable unless game code exposes it:
##     MCPServer.expose_property($Player, "speed")            # read and write
##     MCPServer.expose_property($Player, "health", false)    # read only
##     MCPServer.expose_method($Spawner, "spawn_wave", "Starts the next enemy wave.")
## The first call registers the tools list_exposed, set_exposed_property and
## call_exposed_method. Freed nodes drop out on their own.

const MCPVariant = preload("res://addons/mcp_server/core/mcp_variant.gd")

## Most nodes list_exposed returns at once.
const MAX_LISTED_NODES := 50

var _tool_registry: RefCounted
## instance_id -> { "node": WeakRef, "properties": { name: writable }, "methods": { name: description } }
var _entries: Dictionary = {}
var _property_tools := false
var _method_tool := false

func _init(tool_registry: RefCounted) -> void:
    _tool_registry = tool_registry

func expose_property(node: Node, property: String, writable: bool = true) -> void:
    if not _check_node(node):
        return
    if not (property in node):
        push_error("[MCP] expose_property(): '%s' has no property '%s'." % [node.name, property])
        return
    _entry(node)["properties"][property] = writable
    _ensure_property_tools()

func expose_method(node: Node, method: String, description: String = "") -> void:
    if not _check_node(node):
        return
    if not node.has_method(method):
        push_error("[MCP] expose_method(): '%s' has no method '%s'." % [node.name, method])
        return
    _entry(node)["methods"][method] = description
    _ensure_property_tools()
    if not _method_tool:
        _method_tool = true
        _tool_registry.register_function("call_exposed_method",
            "Calls a method that the game exposed to AI (see list_exposed). Arguments are JSON values; vectors are [x, y].",
            {
                "type": "object",
                "properties": {
                    "node_path": { "type": "string", "description": "Path from list_exposed, e.g. '/root/Main/Spawner'." },
                    "method": { "type": "string" },
                    "args": { "type": "array", "description": "Positional arguments.", "default": [] }
                },
                "required": ["node_path", "method"]
            },
            _call_method, {},
            { "title": "Call Exposed Method", "annotations": { "destructiveHint": true, "openWorldHint": false } })

## Removes every exposed member of a node.
func unexpose_node(node: Node) -> void:
    if node:
        _entries.erase(node.get_instance_id())

func _check_node(node: Node) -> bool:
    if not is_instance_valid(node):
        push_error("[MCP] expose_*(): node is null or freed.")
        return false
    return true

func _entry(node: Node) -> Dictionary:
    var node_id := node.get_instance_id()
    if not _entries.has(node_id):
        _entries[node_id] = { "node": weakref(node), "properties": {}, "methods": {} }
    return _entries[node_id]

func _ensure_property_tools() -> void:
    if _property_tools:
        return
    _property_tools = true
    _tool_registry.register_function("list_exposed",
        "Lists the node properties (with current values) and methods the game lets AI use. Nothing else can be changed.",
        {
            "type": "object",
            "properties": {
                "path_prefix": { "type": "string", "description": "Only nodes whose path starts with this.", "default": "" }
            }
        },
        _list, {},
        { "title": "List Exposed Members", "annotations": { "readOnlyHint": true, "idempotentHint": true, "openWorldHint": false } })
    _tool_registry.register_function("set_exposed_property",
        "Sets a writable property from list_exposed. Vectors are [x, y], colors \"#rrggbb\".",
        {
            "type": "object",
            "properties": {
                "node_path": { "type": "string" },
                "property": { "type": "string" },
                "value": { "description": "New value as JSON." }
            },
            "required": ["node_path", "property", "value"]
        },
        _set_property, {},
        { "title": "Set Exposed Property", "annotations": { "destructiveHint": false, "idempotentHint": true, "openWorldHint": false } })

## Valid exposed entries: [{ "node": Node, "entry": Dictionary }], dropping freed nodes.
func _live() -> Array:
    var out: Array = []
    for node_id in _entries.keys():
        var node = _entries[node_id]["node"].get_ref()
        if node == null or not node.is_inside_tree():
            if node == null:
                _entries.erase(node_id)
            continue
        out.append({ "node": node, "entry": _entries[node_id] })
    return out

func _find(node_path: String) -> Dictionary:
    for item in _live():
        if str(item["node"].get_path()) == node_path:
            return item
    return {}

func _list(args: Dictionary) -> Dictionary:
    var prefix := str(args.get("path_prefix", ""))
    var nodes: Array = []
    var total := 0
    for item in _live():
        var node: Node = item["node"]
        var path := str(node.get_path())
        if not path.begins_with(prefix):
            continue
        total += 1
        if nodes.size() >= MAX_LISTED_NODES:
            continue
        var properties := {}
        for property in item["entry"]["properties"]:
            properties[property] = {
                "value": MCPVariant.to_json(node.get(property)),
                "writable": item["entry"]["properties"][property],
                "type": MCPVariant.describe_type(_property_type(node, property)),
            }
        var methods: Array = []
        for method in item["entry"]["methods"]:
            var info := _method_info(node, method)
            var arg_list: Array = []
            for arg in info.get("args", []):
                arg_list.append({ "name": arg["name"], "type": MCPVariant.describe_type(arg["type"]) })
            methods.append({ "name": method, "description": item["entry"]["methods"][method], "args": arg_list })
        nodes.append({ "path": path, "properties": properties, "methods": methods })
    var result := { "nodes": nodes, "total": total }
    return { "structuredContent": result, "content": [{ "type": "text", "text": JSON.stringify(result) }] }

func _set_property(args: Dictionary) -> Dictionary:
    var node_path := str(args.get("node_path", ""))
    var property := str(args.get("property", ""))
    var item := _find(node_path)
    if item.is_empty() or not item["entry"]["properties"].has(property):
        return _error("'%s' on '%s' is not exposed. Call list_exposed." % [property, node_path])
    if not item["entry"]["properties"][property]:
        return _error("'%s' is read-only." % property)
    var converted := MCPVariant.from_json(args.get("value"), _property_type(item["node"], property))
    if converted.has("error"):
        return _error("Invalid value for '%s': %s" % [property, converted["error"]])
    await (Engine.get_main_loop() as SceneTree).process_frame   # Execution Rule
    var node = item["entry"]["node"].get_ref()
    if node == null:
        return _error("The node was freed.")
    node.set(property, converted["value"])
    return _text("%s.%s = %s" % [node_path, property, JSON.stringify(MCPVariant.to_json(node.get(property)))])

func _call_method(args: Dictionary) -> Dictionary:
    var node_path := str(args.get("node_path", ""))
    var method := str(args.get("method", ""))
    var item := _find(node_path)
    if item.is_empty() or not item["entry"]["methods"].has(method):
        return _error("Method '%s' on '%s' is not exposed. Call list_exposed." % [method, node_path])
    var raw_args = args.get("args", [])
    if not (raw_args is Array):
        return _error("'args' must be an array.")
    var info := _method_info(item["node"], method)
    var declared: Array = info.get("args", [])
    var optional: int = info.get("default_args", []).size()
    if raw_args.size() > declared.size() or raw_args.size() < declared.size() - optional:
        return _error("'%s' takes %d to %d arguments, got %d." % [method, declared.size() - optional, declared.size(), raw_args.size()])
    var call_args: Array = []
    for i in raw_args.size():
        var converted := MCPVariant.from_json(raw_args[i], declared[i]["type"])
        if converted.has("error"):
            return _error("Argument %d ('%s'): %s" % [i + 1, declared[i]["name"], converted["error"]])
        call_args.append(converted["value"])
    await (Engine.get_main_loop() as SceneTree).process_frame   # Execution Rule
    var node = item["entry"]["node"].get_ref()
    if node == null:
        return _error("The node was freed.")
    @warning_ignore("redundant_await")
    var result = await node.callv(method, call_args)
    return _text("%s.%s() -> %s" % [node_path, method, JSON.stringify(MCPVariant.to_json(result))])

static func _property_type(node: Node, property: String) -> int:
    for info in node.get_property_list():
        if info["name"] == property:
            return info["type"]
    return TYPE_NIL

static func _method_info(node: Node, method: String) -> Dictionary:
    for info in node.get_method_list():
        if info["name"] == method:
            return info
    return {}

static func _text(text: String) -> Dictionary:
    return { "content": [{ "type": "text", "text": text }] }

static func _error(text: String) -> Dictionary:
    return { "isError": true, "content": [{ "type": "text", "text": text }] }
