# Godot In-Game Model Context Protocol (MCP) Server

A native, high-performance, and event-driven **Model Context Protocol (MCP)** server built inside the Godot 4 engine. This addon exposes the live game state, scene topology, telemetry, visual widgets, and execution hooks to external LLM clients (such as Claude Desktop, Cursor, or custom agents) over both WebSocket and SSE transport layers.

This project is inspired by [InGameMCP](https://github.com/yayapipi/InGameMCP), a Unity in-game MCP server.

---

## ✨ Features

- **Current MCP Spec:** Negotiates protocol versions `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05` per session. Supports tool titles, behaviour annotations, structured output (`outputSchema` / `structuredContent`) and experimental **tasks** for tool calls that finish on game events. Also server instructions, resource templates with completions, real resource subscriptions, per-session log levels and icons.
- **Dual Transport Layers:** Supports standard Server-Sent Events (**SSE** over HTTP) and raw **WebSockets** (configurable in Inspector or via `--mcp-transport`).
- **Dynamic Tool Registry (`notifications/tools/list_changed`):** Fully supports runtime changes to capabilities. Instantly alerts external clients of tool additions or removals to trigger real-time rediscovery.
- **MCP Resources System:** Expose live game variables, configuration sheets, or telemetry via [mcp_resource.gd](file:///home/bogay/workspace/in-game-mcp-godot/addons/mcp_server/core/mcp_resource.gd). Automatically triggers `notifications/resources/list_changed` notifications.
- **Interactive MCP Apps (Visual Telemetry):** Expose interactive HTML/CSS/JS panels (with profile `text/html;profile=mcp-app`). Allows bidirectional tool invocations using parent-window `postMessage` communication.
- **Engine Threading Safety:** Guards the frame execution loop. Ensures all state mutations and scene changes occur safely on the main thread via deferred execution (`.call_deferred()`) or idle frame yielding.
- **Cross-Language Bridging:** Accept C# delegate mappings passed through `Callable.From<T>` and duck-typed node layouts checking for PascalCase (`GetToolName`/`Execute`/`GetUri`) and snake_case (`get_tool_name`/`execute`/`get_uri`) lifecycle hooks.
- **Context Window Protection:** Built-in tools enforce pagination, depth-clipping, and filtering to prevent blowing past the LLM's prompt context limit.
- **Conformance Test Suite Support:** Runs headlessly via `./run_conformance_tests.sh` to validate compliance with the official `@modelcontextprotocol/conformance` test suite.

---

## 📁 File Structure

The workspace includes the automated test script and the plugin code located under [addons/mcp_server/](file:///home/bogay/workspace/in-game-mcp-godot/addons/mcp_server/):

```text
res://
├── run_conformance_tests.sh         # Headless script for conformance testing
├── tests/
│   ├── spec_features_test.mjs       # Checks newer spec features (run by the script above)
│   └── aoe_tasks_test.mjs           # Checks task-capable AoE tools in the real game
├── bin/                             # Optional repo-local Godot binary (git-ignored)
└── addons/mcp_server/
    ├── plugin.cfg                   # Editor plugin descriptor
    ├── mcp_plugin.gd                # Editor plugin registration script
    ├── mcp_server.gd                # Core Autoload managing server loops and connections
    ├── dynamic_mcp_tool.gd          # Wrapper class for dynamic/inline tool lambdas
    ├── dynamic_mcp_resource.gd      # Wrapper class for dynamic/inline resource lambdas
    │
    ├── core/                        # Protocol & Transport Layer
    │   ├── mcp_base_transport.gd    # Abstract transport base
    │   ├── mcp_websocket_transport.gd # WebSocket transport implementation
    │   ├── mcp_sse_transport.gd     # HTTP Server-Sent Events (SSE) transport implementation
    │   ├── mcp_protocol_handler.gd  # JSON-RPC request and handshake controller
    │   ├── mcp_tool.gd              # Base class interface for static script tools
    │   ├── mcp_tool_registry.gd     # Dynamic and static tool manager
    │   ├── mcp_task_store.gd        # In-memory store for MCP tasks (2025-11-25)
    │   ├── mcp_error_codes.gd       # MCPErrorCode: named JSON-RPC error codes
    │   ├── mcp_resource.gd          # Base class interface for static script resources
    │   ├── mcp_resource_registry.gd # Dynamic and static resource manager
    │   └── mcp_command_group.gd     # Base class for custom tool namespaces
    │
    ├── tools/                       # Pre-packaged observability tools
    │   ├── tool_get_tree.gd         # Depth-clipped scene tree scanner
    │   ├── tool_inspect_node.gd     # Property inspector with variant-to-JSON serialization
    │   └── tool_get_metrics.gd      # Engine performance and telemetry reporter
    │
    └── examples/                    # Integration references & Playable demos
        ├── sample_registration.gd   # Standard tool/group/resource registration reference
        ├── CSharpToolExample.cs     # C# decoupled tool example using Godot.Collections
        ├── demo_game.tscn           # Playable 2D RPG Demo Game scene
        ├── demo_game.gd             # 2D RPG gameplay logic & tools
        ├── aoe_demo.tscn            # Playable 2D RTS AoE Demo scene (Multi-agent/Human)
        ├── aoe_demo.gd              # 2D RTS gameplay logic & tools
        ├── mcp_app_demo.tscn        # MCP App demonstration scene
        ├── mcp_app_demo.gd          # Interactive HTML Control Center provider
        ├── card_battle_demo.tscn    # Turn-based card battler scene (phase-scoped tools)
        ├── card_battle_demo.gd      # Card battle rules, phase tool swaps & MCP App table
        ├── visual_novel_demo.tscn   # Visual novel scene (AI co-writer)
        ├── visual_novel_demo.gd     # Story graph, per-node resources & writing tools
        ├── mold_skins/              # Optional MoldGodot visuals (Mold itself is not included)
        ├── conformance_test_runner.tscn # Headless conformance test helper scene
        └── conformance_test_runner.gd # Mock tools/prompts provider for validation
```

---

## 🎮 Playable Demonstration Scenes

This project includes multiple demonstration environments showcasing different paradigms:

### 1. 2D RPG Demo (`demo_game.tscn`)
A classic RPG playground containing a controllable blue Player character, red enemies, and gold coins.
- **Manual controls:** Move with `WASD` or Arrow keys.
- **AI hooks:** Exposes tools to query player state (`get_player_status`), spawn enemies (`spawn_enemy`), teleport (`teleport_player`), give items (`give_item`), and heal (`heal_player`).

### 2. 2D RTS AoE Demo (`aoe_demo.tscn`)
An Age of Empires-style real-time strategy environment illustrating multi-agent and human player coexistence.
- **Manual controls:** Drag-select units to move or mine resources (Wood, Gold, Food). Build Town Centers, Houses, or Barracks.
- **AI hooks:** Exposes RTS tools (`aoe_get_game_state`, `aoe_command_units`, `aoe_spawn_unit`, `aoe_place_building`).
- **Tasks:** Called as a task, `aoe_command_units` finishes when the units arrive or the target is destroyed, and `aoe_spawn_unit` finishes when the trained unit appears. Cancelling the task halts the units or refunds the queued unit.

### 3. MCP Visual App Demo (`mcp_app_demo.tscn`)
Exposes an interactive HTML Visual Control Center.
- **Visuals:** Renders a gorgeous Tailwind CSS real-time telemetry panel inside supporting MCP clients (such as Cursor or Claude).
- **Control Bridge:** Clients load the resource `ui://demo/panel` which contains custom buttons. Clicking buttons calls the `postMessage` API to trigger in-game mutations like `app_demo_spawn` or `app_demo_slowmo`.

### 4. Card Battler Demo (`card_battle_demo.tscn`)
A turn-based deckbuilder ("Lantern Duel") with three fights. The tool list follows the game phase.
- **Manual controls:** Click a card to play it, then click **End Turn**. Pick a reward card after each won fight.
- **AI hooks:** `cards_get_state` is always registered. `cards_play_card` and `cards_end_turn` exist only on the player's turn, `cards_choose_reward` only after a won fight, and `cards_new_run` only after the run ends. Each swap sends `notifications/tools/list_changed`.
- **Resources:** `cards://catalog`, `cards://deck`, and the MCP App `ui://cards/table` (a clickable card table).

### 5. Visual Novel Demo (`visual_novel_demo.tscn`)
A short mystery ("The Dark Lamp at Gull Point") where the AI acts as a co-writer.
- **Manual controls:** Click choices to read the story. Choices that point at unwritten scenes show as "not written yet".
- **AI hooks:** Read and play the story (`vn_get_current`, `vn_choose`, `vn_jump`), list nodes with pagination (`vn_list_nodes`, which also returns `missing_targets`), and write new content (`vn_write_node`, `vn_add_choice`, `vn_add_character`). Seed nodes cannot be overwritten.
- **Resources:** Story nodes are read through the resource template `vn://node/{id}` (node ids complete via `completion/complete`), and clients subscribed to a node get `notifications/resources/updated` when it is rewritten or gains a choice. Also `vn://characters` and `vn://writing-guide`. The story is capped at 60 nodes to protect the context window.

### Optional: MoldGodot visuals

The card battler, visual novel, and AoE demos can draw their art with [Mold](https://dkliao.itch.io/mold), a real-time vector graphics library for Godot by DK Liao (Chosen Concept). Without Mold, the demos run with their plain built-in visuals. The MCP tools work the same either way.

Mold is **not included in this repository**. Its non-commercial license does not allow redistributing the source, so every user must get their own copy:

1. Download the non-commercial GDScript version from https://dkliao.itch.io/mold. Mold needs Godot 4.7 or newer.
2. Extract **only** the `addons/mold/` folder into this project. Do not extract `examples/`: it would land at `res://examples/`, which is not git-ignored.
3. Open the project in the Godot editor once, so Godot imports Mold's shaders and registers its classes.
4. Run a demo. The sidebar then credits Mold, and the log prints `[Mold Skins] Using Mold visuals`.

`addons/mold/` and `MoldGodot-*.zip` are listed in `.gitignore`, so they are never committed. Read Mold's own `LICENSE.md` before you use it. The skin scripts in `examples/mold_skins/` are this project's own code.

---

## 🚀 Installation & Setup

1. Copy the `addons/mcp_server` folder into your Godot project's `addons/` directory.
2. Open your project in the Godot Editor.
3. Navigate to **Project Settings** -> **Plugins** and set **In-Game MCP Server** status to **Enabled**.
4. The addon automatically registers `MCPServer` as a global Autoload singleton.

### Configuration Hierarchy

Server settings are evaluated in the following order of precedence (highest to lowest):

1. **Command-Line Arguments:**
   - `--mcp-transport=WebSocket` or `--mcp-transport=SSE`
   - `--mcp-port=9090`
   - `--mcp-bind-address=127.0.0.1`
   - `--mcp-allowed-hosts=localhost,127.0.0.1`
   - `--mcp-auto-start=true`
   - `--mcp-conformance-mode=true`
2. **Environment Variables:**
   - `MCP_TRANSPORT`
   - `MCP_PORT`
   - `MCP_BIND_ADDRESS`
   - `MCP_ALLOWED_HOSTS`
   - `MCP_AUTO_START`
   - `MCP_CONFORMANCE_MODE`
3. **Project Settings:** Options configured via the Godot Project Settings inspector under `mcp_server/*`.
4. **Script Defaults:** Managed internally by [mcp_server.gd](file:///home/bogay/workspace/in-game-mcp-godot/addons/mcp_server/mcp_server.gd).

---

## 🛠️ Tool & Resource Registration

### 1. Static Script Tools
Extend the [MCPTool](file:///home/bogay/workspace/in-game-mcp-godot/addons/mcp_server/core/mcp_tool.gd) class and implement the lifecycle methods:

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

### 2. Dynamic Lambda Functions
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

#### Tool annotations

| Hint | Meaning | Default |
| :--- | :--- | :--- |
| `readOnlyHint` | The tool does not change the game. | `false` |
| `destructiveHint` | Changes may remove or overwrite state (only when not read-only). | `true` |
| `idempotentHint` | Calling again with the same arguments has no further effect. | `false` |
| `openWorldHint` | The tool reaches outside the game (network, files). | `true` |

#### Structured output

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

#### Tasks (long-running calls)

Some game actions take game time: units walking, a unit training. With **tasks** (spec `2025-11-25`, experimental), the client gets a task ID right away, polls `tasks/get`, and reads the outcome with `tasks/result` once the game says it is done. Older clients keep calling the tool normally.

Opt in with `taskSupport`:

| Value | Meaning |
| :--- | :--- |
| `forbidden` (default) | Never a task. A task request gets `-32601`. |
| `optional` | Clients may call it either way. |
| `required` | Only as a task. A normal call gets `-32601`. |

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

- Tasks live in memory and belong to the session that created them. Other sessions get "Task not found".
- `ttl` is clamped to 10 s – 1 h (default 5 min). A task that is still running when its ttl ends fails, and the tool sees `is_task_active()` turn false.
- If the tool is unregistered or replaced while a task runs (for example on a scene change), the task fails.
- A result with `isError: true` ends the task as `failed`. The server also sends `notifications/tasks/status` on every change.
- `input_required` (asking the user mid-task) is not supported yet.

### 3. Command Groups with Prefixes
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

### 4. C# Decoupled Modules
Because of the server's duck-typing architecture, C# scripts do not need to inherit from `MCPTool`. You must exclusively use `Godot.Collections.Dictionary` and `Godot.Collections.Array` to maintain interop Variant safety:

```csharp
using Godot;
using Godot.Collections;

namespace MCPServer.Examples;

public partial class MyCSGameTool : Node
{
    public string GetToolName() => "get_game_version";
    public string GetDescription() => "Gets current build string.";
    public Dictionary GetInputSchema() => new Dictionary { { "type", "object" } };
    // Optional: GetTitle(), GetAnnotations(), GetOutputSchema()
    public Dictionary GetAnnotations() => new Dictionary { { "readOnlyHint", true } };

    public Dictionary Execute(Dictionary args)
    {
        return new Dictionary
        {
            { "isError", false },
            { "content", new Array { new Dictionary { { "type", "text" }, { "text", "Build version: 1.0.4-beta" } } } }
        };
    }
}
```
**Registration:**
```csharp
var myTool = new MyCSGameTool();
AddChild(myTool);
GetNode("/root/MCPServer").Call("register_tool", myTool);
```

### 5. Registering Resources
You can expose static resource scripts or register dynamic lambda resources:

```gdscript
# Static Resource
var resource_node = MyStaticResource.new()
add_child(resource_node)
MCPServer.register_resource(resource_node)

# Dynamic Resource (Inline callback)
MCPServer.register_dynamic_resource(
    "godot://game/fps",
    "Engine FPS",
    "text/plain",
    "Provides current real-time frames per second.",
    func() -> String:
        return str(Engine.get_frames_per_second()),
    { "title": "FPS", "icons": [MCPServer.make_icon(my_texture.get_image())] }  # optional
)
```

#### Resource templates

One template covers many resources, such as every story node or every unit. Clients find it with `resources/templates/list`, read concrete URIs, and can autocomplete variables with `completion/complete`. Only simple `{name}` variables are supported (RFC 6570 level 1); a variable never spans a `/`.

```gdscript
MCPServer.register_resource_template(
    "game://unit/{id}",
    "Unit",
    "application/json",
    "One unit's state.",
    func(params: Dictionary) -> String:
        return JSON.stringify(units[int(params.id)].to_dict()),
    # Completions: an Array of values (filtered by prefix) or a Callable(prefix) -> Array
    { "id": func(prefix: String) -> Array:
        return units.keys().map(str).filter(func(k): return k.begins_with(prefix)) }
)
```

#### Subscriptions

Clients can `resources/subscribe` to any registered or template URI. Call `notify_resource_updated()` whenever the data behind a resource changes; it is safe to call every frame because updates are rate-limited (250 ms per URI and session) and the last change is always delivered:

```gdscript
func _on_deck_changed() -> void:
    MCPServer.notify_resource_updated("cards://deck")
```

### 6. Server Instructions, Logging and Client Requests

```gdscript
# Shown to the model at initialize: say which tool to call first, what ids mean...
MCPServer.instructions = "Call get_state first. Player 0 is the human."

# Goes only to clients whose logging/setLevel allows "warning"
MCPServer.send_log_message("warning", "Low on gold", "economy")

# Ask the client (elicitation, sampling). Times out after 30 s instead of waiting forever.
var response = await MCPServer.send_client_request(session_id, "elicitation/create", params, 30.0)
if response.has("error") and response.error.code == MCPErrorCode.REQUEST_TIMEOUT:
    pass  # the client never answered; it was sent notifications/cancelled
```

Only the session that was asked can answer a server request; replies from other sessions are ignored.

### Error codes

Use the names in [`MCPErrorCode`](addons/mcp_server/core/mcp_error_codes.gd) (also `MCPServer.ErrorCode`) instead of numbers:

| Constant | Code | When |
| :--- | :--- | :--- |
| `PARSE_ERROR` | -32700 | Invalid JSON. |
| `INVALID_REQUEST` | -32600 | Not a JSON-RPC request, or a batch on a 2025-06-18+ session. |
| `METHOD_NOT_FOUND` | -32601 | Unknown method, or a task request a tool does not allow. |
| `INVALID_PARAMS` | -32602 | Bad parameters, unknown tool or task, invalid cursor. |
| `INTERNAL_ERROR` | -32603 | Unexpected server failure. |
| `RESOURCE_NOT_FOUND` | -32002 | Unknown resource URI (read or subscribe). |
| `SERVER_NOT_INITIALIZED` | -32000 | Request before the initialize handshake. |
| `CONNECTION_CLOSED` | -32000 | A server request ended because the session closed. |
| `REQUEST_TIMEOUT` | -32001 | A server request got no answer in time. |

---

## 📡 Protocol Specification Support

The server negotiates the protocol version during `initialize`. It answers with the client's version if it supports it, otherwise with the latest one (`2025-11-25`):

| Version | Notes |
| :--- | :--- |
| `2025-11-25`, `2025-06-18` | JSON-RPC batches are rejected (removed from the spec). |
| `2025-03-26`, `2024-11-05` | JSON-RPC batches are accepted. |

The HTTP transport (`/sse`) speaks both Streamable HTTP and the legacy HTTP+SSE transport:

- **Streamable HTTP:** `POST /sse` (the first `initialize` gets an `Mcp-Session-Id`), `GET /sse` with the session header for a server-to-client stream, and `DELETE /sse` to end the session. Unknown or ended sessions get `404`, which tells clients to initialize again (for example after the game restarts). An unsupported `MCP-Protocol-Version` header gets `400`.
- **Legacy HTTP+SSE:** `GET /sse` without a session header returns an `endpoint` event, and messages go to `POST /message?sessionId=...`.

The server supports standard JSON-RPC 2.0 frames:

| Method / Notification | Type | Purpose |
| :--- | :--- | :--- |
| `initialize` | Request | Setup handshake, exchange capabilities and protocol versions. |
| `notifications/initialized` | Notification | Inform server that connection is established. |
| `ping` | Request | Keep-alive check. |
| `logging/setLevel` | Request | Sets the minimum log level for this session. |
| `completion/complete` | Request | Completes resource template variables (prompt completions only in conformance mode). |
| `tools/list` | Request | Discovers all available tools and parameters schemas. |
| `tools/call` | Request | Executes a tool using arguments and yields back contents. |
| `notifications/tools/list_changed` | Notification | Broadcasted from server when a tool is added/removed. |
| `resources/list` | Request | Lists all registered observational resources. |
| `resources/read` | Request | Retrieves the contents of a specific resource. |
| `resources/templates/list` | Request | Lists resource templates (`vn://node/{id}`). |
| `resources/subscribe` | Request | Subscribes this session to a resource URI. |
| `resources/unsubscribe` | Request | Removes a subscription to a resource. |
| `notifications/resources/updated` | Notification | Sent to subscribers when `notify_resource_updated()` is called. |
| `notifications/resources/list_changed` | Notification | Broadcasted from server when a resource is added/removed. |
| `prompts/list` | Request | Lists mock validation prompts (in conformance mode). |
| `prompts/get` | Request | Fetches a specific mock prompt (in conformance mode). |
| `notifications/message` | Notification | Server-bound logging streams to clients. |
| `notifications/progress` | Notification | Server-bound process execution updates. |
| `tasks/get` | Request | Status of a task (2025-11-25). |
| `tasks/result` | Request | Waits for a task to finish and returns its tool result. |
| `tasks/list` | Request | The session's tasks, paginated. |
| `tasks/cancel` | Request | Cancels a running task. |
| `notifications/tasks/status` | Notification | Sent from server when a task's status or message changes. |

---

## 🧪 Conformance & Testing

Ensure that all tools adhere strictly to the JSON Schema specification using the built-in conformance runner:

```bash
./run_conformance_tests.sh
```

The script will launch Godot in headless mode, trigger `conformance_mode` to load mockup entities, and execute the official `@modelcontextprotocol/conformance` test suite. It then runs [`tests/spec_features_test.mjs`](tests/spec_features_test.mjs), which checks version negotiation, tool annotations, structured output, batching, the HTTP session lifecycle and tasks with the official SDK client. Finally it starts the AoE demo on port 9091 and runs [`tests/aoe_tasks_test.mjs`](tests/aoe_tasks_test.mjs) against the real game simulation.

The script looks for Godot in this order:

1. `./bin/godot` (repo-local binary)
2. `godot` on `PATH`
3. The `org.godotengine.Godot` flatpak

To use a repo-local binary (for example, inside a sandbox that cannot run flatpak), download the official Linux build into `bin/`:

```bash
mkdir -p bin
# Unzip Godot_v4.x-stable_linux.x86_64.zip from https://godotengine.org/download, then:
mv Godot_v4.x-stable_linux.x86_64 bin/godot
touch bin/._sc_ bin/.gdignore   # self-contained editor data; keep Godot from importing bin/
```

---

## 🔒 Security & Rules of Play

1. **Local Bind:** By default, the socket binds to `127.0.0.1`. Do not expose this server to the open WAN network unless authentication/firewall proxies are layered over the communication port.
2. **Physics/Raw Thread Safety:** Any operations altering scene nodes, modifying instance hierarchies, or loading new packages must call `.call_deferred()` or run on `await get_tree().process_frame` to respect frame stability constraints.
