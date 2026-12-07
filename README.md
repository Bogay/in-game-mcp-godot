# Godot In-Game Model Context Protocol (MCP) Server

A native, high-performance, and event-driven **Model Context Protocol (MCP)** server built inside the Godot 4 engine. This addon exposes the live game state, scene topology, telemetry, visual widgets, and execution hooks to external LLM clients (such as Claude Desktop, Cursor, or custom agents) over Streamable HTTP on `/mcp`.

This project is inspired by [InGameMCP](https://github.com/yayapipi/InGameMCP), a Unity in-game MCP server.

---

## ✨ Features

- **Current MCP spec:** the stateless `2026-07-28` protocol and the session-based `2025-11-25` to `2024-11-05` protocols on one endpoint, checked by the official conformance suite. See [Protocol support](addons/mcp_server/docs/protocol.md).
- **Tools and resources from GDScript, C#, Rust or C++:** `register_method()` builds the schema from a method signature. Also tasks for calls that end on game events, input requests, structured output and live tool-list changes.
- **Game-wide tools:** screenshots, simulated input, time control, engine logs and allowlisted node access.
- **Events, skills and MCP Apps:** push game events to the client, teach the model with `SKILL.md` folders, and show HTML panels in the client.
- **Safe for the game:** mutations run on the main thread, topology tools page their output, and a read-only mode or a bearer token limits what a client can do.

---

## 📁 Repository Layout

| Path | What it holds |
| :--- | :--- |
| [`addons/mcp_server/`](addons/mcp_server/) | The addon. `mcp_server.gd` is the `MCPServer` Autoload, `core/` has the protocol, transports and registries, `tools/` has the ready-made game-wide tools, `skills/` has the `godot-playtest` skill, `debug/` has the activity overlay and `docs/` has the usage guides. Copy only this folder into your project. |
| [`addons/mcp_server/examples/`](addons/mcp_server/examples/) | Playable demo scenes, `sample_registration.gd`, the C# example, demo skills and the optional Mold skins. |
| [`examples/gdextension_rust/`](examples/gdextension_rust/) | Rust (godot-rust) example crate. It is not in the addon zip. |
| [`tests/`](tests/) | Feature checks that `run_conformance_tests.sh` runs. |
| [`scripts/`](scripts/) | Release packaging, the MCP Inspector launcher and the sample AoE agents. |
| [`docs/`](docs/) | Design notes and implementation plans. |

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

### Quick start

Register a tool from any node in your game:

```gdscript
func _ready() -> void:
    MCPServer.register_method(self, "heal_player", {
        "description": "Heals the player.",
        "params": { "amount": { "minimum": 1, "description": "HP to restore." } },
        "annotations": { "destructiveHint": false },
        "owner": self,   # unregistered when this node leaves the tree
    })

func heal_player(amount: int = 10) -> String:
    player.health += amount
    return "Healed %d HP." % amount
```

Run the game, then point your MCP client at `http://127.0.0.1:9090/mcp`, for example `claude mcp add --transport http godot-mcp http://127.0.0.1:9090/mcp`.

---

## 📖 Documentation

| Guide | What it covers |
| :--- | :--- |
| [Configuration](addons/mcp_server/docs/configuration.md) | Command-line flags, environment variables and project settings. |
| [Tools](addons/mcp_server/docs/tools.md) | Script tools, `register_method`, lambdas, QoL APIs, annotations, structured output, tasks, command groups, logs, progress, input requests, error codes. |
| [Resources](addons/mcp_server/docs/resources.md) | Static and dynamic resources, templates, subscriptions. |
| [C# and GDExtension](addons/mcp_server/docs/other-languages.md) | Tools from C#, Rust and C++. |
| [Game-wide tools and events](addons/mcp_server/docs/game-tools.md) | Screenshots, input, time control, logs, exposed members, game events. |
| [Agent Skills](addons/mcp_server/docs/skills.md) | Serving `SKILL.md` folders. |
| [Protocol support](addons/mcp_server/docs/protocol.md) | Protocol versions, transports, methods, WebMCP. |
| [Testing](addons/mcp_server/docs/testing.md) | Conformance suites and feature checks. |

---

## 🔒 Security & Rules of Play

1. **Local Bind:** By default, the socket binds to `127.0.0.1` and only accepts `localhost` Host/Origin headers (DNS-rebinding protection). Do not expose this server to the open WAN network.
2. **Bearer token:** Set `MCP_AUTH_TOKEN` (or `auth_token`) and every HTTP request must send `Authorization: Bearer <token>`; others get `401`. Always set one when `bind_address` is not a loopback address (the server warns otherwise). The MCP App demo only listens on `0.0.0.0` when a token is set. The deprecated WebSocket transport cannot check tokens and refuses to start with one. Clients pass the header in their config:
   - Claude Code (`.mcp.json`): `"headers": { "Authorization": "Bearer ${MCP_AUTH_TOKEN}" }` (read from the environment), or `claude mcp add --transport http godot-mcp <url> --header "Authorization: Bearer $MCP_AUTH_TOKEN"`.
   - VS Code (`.vscode/mcp.json`): `"headers": { "Authorization": "Bearer ${input:godot-mcp-token}" }` with a matching `"inputs": [{ "id": "godot-mcp-token", "type": "promptString", "password": true }]`.
   The configs in this repository leave the header out, because the local default runs without a token.

   This is a static token, not OAuth. The MCP spec makes authorization optional; its full form (OAuth 2.1 with RFC 9728 protected-resource metadata and audience-bound tokens) is not supported and not planned: Godot's `Crypto` cannot verify ECDSA-signed JWTs, and a game addon does not need an authorization server. The server sends no `resource_metadata`, so OAuth-aware clients do not start an OAuth flow.
3. **Physics/Raw Thread Safety:** Any operations altering scene nodes, modifying instance hierarchies, or loading new packages must call `.call_deferred()` or run on `await get_tree().process_frame` to respect frame stability constraints.
