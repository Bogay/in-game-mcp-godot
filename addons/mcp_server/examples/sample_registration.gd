extends Node

## Example scene script demonstrating how to register tools with the MCPServer Autoload.

func _ready() -> void:
    # 1. Register the pre-packaged static tools
    # It is recommended to add tools as children of this node so their lifecycle is managed.
    var tree_tool = load("res://addons/mcp_server/tools/tool_get_tree.gd").new()
    add_child(tree_tool)
    MCPServer.register_tool(tree_tool)
    
    var inspect_tool = load("res://addons/mcp_server/tools/tool_inspect_node.gd").new()
    add_child(inspect_tool)
    MCPServer.register_tool(inspect_tool)
    
    var metrics_tool = load("res://addons/mcp_server/tools/tool_get_metrics.gd").new()
    add_child(metrics_tool)
    MCPServer.register_tool(metrics_tool)
    
    # 1b. Game-wide tools: screenshot, input, time control, engine logs.
    # Define your InputMap actions before registering simulate_input; its schema lists them.
    # Restrict input with input_tool.allowed_actions / allow_keys / allow_mouse.
    for script_name in ["tool_screenshot.gd", "tool_simulate_input.gd", "tool_time_control.gd", "tool_get_logs.gd"]:
        var game_tool = load("res://addons/mcp_server/tools/" + script_name).new()
        add_child(game_tool)
        MCPServer.register_tool(game_tool)
    
    # 1c. Allowlisted node access: only what you expose can be read, set or called
    # (tools list_exposed, set_exposed_property, call_exposed_method).
    # MCPServer.expose_property($Player, "speed")              # read and write
    # MCPServer.expose_property($Player, "health", false)      # read only
    # MCPServer.expose_method($Spawner, "spawn_wave", "Starts the next wave.")
    
    # 1d. Game events: clients subscribe (events/poll, events/stream) or call poll_game_events.
    MCPServer.register_event("player.died", "The player lost a life.",
        { "type": "object", "properties": { "lives_left": { "type": "integer" }, "cause": { "type": "string" } } })
    MCPServer.register_event_poll_tool()
    # Later, from game code: MCPServer.emit_event("player.died", { "lives_left": 2, "cause": "lava" })
    
    # 2. Register a dynamic lambda tool using the first-class Callable wrapper
    MCPServer.register_function(
        "spawn_item",
        "Spawns a specific item at a target coordinate.",
        {
            "type": "object",
            "properties": {
                "item_id": { "type": "string", "description": "The identifier of the item to spawn" },
                "count": { "type": "integer", "description": "The quantity to spawn", "default": 1 },
                "position": {
                    "type": "array",
                    "items": { "type": "number" },
                    "description": "Optional X/Y coordinates as a 2-element array [x, y]"
                }
            },
            "required": ["item_id"]
        },
        _on_spawn_item, # Can point to a method or pass a direct lambda: func(args): ...
        {}, # metadata (sent as _meta, e.g. MCP App links)
        {
            # Optional display name and behaviour hints for the client.
            "title": "Spawn Item",
            "annotations": {
                "readOnlyHint": false,
                "destructiveHint": false, # adds to the world, never removes
                "idempotentHint": false,  # calling twice spawns twice
                "openWorldHint": false    # only touches this game
            }
        }
    )
    
    # 2b. Structured output: declare an outputSchema and return plain data.
    # The registry wraps it as structuredContent and adds a JSON text copy
    # in content for clients that do not read structured results.
    MCPServer.register_function(
        "get_player_position",
        "Returns the player's position in world units.",
        { "type": "object", "properties": {} },
        func(_args: Dictionary) -> Dictionary:
            return { "x": 120.0, "y": 64.0 },
        {},
        {
            "title": "Get Player Position",
            "annotations": { "readOnlyHint": true },
            "outputSchema": {
                "type": "object",
                "properties": {
                    "x": { "type": "number" },
                    "y": { "type": "number" }
                },
                "required": ["x", "y"]
            }
        }
    )
    
    # 3. Register a command group to group tools under a common prefix namespace
    var admin_group = MCPCommandGroup.new()
    admin_group.prefix = "admin_" # tool names must match ^[a-zA-Z0-9_-]{1,64}$
    admin_group.description = "Administrator and debugging controls."
    add_child(admin_group)
    
    # Create a simple custom tool inside the admin group
    var restart_tool = RestartGameTool.new()
    admin_group.add_child(restart_tool)
    
    # Registering the group will register 'restart_tool' under the name "admin_restart_game"
    MCPServer.register_command_group(admin_group)
    
    # 4. Register a dynamic resource demonstrating state observation
    MCPServer.register_dynamic_resource(
        "godot://game/status",
        "Godot Game Status",
        "application/json",
        "Live status metrics of the Godot engine instance.",
        func() -> String:
            var status = {
                "fps": Engine.get_frames_per_second(),
                "static_memory": OS.get_static_memory_usage(),
                "time": Time.get_time_string_from_system()
            }
            return JSON.stringify(status)
    )
    
    # 5. Quality-of-life APIs: register_method (inferred schema + validation),
    #    MCPResult helpers, middleware, tags/visibility, owners, timeouts, apps & folders.
    MCPServer.register_app("ui://sample/hud", "Sample HUD", "<html><body>HUD</body></html>")
    MCPServer.register_method(self, "buff_player", {
        "description": "Applies a temporary buff to the player.",
        "params": { "amount": { "minimum": 1, "maximum": 50 } },
        "annotations": { "destructiveHint": false },
        "tags": ["combat"],
        "timeout_sec": 5.0,
        "owner": self,
        "app": "ui://sample/hud",
    })
    # Toggle visibility by tag or tool name, or lock to read-only spectator mode:
    # MCPServer.set_tag_enabled("combat", false)
    # MCPServer.set_tool_enabled("buff_player", false)
    # MCPServer.read_only_mode = true
    #
    # Wrap every tool call with middleware (first added is outermost):
    # MCPServer.add_middleware(func(ctx: MCPCallContext, next: Callable) -> Dictionary:
    #     ctx.log("info", "Calling " + ctx.tool_name)
    #     return await next.call()
    # )
    #
    # Load all MCPTool / MCPResource scripts from a folder:
    # MCPServer.register_tools_in("res://my_tools")

    print("[MCP Example] Sample registrations completed successfully.")

