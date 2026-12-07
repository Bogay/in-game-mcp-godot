# Tools

Register tools from GDScript: script tools, methods, lambdas and command groups. Also results, tasks, logs, progress and input requests.

## Static Script Tools
Extend the [MCPTool](../../../addons/mcp_server/core/mcp_tool.gd) class and implement the lifecycle methods:

```gdscript
# my_tool.gd
extends MCPTool

func get_tool_name() -> String:
    return "player_get_health"

func get_description() -> String:
    return "Returns the health points of the main player character."

func get_input_schema() -> Dictionary:
    return {
        "type": "object",
        "properties": {
            "player_id": { "type": "string", "description": "Optional specific player ID" }
        }
    }

func execute(args: Dictionary) -> Dictionary:
    var player = get_tree().get_first_node_in_group("player")
    if not player:
        return { "isError": true, "content": [{"type": "text", "text": "Player not found."}] }
    return {
        "isError": false,
        "content": [{"type": "text", "text": "Player health is: %d" % player.health}]
    }
```
Optional hooks describe the tool to clients. All of them are optional:

```gdscript
func get_title() -> String:
    return "Get Player Health"          # display name

func get_annotations() -> Dictionary:
    # Hints only; clients must not trust them for security decisions.
    return { "readOnlyHint": true, "openWorldHint": false }

func get_output_schema() -> Dictionary:
    # Declares the shape of structuredContent (see "Structured Output" below).
    return {
        "type": "object",
        "properties": { "health": { "type": "integer" } },
        "required": ["health"]
    }
```

**Registration:**
```gdscript
var health_tool = load("res://my_tool.gd").new()
add_child(health_tool)
MCPServer.register_tool(health_tool)
```

## Quality-of-life APIs

To avoid hand-writing JSON schemas, result dictionaries, and lifecycle boilerplate, the server provides higher-level helpers:

- **Method registration (`register_method` / `register_methods`)**: infers the JSON Schema from a GDScript method's parameter types and defaults (`int`, `float`, `String`, `bool`, `Array`, `Dictionary`, `Vector2(i)`, `Vector3(i)`, `Color`, untyped), validates arguments automatically, awaits coroutines, and wraps the return value via `MCPResult.from_value()`. A parameter named `ctx` or typed `MCPCallContext` is injected at call time and omitted from the schema:
  ```gdscript
  MCPServer.register_method(self, "heal_player", {
      "description": "Heals the player.",
      "params": { "amount": { "minimum": 1, "description": "HP to restore." } },
      "annotations": { "destructiveHint": false },
      "tags": ["combat"],
      "owner": self,
  })
  ```
- **Result helpers (`MCPResult`)**: `MCPResult.text(s)`, `MCPResult.error(s)`, `MCPResult.json(v)`, `MCPResult.structured(dict, summary)`, and `MCPResult.image(img_or_tex, caption)`.
- **Call context (`MCPCallContext`)**: injected into `register_method` or obtained via `MCPServer.get_context(args)` — wraps `log()`, `progress()`, `set_status()`, `is_active()`, `task_id`, `era`, `input_required()`, `get_input()`, `get_state()`, `supports()`, `request_input()`, and a shared `metadata` dictionary.
- **Argument validation**: always on for `register_method()`, opt-in per tool via `options.validate = true`, or globally via `MCPServer.validate_tool_arguments` / `mcp_server/validate_tool_arguments` / `MCP_VALIDATE_ARGUMENTS=1`. Validation failures return a tool error (`isError: true`) listing every JSON path so the model can self-correct.
- **Middleware (`add_middleware` / `remove_middleware`)**: `func(ctx: MCPCallContext, next: Callable) -> Dictionary` wraps every tool call (both protocol eras, tasks, and MRTR rounds; first added is outermost).
- **Timeouts**: `options.timeout_sec` per tool or `default_tool_timeout_sec` / `mcp_server/default_tool_timeout_sec` / `MCP_TOOL_TIMEOUT_SEC` (for non-task calls). On timeout the caller gets a tool error and `ctx.is_active()` turns `false`.
- **Visibility & owners**: tag tools with `options.tags`, toggle them with `set_tool_enabled(name, on)` and `set_tag_enabled(tag, on)`, or lock the server to read-only spectator mode (`read_only_mode` / `MCP_READ_ONLY=1` / `--mcp-read-only`, which exposes only tools with `annotations.readOnlyHint == true`). Pass `options.owner = node` to automatically unregister tools/resources when that node leaves the tree.
- **Folder & MCP App helpers**: `MCPServer.register_tools_in("res://my_tools")` (or project setting `mcp_server/tool_directories`) loads every `.gd` tool/resource script in a directory; `MCPServer.register_app(uri, name, html)` registers a `text/html;profile=mcp-app` resource, and `options.app = uri` links a tool to it.
- **Dev loop**: `MCPServer.get_call_history()` and `tool_call_finished(entry)` record recent calls; enable the non-interactive in-game overlay with `show_activity_overlay` / `MCP_ACTIVITY_OVERLAY=1` / `--mcp-activity-overlay`; run `scripts/inspect.sh [url] [--cli ...]` to launch the MCP Inspector (forwarding `MCP_AUTH_TOKEN`).

