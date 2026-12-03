extends SceneTree

## Checks the duck-typed contract the registries use for tools, resources and command
## groups written in other languages (C#, GDExtension): plain objects found by method
## name, wrong return types, Signal results. No server is started.
## Run: MCP_AUTO_START=false ./bin/godot --headless --path . -s res://tests/godot/duck_contract_test.gd
## (The errors printed by the "wrong type" checks are expected.)

const ToolRegistry = preload("res://addons/mcp_server/core/mcp_tool_registry.gd")
const ResourceRegistry = preload("res://addons/mcp_server/core/mcp_resource_registry.gd")

var failures := 0

func check(test_name: String, ok: bool, detail: Variant = "") -> void:
    if ok:
        print("  ✓ ", test_name)
    else:
        failures += 1
        print("  ✗ ", test_name, " — ", detail)

## Not an MCPTool: only methods, like a GDExtension class.
class PlainTool extends RefCounted:
    signal finished(result: Dictionary)
    var mode := "dict"
    func get_tool_name() -> StringName: return &"plain_tool"
    func get_description(): return "A plain object."
    func get_input_schema(): return { "properties": { "n": { "type": "integer" } } }
    func get_annotations(): return { "readOnlyHint": true }
    func get_task_support(): return "optional"
    func execute(args: Dictionary) -> Variant:
        match mode:
            "signal":
                _finish_later.call_deferred(args)
                return finished
            "int":
                return 42
            _:
                return { "content": [{ "type": "text", "text": "n=%d" % args.get("n", 0) }] }
    func _finish_later(args: Dictionary) -> void:
        finished.emit({ "content": [{ "type": "text", "text": "later %d" % args.get("n", 0) }] })

## Every hook returns the wrong type.
class BadTool extends RefCounted:
    signal two_args(a, b)
    func GetToolName(): return "bad_tool"
    func GetDescription(): return 7
    func GetInputSchema(): return "oops"
    func GetTitle(): return 5
    func GetAnnotations(): return ["readOnlyHint"]
    func GetOutputSchema(): return 1.5
    func GetTaskSupport(): return null
    func GetIcons(): return "icon.png"
    func Execute(_args: Dictionary):
        _emit_later.call_deferred()
        return two_args
    func _emit_later() -> void:
        two_args.emit(1, 2)

class PlainGroup extends RefCounted:
    var prefix := "grp_"
    var tools: Array = []
    func get_tools() -> Array: return tools

class PlainResource extends RefCounted:
    signal ready_text(text: String)
    var mode := "string"
    func GetUri(): return "plain://res"
    func GetName(): return &"Plain"
    func GetMimeType(): return 3
    func Read():
        match mode:
            "bytes": return "hi".to_utf8_buffer()
            "signal":
                ready_text.emit.call_deferred("from a signal")
                return ready_text
            "bad": return 1
            _: return "plain text"

func _initialize() -> void:
    _run()

func _run() -> void:
    var tools = ToolRegistry.new()
    var plain := PlainTool.new()
    var bad := BadTool.new()

    print("Tools that are not MCPTool")
    tools.register_tool(plain)
    tools.register_tool(bad)
    check("both register", tools.available_tools.has("plain_tool") and tools.available_tools.has("bad_tool"), tools.available_tools.keys())
    var by_name := {}
    for m in tools.cached_manifests:
        by_name[m["name"]] = m
    var pm: Dictionary = by_name.get("plain_tool", {})
    check("StringName names and partial schemas are normalized",
        pm.get("inputSchema", {}).get("type") == "object" and pm["inputSchema"]["properties"].has("n"), pm)
    check("annotations and taskSupport are advertised",
        pm.get("annotations") == { "readOnlyHint": true } and pm.get("execution") == { "taskSupport": "optional" }, pm)
    var bm: Dictionary = by_name.get("bad_tool", {})
    check("wrong types fall back to defaults (PascalCase hooks)",
        bm.get("description") == "No description." and bm.get("inputSchema", {}).get("type") == "object"
        and not bm.has("title") and not bm.has("annotations") and not bm.has("outputSchema")
        and not bm.has("execution") and not bm.has("icons"), bm)

    print("Results")
    var r: Dictionary = await tools.execute_duck_tool(plain, { "n": 3 })
    check("a Dictionary result passes through", r.get("content", [{}])[0].get("text") == "n=3", r)
    plain.mode = "signal"
    r = await tools.execute_duck_tool(plain, { "n": 4 })
    check("a returned Signal is awaited", r.get("content", [{}])[0].get("text") == "later 4", r)
    plain.mode = "int"
    r = await tools.execute_duck_tool(plain, {})
    check("a non-Dictionary result becomes a tool error", r.get("isError") == true, r)
    r = await tools.execute_duck_tool(bad, {})
    check("a Signal with two arguments becomes a tool error", r.get("isError") == true, r)

    print("Command groups without MCPCommandGroup")
    var group := PlainGroup.new()
    var member := PlainTool.new()
    group.tools = [member]
    tools.register_command_group(group)
    check("prefixed tools register", tools.available_tools.has("grp_plain_tool"), tools.available_tools.keys())
    member.mode = "dict"
    r = await tools.execute_duck_tool(tools.available_tools["grp_plain_tool"], { "n": 5 })
    check("the proxy forwards execute", r.get("content", [{}])[0].get("text") == "n=5", r)
    plain.mode = "signal"
    member.mode = "signal"
    r = await tools.execute_duck_tool(tools.available_tools["grp_plain_tool"], { "n": 6 })
    check("the proxy awaits a returned Signal", r.get("content", [{}])[0].get("text") == "later 6", r)
    tools.unregister_command_group(group)
    check("unregistering removes them", not tools.available_tools.has("grp_plain_tool"))

    print("Resources that are not MCPResource")
    var resources = ResourceRegistry.new()
    var res := PlainResource.new()
    resources.register_resource(res)
    var manifest: Dictionary = resources.cached_manifests[0] if resources.cached_manifests.size() > 0 else {}
    check("registers with StringName name and default MIME type",
        manifest.get("uri") == "plain://res" and manifest.get("name") == "Plain" and manifest.get("mimeType") == "text/plain", manifest)
    check("a String read becomes text", (await resources.read_duck_resource(res)) == { "text": "plain text" })
    res.mode = "bytes"
    check("a PackedByteArray read becomes a blob", (await resources.read_duck_resource(res)) == { "blob": "aGk=" })
    res.mode = "signal"
    check("a returned Signal is awaited", (await resources.read_duck_resource(res)) == { "text": "from a signal" })
    res.mode = "bad"
    check("other types read as empty text", (await resources.read_duck_resource(res)) == { "text": "" })

    print("\nAll duck contract checks passed." if failures == 0 else "\n%d check(s) failed." % failures)
    quit(1 if failures > 0 else 0)