func buff_player(amount: int, stat: String = "attack", ctx: MCPCallContext = null) -> Dictionary:
    if ctx != null:
        ctx.log("info", "Buffing %s by %d" % [stat, amount])
    return MCPResult.text("Buffed %s by +%d." % [stat, amount])

func _on_spawn_item(args: Dictionary) -> Dictionary:
    var item_id = args.get("item_id", "potion")
    var count = int(args.get("count", 1))
    var pos_arr = args.get("position", [0.0, 0.0])
    
    var target_pos = Vector2(pos_arr[0], pos_arr[1])
    
    # Safe deferral pattern (Execution Rule):
    # Altering the active scene state must occur deferred or on the next idle frame.
    call_deferred("_deferred_spawn", item_id, count, target_pos)
    
    return {
        "isError": false,
        "content": [
            {
                "type": "text",
                "text": "Spawn request accepted. Spawning %d instance(s) of '%s' at position %s." % [count, item_id, target_pos]
            }
        ]
    }

func _deferred_spawn(item_id: String, count: int, pos: Vector2) -> void:
    # Perform actual scene modification here:
    print("[MCP Demo] Spawning %d of %s at %s" % [count, item_id, pos])


# --- Inline Custom Tool class for the group demo ---
class RestartGameTool extends MCPTool:
    func get_tool_name() -> String:
        return "restart_game"
        
    func get_description() -> String:
        return "Reboots the current scene tree to its initial state."
        
    func get_annotations() -> Dictionary:
        # Throws away the current game state, so clients should confirm first.
        return { "destructiveHint": true, "idempotentHint": true }
        
    func execute(_args: Dictionary) -> Dictionary:
        # Execution Rule: Defer scene reloading to avoid mid-frame errors
        get_tree().call_deferred("reload_current_scene")
        return {
            "isError": false,
            "content": [{"type": "text", "text": "Game scene reload has been deferred to the next frame."}]
        }