## Dynamic Lambda Functions
Register simple method bindings on-the-fly without creating custom files:

```gdscript
MCPServer.register_function(
    "heal_player",
    "Heals the player character by a specific amount.",
    {
        "type": "object",
        "properties": {
            "amount": { "type": "integer", "description": "HP points to restore", "default": 10 }
        }
    },
    func(args: Dictionary) -> Dictionary:
        var amount = int(args.get("amount", 10))
        # Perform modification safely deferred (Execution Rule)
        call_deferred("_deferred_heal", amount)
        return {
            "isError": false,
            "content": [{"type": "text", "text": "Heal command queued."}]
        },
    {},  # metadata, sent as _meta (e.g. MCP App links)
    {    # options: title, annotations, outputSchema
        "title": "Heal Player",
        "annotations": { "destructiveHint": false, "idempotentHint": false }
    }
)
```

### Tool annotations

| Hint | Meaning | Default |
| :--- | :--- | :--- |
| `readOnlyHint` | The tool does not change the game. | `false` |
| `destructiveHint` | Changes may remove or overwrite state (only when not read-only). | `true` |
| `idempotentHint` | Calling again with the same arguments has no further effect. | `false` |
| `openWorldHint` | The tool reaches outside the game (network, files). | `true` |

### Structured output

Declare an `outputSchema` and the tool can return plain data. The registry wraps it as `structuredContent` and adds a JSON text copy to `content` for older clients:

```gdscript
MCPServer.register_function(
    "get_player_position",
    "Returns the player's position in world units.",
    { "type": "object", "properties": {} },
    func(_args): return { "x": player.position.x, "y": player.position.y },
    {},
    {
        "annotations": { "readOnlyHint": true },
        "outputSchema": {
            "type": "object",
            "properties": { "x": { "type": "number" }, "y": { "type": "number" } },
            "required": ["x", "y"]
        }
    }
)
```

You can also return `{ "structuredContent": {...}, "content": [...] }` yourself. If a tool declares an `outputSchema` but returns no `structuredContent`, the call becomes an error result, because spec-compliant clients would reject it anyway.

### Tasks (long-running calls)

Some game actions take game time: units walking, a unit training. With **tasks**, the client gets a task ID right away and polls `tasks/get` until the game says it is done. Two flavours share one implementation:

- `2025-11-25` sessions ask for a task with a `task` parameter and read the outcome with `tasks/result`.
- `2026-07-28` clients that declare the `io.modelcontextprotocol/tasks` extension get a task whenever the tool supports one (the server decides); `tasks/get` inlines the result when it is done.

Clients without tasks keep calling the tool normally.

Opt in with `taskSupport`:

| Value | Meaning |
| :--- | :--- |
| `forbidden` (default) | Never a task. A `2025-11-25` task request gets `-32601`. |
| `optional` | Clients may call it either way. |
| `required` | Only as a task. A normal call gets `-32601` (`2025-11-25`) or `-32021` naming the missing extension (`2026-07-28`). |

The same `execute()` serves both modes. Use `MCPServer.get_task_id(args)` to tell them apart, `await` game events in task mode, and stop the game-side work when `MCPServer.is_task_active(task_id)` turns false (cancelled, expired, or the session ended):

