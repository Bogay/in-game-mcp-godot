extends Node

## Dedicated test scene for tests/qol_test.mjs (port 9096 in run_conformance_tests.sh).
## Exercises register_method, validation, middleware, timeouts, visibility, read-only mode,
## owner-bound tools/resources, register_tools_in, register_app and call history.

var _owner_node: Node = null
var _slow_saw_inactive: bool = false

func _ready() -> void:
    # Middleware: injects metadata and short-circuits qol_blocked
    MCPServer.add_middleware(func(ctx: MCPCallContext, next: Callable) -> Dictionary:
        ctx.metadata["mw_era"] = ctx.era
        if ctx.tool_name == "qol_blocked":
            return MCPResult.error("blocked by middleware")
        return await next.call()
    )

    # register_method: typed args, defaults, Vector2, Color, ctx injection, outputSchema, app link
    MCPServer.register_app("ui://qol/panel", "QoL Panel", "<html><body>QoL App</body></html>", "Test MCP App")
    MCPServer.register_method(self, "move_hero", {
        "name": "qol_move",
        "description": "Moves hero to a 2D position with a tint color.",
        "params": {
            "steps": { "minimum": 1, "maximum": 100, "description": "Number of steps." },
        },
        "annotations": { "destructiveHint": false },
        "outputSchema": {
            "type": "object",
            "properties": {
                "steps": { "type": "integer" },
                "pos": { "type": "array" },
                "mw_era": { "type": "string" },
            },
            "required": ["steps", "pos", "mw_era"],
        },
        "tags": ["combat"],
        "app": "ui://qol/panel",
    })

    MCPServer.register_methods(self, [
        { "method": "ping_async", "description": "Async greeting.", "annotations": { "readOnlyHint": true } },
    ], { "prefix": "qol_" })

    # Short-circuited by middleware
    MCPServer.register_function("qol_blocked", "Blocked by middleware.",
        { "type": "object", "properties": {} },
        func(_a): return MCPResult.text("should not run"), {},
        { "annotations": { "readOnlyHint": true } })

    # Timeout tool
    MCPServer.register_function("qol_slow", "Sleeps longer than its timeout.",
        { "type": "object", "properties": {} },
        func(a):
            var ctx := MCPServer.get_context(a)
            await get_tree().create_timer(0.5).timeout
            _slow_saw_inactive = not ctx.is_active()
            return MCPResult.text("too late"),
        {}, { "timeout_sec": 0.08, "annotations": { "readOnlyHint": true } })

    # Tool to inspect whether qol_slow saw is_active() == false
    MCPServer.register_function("qol_slow_state", "Reports whether qol_slow saw inactive.",
        { "type": "object", "properties": {} },
        func(_a): return MCPResult.json({ "saw_inactive": _slow_saw_inactive }), {},
        { "annotations": { "readOnlyHint": true } })

    # Secret tool toggled by name
    MCPServer.register_function("qol_secret", "Toggled by set_tool_enabled.",
        { "type": "object", "properties": {} },
        func(_a): return MCPResult.text("secret ok"), {},
        { "annotations": { "readOnlyHint": true } })

    # Control tool (marked readOnlyHint so tests can toggle read_only_mode back off!)
    MCPServer.register_method(self, "control", {
        "name": "qol_control",
        "description": "Test harness control for visibility, read_only_mode and owner nodes.",
        "annotations": { "readOnlyHint": true },
    })

    # History reader
    MCPServer.register_function("qol_history", "Returns MCPServer.get_call_history().",
        { "type": "object", "properties": {} },
        func(_a): return MCPResult.json(MCPServer.get_call_history()), {},
        { "annotations": { "readOnlyHint": true } })

    # Folder registration
    MCPServer.register_tools_in("res://tests/godot/qol_tools_fixture")

func move_hero(steps: int, pos: Vector2, tint: Color = Color(0, 1, 0), ctx: MCPCallContext = null) -> Dictionary:
    return {
        "steps": steps,
        "pos": [pos.x, pos.y],
        "tint": "#" + tint.to_html(false),
        "mw_era": str(ctx.metadata.get("mw_era", "")) if ctx != null else "",
    }

func ping_async(who: String = "world") -> String:
    await get_tree().process_frame
    return "pong " + who

func control(action: String, value: bool = true) -> String:
    match action:
        "tool_secret":
            MCPServer.set_tool_enabled("qol_secret", value)
        "tag_combat":
            MCPServer.set_tag_enabled("combat", value)
        "read_only":
            MCPServer.read_only_mode = value
        "spawn_owner":
            if _owner_node == null:
                _owner_node = Node.new()
                add_child(_owner_node)
                MCPServer.register_function("qol_owned", "Owner-bound tool.",
                    { "type": "object", "properties": {} },
                    func(_a): return MCPResult.text("owned"), {},
                    { "owner": _owner_node, "annotations": { "readOnlyHint": true } })
                MCPServer.register_dynamic_resource("qol://owned", "Owned", "text/plain", "",
                    func(): return "owned_res", { "owner": _owner_node })
        "free_owner":
            if _owner_node != null:
                remove_child(_owner_node)
                _owner_node.free()
                _owner_node = null
        _:
            return "unknown action: " + action
    return "ok:" + action
