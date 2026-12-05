# Godot In-Game Model Context Protocol (MCP) Server

A native, high-performance, and event-driven **Model Context Protocol (MCP)** server built inside the Godot 4 engine. This addon exposes the live game state, scene topology, telemetry, visual widgets, and execution hooks to external LLM clients (such as Claude Desktop, Cursor, or custom agents) over Streamable HTTP (the `/sse` endpoint).

This project is inspired by [InGameMCP](https://github.com/yayapipi/InGameMCP), a Unity in-game MCP server.

---

## ✨ Features

- **Current MCP Spec, both eras:** Speaks the stateless **`2026-07-28`** protocol (`server/discover`, per-request `_meta`, `subscriptions/listen`, input requests through `InputRequiredResult`, the **tasks extension**, caching hints, `Mcp-*` header checks) and the session-based `2025-11-25`, `2025-06-18`, `2025-03-26` and `2024-11-05` protocols on the same endpoint. Supports tool titles, behaviour annotations, structured output (`outputSchema` / `structuredContent`) and **tasks** for tool calls that finish on game events. Also server instructions, resource templates with completions, resource subscriptions, log levels and icons.
- **Game-wide tools:** screenshots, simulated input, pause/speed/frame stepping and engine log capture, ready to register. Allowlisted node properties and methods (`expose_property` / `expose_method`) let a model tweak the game without reaching anything else.
- **Agent Skills:** serve `SKILL.md` folders as `skill://` resources with the **skills extension** (`skills/list`, `skills/get`, `resources/directory/read`, SHA-256 digests). Ships a "play-test a Godot game" skill; the demos ship strategy and writing skills.
- **Game events:** the **events extension** (`events/list`, `events/poll`, `events/stream`) delivers game events with filters and resumable cursors; older clients read the same events with the `poll_game_events` tool.
- **Streamable HTTP Transport:** The `SSE` transport serves MCP's Streamable HTTP (plus the older HTTP+SSE endpoints) on `/sse`. A raw **WebSocket** transport still exists but is deprecated: it is not an MCP transport and will be removed in a future major version.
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
│   ├── modern_features_test.mjs     # Checks 2026-07-28 features and the bridges between eras
│   ├── game_tools_test.mjs          # Checks game-wide tools, exposed members and game events
│   ├── vn_input_test.mjs            # Checks the visual novel's input requests and reader waits
│   ├── skills_test.mjs              # Checks skills: digests, dynamic skills, directories, legacy reads
│   ├── mcp_app_test.mjs             # Checks the MCP App demo and the bearer token
│   ├── csharp/compile_check.sh      # Compiles the C# examples against GodotSharp (needs dotnet)
│   ├── webmcp_test.mjs              # Checks the WebMCP JS glue against a mock modelContext
│   ├── godot/webmcp_bridge_test.gd  # Checks the WebMCP bridge helpers headless
│   ├── godot/duck_contract_test.gd  # Checks tools/resources/groups that are not MCPTool (wrong types, Signals)
│   ├── gdextension/build_and_test.sh # Builds the Rust example and checks it in a throwaway project (needs cargo)
│   ├── gdextension_test.mjs         # Checks the Rust tools in both protocol eras
│   └── aoe_tasks_test.mjs           # Checks task-capable AoE tools in the real game
├── examples/gdextension_rust/       # Rust (godot-rust) tools, resource and command group (not in the addon zip)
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
    │   ├── mcp_websocket_transport.gd # WebSocket transport (deprecated)
    │   ├── mcp_webmcp_bridge.gd     # Web exports: tools for the browser's document.modelContext (WebMCP)
    │   ├── mcp_sse_transport.gd     # HTTP Server-Sent Events (SSE) transport implementation
    │   ├── mcp_protocol_handler.gd  # JSON-RPC requests of both protocol eras, handshake, MRTR
    │   ├── mcp_request_context.gd   # One Streamable HTTP request: headers, response stream, status
    │   ├── mcp_tool.gd              # Base class interface for static script tools
    │   ├── mcp_tool_registry.gd     # Dynamic and static tool manager
    │   ├── mcp_task_store.gd        # In-memory store for MCP tasks (2025-11-25 and the tasks extension)
    │   ├── mcp_error_codes.gd       # MCPErrorCode: named JSON-RPC error codes
    │   ├── mcp_event_hub.gd         # Game events: types, ring buffers, cursors, push streams
    │   ├── mcp_exposure.gd          # Allowlist of node properties/methods AI may use
    │   ├── mcp_log_capture.gd       # Logger that keeps recent engine errors/warnings (Godot 4.5+)
    │   ├── mcp_skill_registry.gd    # Agent Skills: SKILL.md folders, digests, directory reads
    │   ├── mcp_variant.gd           # Variant <-> JSON conversion (Vector2 as [x, y], Color ...)
    │   ├── mcp_resource.gd          # Base class interface for static script resources
    │   ├── mcp_resource_registry.gd # Dynamic and static resource manager
    │   └── mcp_command_group.gd     # Base class for custom tool namespaces
    │
    ├── tools/                       # Pre-packaged observability tools
    │   ├── tool_get_tree.gd         # Depth-clipped scene tree scanner
    │   ├── tool_inspect_node.gd     # Property inspector with variant-to-JSON serialization
    │   ├── tool_get_metrics.gd      # Engine performance and telemetry reporter
    │   ├── tool_screenshot.gd       # take_screenshot: downscaled PNG/JPEG of the game frame
    │   ├── tool_simulate_input.gd   # simulate_input: actions, keys, mouse via Input.parse_input_event
    │   ├── tool_time_control.gd     # control_time: pause, speed, step frames
    │   └── tool_get_logs.gd         # get_game_logs: captured errors and warnings, paged
    │
    ├── skills/
    │   └── godot-playtest/          # Agent Skill: how to play-test a game through this server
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
- **Tasks:** Called as a task, `aoe_command_units` finishes when the units arrive or the target is destroyed, `aoe_spawn_unit` when the trained unit appears, and `aoe_place_building` when the building is complete. Cancelling the task halts the units, refunds the queued unit, or removes the site and refunds the wood.
- **Events:** `aoe.unit_trained`, `aoe.building_completed`, `aoe.entity_destroyed` and `aoe.order_failed`, filtered by `{ "owner": <player> }`, through the events extension or `poll_game_events`. Also registers `take_screenshot`, `control_time` and `get_game_logs`.

### 3. MCP Visual App Demo (`mcp_app_demo.tscn`)
Exposes an interactive HTML Visual Control Center. With `MCP_AUTH_TOKEN` set it listens on all interfaces (for example to reach a VM from its host); without one it stays on localhost.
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
- **Asking the reader:** `vn_ask_reader` shows the scene's available choices to the person using the AI client (an input request: elicitation) and takes the one they pick; if the story moved meanwhile, it asks again about the new scene. `vn_wait_for_reader` waits for the in-game reader to click a choice; as a task it waits as long as needed.
- **AI hooks:** Read and play the story (`vn_get_current`, `vn_choose`, `vn_jump`), list nodes with pagination (`vn_list_nodes`, which also returns `missing_targets`), and write new content (`vn_write_node`, `vn_add_choice`, `vn_add_character`). Seed nodes cannot be overwritten.
- **Resources:** Story nodes are read through the resource template `vn://node/{id}` (node ids complete via `completion/complete`), and clients subscribed to a node get `notifications/resources/updated` when it is rewritten or gains a choice. Also `vn://characters`, and the writing guide as the Agent Skill `skill://gull-point/vn-writing/SKILL.md`. The story is capped at 60 nodes to protect the context window.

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

Release archives (GitHub downloads, the Godot Asset Library) contain only `addons/mcp_server`, `LICENSE`, `README.md` and [`CHANGELOG.md`](CHANGELOG.md); `.gitattributes` keeps tests, docs and `project.godot` out. `scripts/package_addon.sh` builds the same zip into `dist/` and checks it. Upgrading from 1.x: see the **Changed** section of the changelog.

### Configuration Hierarchy

Server settings are evaluated in the following order of precedence (highest to lowest):

1. **Command-Line Arguments:**
   - `--mcp-transport=SSE` (default; `WebSocket` is deprecated and logs a warning)
   - `--mcp-port=9090`
   - `--mcp-bind-address=127.0.0.1`
   - `--mcp-allowed-hosts=localhost,127.0.0.1`
   - `--mcp-auto-start=true`
   - `--mcp-conformance-mode=true`
   - `--mcp-auth-token=<secret>`
2. **Environment Variables:**
   - `MCP_TRANSPORT`
   - `MCP_PORT`
   - `MCP_BIND_ADDRESS`
   - `MCP_ALLOWED_HOSTS`
   - `MCP_AUTO_START`
   - `MCP_CONFORMANCE_MODE`
   - `MCP_AUTH_TOKEN` (preferred for the token: it stays out of the project files, and unlike `--mcp-auth-token=` it does not show up in the process list, e.g. `ps aux`)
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

### Quality-of-life APIs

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
`./tests/csharp/compile_check.sh` compiles every `.cs` file under `addons/mcp_server` against GodotSharp from NuGet (no .NET editor build needed; `./run_conformance_tests.sh` runs it when `dotnet` is installed).

**Registration:**
```csharp
var myTool = new MyCSGameTool();
AddChild(myTool);
GetNode("/root/MCPServer").Call("register_tool", myTool);
```

### 5. GDExtension Modules (Rust, C++)
Tools, resources and command groups are found by method name, so a GDExtension class works the same way as a C# one. Export these methods (`#[func]` in godot-rust, `ClassDB::bind_method` in godot-cpp):

| Kind | Required | Optional |
| --- | --- | --- |
| Tool | `get_tool_name() -> String`, `execute(args: Dictionary) -> Dictionary` (or a `Signal`, see below) | `get_description`, `get_title`, `get_input_schema`, `get_output_schema`, `get_annotations` (Dictionary), `get_task_support` (`"forbidden"`, `"optional"`, `"required"`), `get_icons` (Array) |
| Resource | `get_uri() -> String`, `read() -> String \| Dictionary \| PackedByteArray` (or a `Signal`) | `get_name`, `get_mime_type`, `get_description` |
| Command group | `get_tools() -> Array` of tools | a `prefix` property (or `get_prefix()`) |
| Function tool | `register_function(name, desc, schema, Callable(obj, "method"), {}, options)` | |

PascalCase names (`GetToolName`, `Execute`) work too. Rules:

- **Variants only.** Arguments and results are `Dictionary`, `Array`, `String`, numbers and `bool` (JSON numbers arrive as floats). A hook that returns the wrong type falls back to its default with one error in the log; a non-Dictionary `execute` result becomes a tool error.
- **Long-running tools return a `Signal`.** The server awaits it; emit it once with the result Dictionary. Use one object per call, so concurrent calls get their own signal, and emit it with `call_deferred`: the server resumes right away and calls back into your tool. Poll `MCPServer.is_task_active(task_id)` (with `get_task_id(args)`) and stop when it turns false. Without a task, answer at once (see [Tasks](#tasks-long-running-calls)).
- **Asking the user:** return `MCPServer.input_required(requests, state)` and read `get_input_response(args, key)` / `get_request_state(args)` on the next call. These are plain calls that work in both protocol eras. (`request_input()` is a GDScript coroutine and cannot be awaited from Rust or C++.)
- **Threads:** call the server and touch nodes on the main thread only; send results from worker threads back with `call_deferred`.
- **Never put a `.gdextension` file into a project unless you ship the library with it.** Godot loads every `.gdextension` it finds and logs errors on every start when the library is missing.

[`examples/gdextension_rust/`](examples/gdextension_rust/) is a godot-rust 0.5.6 crate with one of each: a read-only tool with an `outputSchema`, a countdown that runs as a task, a tool that asks for input, a `rust://stats` resource, a command group and two function tools. `RustMcpRegistrar` registers them in `ready()` and removes them in `exit_tree()`:

```rust
#[godot_api]
impl RustStatsTool {
    #[func] fn get_tool_name(&self) -> GString { "rust_stats".into() }
    #[func] fn get_annotations(&self) -> VarDictionary { vdict! { "readOnlyHint" => true } }
    #[func] fn execute(&self, _args: VarDictionary) -> VarDictionary {
        vdict! { "structuredContent" => &self.stats.bind().to_dict() }
    }
}
// In the registrar's ready():
let mut server = self.base().get_node_as::<Node>("/root/MCPServer");
server.call("register_tool", &[RustStatsTool::new_gd().to_variant()]);
```

To use it, build the crate (`cargo build --release` in `examples/gdextension_rust/`), copy the library into your project and add a `.gdextension` file:

```ini
[configuration]
entry_symbol = "gdext_rust_init"
compatibility_minimum = 4.5
reloadable = false

[libraries]
linux.x86_64 = "res://bin/librust_mcp_example.so"
windows.x86_64 = "res://bin/rust_mcp_example.dll"
macos = "res://bin/librust_mcp_example.dylib"
```

Then add a `RustMcpRegistrar` node to a scene. [`tests/gdextension/build_and_test.sh`](tests/gdextension/build_and_test.sh) does this in a throwaway project under `.tmp/` and runs [`tests/gdextension_test.mjs`](tests/gdextension_test.mjs) against it (skipped without `cargo`).

### 6. Registering Resources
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

### 7. Server Instructions, Logging and Progress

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

#### Asking the client (input required)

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

#### Header parameters (`x-mcp-header`)

On `2026-07-28` Streamable HTTP, a tool parameter can be mirrored into an `Mcp-Param-{Name}` header so proxies can route on it. Add `"x-mcp-header": "Region"` to a string, integer or boolean property that sits directly under `properties`. The server checks that the header matches the argument. Tools with an invalid annotation (bad name, wrong type, duplicate, inside `items` or `anyOf`) are refused at registration with an error, because clients would silently hide them.

### 8. Game-Wide Tools

Ready-made tools in [`addons/mcp_server/tools/`](addons/mcp_server/tools/). Add them as nodes and register them like any `MCPTool`:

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

#### Exposed members

Let a model read and change chosen values without giving it the whole scene:

```gdscript
MCPServer.expose_property($Player, "speed")                 # read and write
MCPServer.expose_property($Player, "health", false)         # read only
MCPServer.expose_method($Spawner, "spawn_wave", "Starts the next enemy wave.")
```

The first call registers `list_exposed` (paths, values, types, method arguments), `set_exposed_property` and `call_exposed_method`. Values are converted with the property's or argument's declared type (`[x, y]` for `Vector2`, `"#rrggbb"` for `Color`), wrong types are refused, and changes happen on the next frame. Anything not exposed is refused. Freed nodes drop out on their own; `unexpose_node(node)` removes one early.

#### Game events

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

### 9. Agent Skills

[Agent Skills](https://agentskills.io/specification) teach a model how to use your game: which tool to call first, a strategy, a test routine. A skill is a folder with a `SKILL.md` (YAML frontmatter with `name` and `description`, then Markdown) and optional supporting files:

```text
res://addons/mcp_server/examples/skills/aoe-strategy/
└── SKILL.md
res://addons/mcp_server/skills/godot-playtest/
├── SKILL.md
└── references/report-template.md
```

```gdscript
MCPServer.register_skill_directory("res://addons/mcp_server/skills/godot-playtest")   # skill://godot-playtest/SKILL.md
MCPServer.register_skill_directory("res://my_game/skills/boss-guide", "my-game")      # skill://my-game/boss-guide/SKILL.md
MCPServer.register_skills_in("res://my_game/skills", "my-game")                      # every subfolder with a SKILL.md
MCPServer.register_skill("my-game", { "SKILL.md": text, "notes.md": more_text })     # from memory
MCPServer.register_dynamic_skill("my-game", func(): return { "SKILL.md": build_text() })  # rebuilt on every read
MCPServer.unregister_skill("my-game/boss-guide")
```

- The folder name must equal the frontmatter `name` (lowercase letters, digits, single hyphens, max 64). Invalid skills are refused with an error. Frontmatter supports one-line values, quoted strings, and one level of nesting such as `metadata:`.
- Files are read and SHA-256 digested at registration; limits are 512 files and 16 MiB per skill. Dynamic skills are listed with `resources: "dynamic"` (no digests), so some clients will not load them.
- `2026-07-28` clients get `skills/list`, `skills/get` and `resources/directory/read`. Every client can read the files with `resources/read`, and each `SKILL.md` is in `resources/list`. Point to skills from your `instructions`, as the demos do.
- **Exports:** `.md` files are not resources, so Godot leaves them out of exported games. Add `*.md` (and your other skill file types) to the export preset's *Filters to export non-resource files* (`include_filter`).

### Error codes

Use the names in [`MCPErrorCode`](addons/mcp_server/core/mcp_error_codes.gd) (also `MCPServer.ErrorCode`) instead of numbers:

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

---

## 📡 Protocol Specification Support

The server is **dual-era**: it serves both protocol generations on the same endpoint and picks per request.

- **Stateless (`2026-07-28`):** a request whose `params._meta` carries `io.modelcontextprotocol/protocolVersion` (or whose `MCP-Protocol-Version` header names a non-legacy version) is served without a session. `server/discover` lists `supportedVersions: ["2026-07-28"]`. Every request must carry the version and `io.modelcontextprotocol/clientCapabilities` in `_meta` (else `-32602`, HTTP 400), and on HTTP the `MCP-Protocol-Version`, `Mcp-Method` and `Mcp-Name` headers (else `-32020`). Results carry `resultType`, `serverInfo` in `_meta`, and `ttlMs`/`cacheScope` on lists and reads. Removed methods (`initialize`, `ping`, `logging/setLevel`, `resources/subscribe`, `tasks/result`, `tasks/list`) get `-32601` with HTTP 404.
- **Session-based (`2025-11-25` and older):** `initialize` negotiates the version. The server answers with the client's version if it supports it, otherwise with `2025-11-25`:

| Version | Notes |
| :--- | :--- |
| `2025-11-25`, `2025-06-18` | JSON-RPC batches are rejected (removed from the spec). |
| `2025-03-26`, `2024-11-05` | JSON-RPC batches are accepted. |

The HTTP transport (`/sse`) speaks Streamable HTTP for both eras and the old HTTP+SSE transport:

- **Streamable HTTP, `2026-07-28`:** every message is a `POST /sse`. The response is JSON, or an SSE stream when the server sends progress or logs first. Closing that stream cancels the request. `subscriptions/listen` keeps its stream open (with keep-alive comments) for the notifications the client asked for.
- **Streamable HTTP, sessions:** `POST /sse` (the first `initialize` gets an `Mcp-Session-Id`), `GET /sse` with the session header for a server-to-client stream, and `DELETE /sse` to end the session. Unknown or ended sessions get `404`, which tells clients to initialize again (for example after the game restarts). An unsupported `MCP-Protocol-Version` header gets `400`.
- **Legacy HTTP+SSE:** `GET /sse` without a session header returns an `endpoint` event, and messages go to `POST /message?sessionId=...`.
- **WebSocket** (deprecated, not an MCP transport) and WebMCP in web exports use the session-based protocol; stateless requests work there too, except `subscriptions/listen`.

The server supports standard JSON-RPC 2.0 frames:

| Method / Notification | Type | Purpose |
| :--- | :--- | :--- |
| `server/discover` | Request | `2026-07-28`: supported versions, capabilities, instructions. |
| `subscriptions/listen` | Request | `2026-07-28`: opens a notification stream (`toolsListChanged`, `resourcesListChanged`, `resourceSubscriptions`, `taskIds`). |
| `notifications/subscriptions/acknowledged` | Notification | First message on a listen stream: the filter the server honors. |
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
| `tasks/get` | Request | Status of a task. With the `2026-07-28` extension it also inlines the result, the error or the pending input requests. |
| `tasks/update` | Request | `2026-07-28` extension: answers a task's input requests. |
| `tasks/result` | Request | `2025-11-25`: waits for a task to finish and returns its tool result. |
| `tasks/list` | Request | `2025-11-25`: the session's tasks, paginated. |
| `tasks/cancel` | Request | Cancels a running task. |
| `notifications/tasks/status` | Notification | `2025-11-25`: sent when a task's status or message changes. |
| `notifications/tasks` | Notification | `2026-07-28` extension: the same, on listen streams that asked for the task. |
| `skills/list` | Request | Skills extension: every skill with its frontmatter and file digests. |
| `skills/get` | Request | Skills extension: one skill entry by its `SKILL.md` URI. |
| `resources/directory/read` | Request | Skills extension: direct children of a `skill://` directory. |
| `events/list` | Request | Events extension: event types with input and payload schemas. |
| `events/poll` | Request | Events extension: events after a cursor (filtered by arguments). |
| `events/stream` | Request | Events extension: push stream of events, heartbeats and gap notices. |
| `notifications/events/list_changed` | Notification | Event types changed (listen streams with `eventsListChanged`). |

---

### Web exports (WebMCP)

In a Web export there is no socket server. When `webmcp` is on (the default) and the browser offers [WebMCP](https://webmachinelearning.github.io/webmcp/) (`document.modelContext`), the registered tools are offered to the browser's agent instead:

- Tools keep their name, title, description, input and output schemas; `readOnlyHint` and `destructiveHint` become WebMCP's `readOnlyHint` and `consequentialHint`.
- The tool list stays in sync: added, changed and removed tools are (un)registered as they change (removal aborts the registration signal).
- Calls run on the next frame through the same protocol handler as other transports. Tools with an `outputSchema` return their `structuredContent`; others return the whole tool result so the agent can read error text. Cancelling an execution in the browser rejects it at once.
- Not available over WebMCP: resources, prompts, skills, events, tasks (task-only tools are left out) and input requests (those tools return an error).

This repository has no web export templates, so the bridge is tested without a browser: [`tests/webmcp_test.mjs`](tests/webmcp_test.mjs) runs the JS glue against a mock `modelContext` that follows the spec, and [`tests/godot/webmcp_bridge_test.gd`](tests/godot/webmcp_bridge_test.gd) checks the GDScript side.

---

## 🧪 Conformance & Testing

Ensure that all tools adhere strictly to the JSON Schema specification using the built-in conformance runner:

```bash
./run_conformance_tests.sh
```

The script will launch Godot in headless mode, trigger `conformance_mode` to load mockup entities, and execute the official `@modelcontextprotocol/conformance` test suite. It runs it twice: the stable release for the session-based protocols, and the pre-release (installed as `conformance-next`) with `--requirements 2026-07-28`, which also covers input requests and the tasks extension. [`tests/modern_features_test.mjs`](tests/modern_features_test.mjs) adds checks for listen streams, logs and progress on response streams, cancellation, signed state and the bridge that lets older clients answer input requests. [`tests/game_tools_test.mjs`](tests/game_tools_test.mjs) checks the game-wide tools, exposed members and the events extension, [`tests/skills_test.mjs`](tests/skills_test.mjs) checks skills (the three `sep-2640-skills-*` conformance scenarios also run), and [`tests/vn_input_test.mjs`](tests/vn_input_test.mjs) runs the visual novel on port 9092 to check input requests in both eras and waiting for the reader. It then runs [`tests/spec_features_test.mjs`](tests/spec_features_test.mjs), which checks version negotiation, tool annotations, structured output, batching, the HTTP session lifecycle and tasks with the official SDK client. Finally it starts the AoE demo on port 9091 and runs [`tests/aoe_tasks_test.mjs`](tests/aoe_tasks_test.mjs) against the real game simulation.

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

1. **Local Bind:** By default, the socket binds to `127.0.0.1` and only accepts `localhost` Host/Origin headers (DNS-rebinding protection). Do not expose this server to the open WAN network.
2. **Bearer token:** Set `MCP_AUTH_TOKEN` (or `auth_token`) and every HTTP request must send `Authorization: Bearer <token>`; others get `401`. Always set one when `bind_address` is not a loopback address (the server warns otherwise). The MCP App demo only listens on `0.0.0.0` when a token is set. The deprecated WebSocket transport cannot check tokens and refuses to start with one. Clients pass the header in their config:
   - Claude Code (`.mcp.json`): `"headers": { "Authorization": "Bearer ${MCP_AUTH_TOKEN}" }` (read from the environment), or `claude mcp add --transport http godot-mcp <url> --header "Authorization: Bearer $MCP_AUTH_TOKEN"`.
   - VS Code (`.vscode/mcp.json`): `"headers": { "Authorization": "Bearer ${input:godot-mcp-token}" }` with a matching `"inputs": [{ "id": "godot-mcp-token", "type": "promptString", "password": true }]`.
   The configs in this repository leave the header out, because the local default runs without a token.

   This is a static token, not OAuth. The MCP spec makes authorization optional; its full form (OAuth 2.1 with RFC 9728 protected-resource metadata and audience-bound tokens) is not supported and not planned: Godot's `Crypto` cannot verify ECDSA-signed JWTs, and a game addon does not need an authorization server. The server sends no `resource_metadata`, so OAuth-aware clients do not start an OAuth flow.
3. **Physics/Raw Thread Safety:** Any operations altering scene nodes, modifying instance hierarchies, or loading new packages must call `.call_deferred()` or run on `await get_tree().process_frame` to respect frame stability constraints.
