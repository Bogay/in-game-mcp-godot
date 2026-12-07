# Game-Wide Tools, Exposed Members and Events

Ready-made tools, allowlisted node access and game events.


Ready-made tools in [`addons/mcp_server/tools/`](../../../addons/mcp_server/tools/). Add them as nodes and register them like any `MCPTool`:

| Tool | Script | What it does |
| :--- | :--- | :--- |
| `take_screenshot` | `tool_screenshot.gd` | Returns the current frame as an image, scaled to `max_size` (default 512 px). Errors in headless runs. |
| `simulate_input` | `tool_simulate_input.gd` | Holds an input action, key or mouse button for `duration_ms`, through `Input.parse_input_event`. Only game actions by default (no `ui_*`); restrict with `allowed_actions`, `allow_keys`, `allow_mouse`. |
| `control_time` | `tool_time_control.gd` | Pauses/resumes the tree, sets `Engine.time_scale` (clamped), or steps a paused game N physics frames. |
| `get_game_logs` | `tool_get_logs.gd` | Recent engine errors and warnings (prints with `min_level: "info"`), paged with `after_seq`. Needs Godot 4.5+ (`Logger`). |
| `get_scene_tree`, `inspect_node`, `get_performance_metrics` | | Read-only scene and engine inspection. |

```gdscript
for script_name in ["tool_screenshot.gd", "tool_simulate_input.gd", "tool_time_control.gd", "tool_get_logs.gd"]:
    var tool = load("res://addons/mcp_server/tools/" + script_name).new()
    add_child(tool)
    MCPServer.register_tool(tool)
```

Register `simulate_input` after your InputMap actions exist: its schema lists them. `MCPServer` keeps running while the tree is paused (its `process_mode` is `ALWAYS`), so a paused game can always be resumed.

## Exposed members

Let a model read and change chosen values without giving it the whole scene:

```gdscript
MCPServer.expose_property($Player, "speed")                 # read and write
MCPServer.expose_property($Player, "health", false)         # read only
MCPServer.expose_method($Spawner, "spawn_wave", "Starts the next enemy wave.")
```

The first call registers `list_exposed` (paths, values, types, method arguments), `set_exposed_property` and `call_exposed_method`. Values are converted with the property's or argument's declared type (`[x, y]` for `Vector2`, `"#rrggbb"` for `Color`), wrong types are refused, and changes happen on the next frame. Anything not exposed is refused. Freed nodes drop out on their own; `unexpose_node(node)` removes one early.

## Game events

Declare event types, then emit occurrences from your game signals. Keep payloads small (ids, types, positions); clients fetch details with tools.

```gdscript
MCPServer.register_event("aoe.unit_trained", "A unit finished training.",
    { "type": "object", "properties": { "owner": { "type": "integer" }, "unit_id": { "type": "integer" } } },
    { "type": "object", "properties": { "owner": { "type": "integer" } } })   # subscription arguments
MCPServer.register_event_poll_tool()   # poll_game_events for clients without the extension
training_finished.connect(func(building, unit_type, unit):
    MCPServer.emit_event("aoe.unit_trained", { "owner": building.owner_id, "unit_id": unit.unit_id }))
```

- `2026-07-28` clients use the `io.modelcontextprotocol/events` extension: `events/list`, `events/poll` (cursor-based, `nextPollMs` 1 s) and `events/stream` (push on the response stream, with `notifications/events/active`, `.../event` and heartbeats). Webhook delivery (`events/subscribe`) is not offered (`-32026`).
- A subscription argument that is also a payload field filters on it (`{ "owner": 1 }`); pass `filter = func(arguments, data) -> bool` to `register_event()` for other rules.
- The last 256 occurrences per type are kept, so clients can resume from their cursor. A cursor from before a restart, or older than the buffer, reports `truncated: true`.
- `register_event` / `unregister_event` send `notifications/events/list_changed` to listen streams that asked for `eventsListChanged`. Unregistering ends push streams of that type.