```gdscript
MCPServer.register_function(
    "move_player",
    "Walks the player to x/y. As a task, finishes on arrival.",
    { "type": "object", "properties": { "x": { "type": "number" }, "y": { "type": "number" } }, "required": ["x", "y"] },
    func(args: Dictionary) -> Dictionary:
        var target = Vector2(args.x, args.y)
        await get_tree().process_frame          # Execution Rule
        player.walk_to(target)
        var task_id = MCPServer.get_task_id(args)
        if task_id == "":
            return { "content": [{ "type": "text", "text": "Walking." }] }
        while player.position.distance_to(target) > 4.0:
            if not MCPServer.is_task_active(task_id):
                player.stop()                   # cancelled: undo the game-side work
                return { "isError": true, "content": [{ "type": "text", "text": "Stopped." }] }
            MCPServer.set_task_status_message(task_id, "%d px left" % player.position.distance_to(target))
            await get_tree().physics_frame
        return { "content": [{ "type": "text", "text": "Arrived." }] },
    {},
    { "taskSupport": "optional" }
)
```

How tasks behave:

- Tasks live in memory. `2025-11-25` tasks belong to the session that created them; other sessions get "Task not found". `2026-07-28` has no sessions, so the unguessable task ID is the key.
- `ttl` is clamped to 10 s – 1 h (default 5 min). A task that is still running when its ttl ends fails, and the tool sees `is_task_active()` turn false.
- If the tool is unregistered or replaced while a task runs (for example on a scene change), the task fails.
- A result with `isError: true` ends a `2025-11-25` task as `failed`. The tasks extension keeps `failed` for protocol errors (`MCPServer.protocol_error()`), so there the task is `completed` with `isError: true`.
- Status changes are sent as `notifications/tasks/status` (`2025-11-25` sessions) or `notifications/tasks` (to `subscriptions/listen` streams that list the task ID in `taskIds`).
- A task can wait for the user: see [Asking the client](#asking-the-client-input-required).

## Command Groups with Prefixes
Group multiple tools under a common prefix namespace (e.g. `admin_restart_game`, `admin_spawn_boss`). Tool names must match `^[a-zA-Z0-9_-]{1,64}$`, so use `_` or `-` as the separator:

```gdscript
var admin_group = MCPCommandGroup.new()
admin_group.prefix = "admin_"
admin_group.description = "Debugging and administration utilities."
add_child(admin_group)

# Add custom MCPTool nodes as children
admin_group.add_child(RestartTool.new())
admin_group.add_child(SpawnTool.new())

# Registers all child tools under the "admin_" namespace
MCPServer.register_command_group(admin_group)
```

## Server Instructions, Logging and Progress

```gdscript
# Shown to the model at initialize / server/discover: say which tool to call first, what ids mean...
MCPServer.instructions = "Call get_state first. Player 0 is the human."

# Inside a tool, pass its args: the log belongs to this call. 2025-11-25 clients get it if
# their logging/setLevel allows "warning"; 2026-07-28 clients get it on the call's response
# stream if the request asked for logs (_meta logLevel).
MCPServer.send_log_message("warning", "Low on gold", "economy", args)
# Without args it goes to every 2025-11-25 session whose level allows it.
MCPServer.send_log_message("info", "Wave 3 started", "game")

# Progress for the request that sent args._meta.progressToken
MCPServer.send_progress(args._meta.progressToken, 50, 100, "Half way")

# Long calls stop when the caller gives up (task cancelled, or a 2026-07-28
# client closed the response stream)
if not MCPServer.is_request_active(args):
    return { "isError": true, "content": [{ "type": "text", "text": "Stopped." }] }
```

### Asking the client (input required)

A tool that needs the user (or the client's model) returns `MCPServer.input_required()`. It is called again with the answers. This works for every client: `2026-07-28` clients get an `InputRequiredResult` and retry the call; older clients get `elicitation/create`, `sampling/createMessage` or `roots/list` requests from the server, and the tool runs again with their replies.

```gdscript
func execute(args: Dictionary) -> Dictionary:
    var answer = MCPServer.get_input_response(args, "choice")   # null on the first call
    if answer == null:
        if not MCPServer.client_supports(args, "elicitation"):
            return { "isError": true, "content": [{ "type": "text", "text": "Needs a client with elicitation." }] }
        return MCPServer.input_required({
            "choice": { "method": "elicitation/create", "params": {
                "message": "Which path?",
                "requestedSchema": { "type": "object", "properties": { "path": { "type": "string", "enum": ["left", "right"] } }, "required": ["path"] }
            } }
        }, { "scene": current_scene_id })                     # optional state, signed by the server
    if answer.get("action") != "accept":                    # "decline" or "cancel"
        return { "content": [{ "type": "text", "text": "The player did not choose." }] }
    var state = MCPServer.get_request_state(args)             # { "scene": ... } from the previous round
    var path = answer.content.path
    ...
```

- Only ask for capabilities the client declared (`client_supports(args, "elicitation" | "sampling" | "roots")`). Otherwise `2026-07-28` clients get `-32021`, and older clients get a tool error.
- The state comes back exactly as you gave it (after a JSON round trip, so numbers are floats). It is HMAC-signed, expires after 10 minutes and only works for the same tool; a changed state gets `-32602`.
- Inside a **task**, `await MCPServer.request_input(args, requests)` waits as long as needed and returns `{ key: answer }`. The task shows `input_required` meanwhile; `2026-07-28` clients answer with `tasks/update`. A task tool that returns `input_required()` before its first `await` sends the question to the client right away, and becomes a task only on the next round.
- `MCPServer.protocol_error(code, message, data)` fails the call with a JSON-RPC error instead of a tool error (for example `MCPServer.ErrorCode.MISSING_REQUIRED_CLIENT_CAPABILITY`).

`send_client_request(session_id, method, params, timeout)` still sends a raw request to a `2025-11-25` session, with a timeout. Only the session that was asked can answer. `2026-07-28` requests have no session, so it fails at once there; prefer `input_required()`.

### Header parameters (`x-mcp-header`)

On `2026-07-28` Streamable HTTP, a tool parameter can be mirrored into an `Mcp-Param-{Name}` header so proxies can route on it. Add `"x-mcp-header": "Region"` to a string, integer or boolean property that sits directly under `properties`. The server checks that the header matches the argument. Tools with an invalid annotation (bad name, wrong type, duplicate, inside `items` or `anyOf`) are refused at registration with an error, because clients would silently hide them.

## Error codes

Use the names in [`MCPErrorCode`](../../../addons/mcp_server/core/mcp_error_codes.gd) (also `MCPServer.ErrorCode`) instead of numbers:

| Constant | Code | When |
| :--- | :--- | :--- |
| `PARSE_ERROR` | -32700 | Invalid JSON. |
| `INVALID_REQUEST` | -32600 | Not a JSON-RPC request, or a batch on a 2025-06-18+ session. |
| `METHOD_NOT_FOUND` | -32601 | Unknown method, or a task request a tool does not allow. |
| `INVALID_PARAMS` | -32602 | Bad parameters, unknown tool or task, invalid cursor. |
| `INTERNAL_ERROR` | -32603 | Unexpected server failure. |
| `RESOURCE_NOT_FOUND` | -32002 | Unknown resource URI (read or subscribe) on `2025-11-25` and older. `2026-07-28` uses `INVALID_PARAMS` with `data.uri`. |
| `HEADER_MISMATCH` | -32020 | `2026-07-28`: `MCP-Protocol-Version`, `Mcp-Method`, `Mcp-Name` or `Mcp-Param-*` header missing or different from the body (HTTP 400). |
| `MISSING_REQUIRED_CLIENT_CAPABILITY` | -32021 | `2026-07-28`: the call needs a capability or extension the client did not declare; `data.requiredCapabilities` names it (HTTP 400). |
| `UNSUPPORTED_PROTOCOL_VERSION` | -32022 | `2026-07-28`: unknown protocol version; `data.supported` lists ours (HTTP 400). |
| `NOT_FOUND` | -32023 | Events: unknown event type (`data.kind = "event"`). |
| `RESOURCE_EXHAUSTED` | -32025 | Events: too many push streams (`data.limit = "streams"`). |
| `UNSUPPORTED` | -32026 | Events: webhook delivery requested (`data.feature = "deliveryMode"`). |
| `SERVER_NOT_INITIALIZED` | -32000 | Request before the initialize handshake. |
| `CONNECTION_CLOSED` | -32000 | A server request ended because the session closed. |
| `REQUEST_TIMEOUT` | -32001 | A server request got no answer in time. |
