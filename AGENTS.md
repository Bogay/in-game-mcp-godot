# AGENTS.md - In-Game Model Context Protocol (MCP) Server

This document defines the architecture, technical stack, file structural guidelines, and rigid coding conventions for the in-game MCP Server implementation in Godot 4. All AI agents altering or expanding this codebase must strictly adhere to these patterns.

---

## 1. Project Overview & Goals

The objective of this project is to build a high-performance, low-latency, and event-driven **Model Context Protocol (MCP)** server natively inside the Godot 4 engine. This server exposes the live game state, scene topology, telemetry, visual widgets, and execution hooks to external LLM clients (such as Claude or Cursor) via local Streamable HTTP on `/mcp`.

### Core Goals:
* **Observability:** Allow external AI agents to discover, query, and map the runtime engine state safely without blowing past LLM context boundaries.
* **Controlled Mutation:** Provide real-time state mutation and method invocation that honors the engine's frame-lifecycle and threading rules.
* **Modularity:** Maintain a lightweight, decoupled system where developers can add or remove AI tools and resources with minimal boilerplate.
* **Cross-Language Support:** Allow seamless tool and resource definitions from both GDScript and C# codebases.
* **Visual Telemetry (MCP Apps):** Support iframe-embedded HTML pages inside client applications for rich interactive visual widgets.

---

## 2. Target Technical Stack

* **Game Engine:** Godot 4.x (Standard or .NET/Mono Edition)
* **Languages:** GDScript 2.0 & C#
* **Network Transport Layer:** Streamable HTTP on `/mcp` (the `HTTP` transport, `TCPServer`; `SSE` is its old name). The old HTTP+SSE transport and the `/sse` path are deprecated (removed in 3.0): keep them working, but use `/mcp` everywhere else. The raw WebSocket transport (`WebSocketPeer`) is deprecated: it is not an MCP transport. Keep it running for existing projects, but add no new features or fixes to it beyond that; new features only need to work over HTTP (and WebMCP where possible).
* **Wire Protocol:** JSON-RPC 2.0 compliant payload handling via UTF-8 string/buffer conversions.

---

## 3. System Architecture & Component Design

The server utilizes a decoupled architecture routing requests to specialized registries managed by the main Autoload singleton.

```
[External AI Client] <--- Standard I/O / Network ---> [Transport Layer (HTTP / WS)]
                                                             |
                                                             v
                                                 +-----------------------+
                                                 |  MCPServer (Autoload) |
                                                 +-----------------------+
                                                             |
                                            +----------------+----------------+
                                            v                                 v
                                 +-----------------------+         +-----------------------+
                                 |     Tool Registry     |         |   Resource Registry   |
                                 +-----------------------+         +-----------------------+
                                            |                                 |
                          +-----------------+-----------------+             +-+---------+
                          v                 v                 v             v           v
                   +------------+    +------------+    +------------+  +---------+  +---------+
                   | Static Node|    |   Dynamic  |    |  C# Decoup.|  | Static  |  | Dynamic |
                   | Tools (GD) |    | Lambdas/Fn |    | Tools (.NET)|  | Resource|  | Lambda  |
                   +------------+    +------------+    +------------+  +---------+  +---------+
```

### Key Capabilities Required:
1. **Dynamic Toolsets and Resources (`list_changed`):** The server must support runtime changes to its capabilities. When context shifts, tools or resources are added/removed, and a JSON-RPC notification (`notifications/tools/list_changed` or `notifications/resources/list_changed`) without an `id` field must immediately alert the client to trigger re-discovery.
2. **First-Class Functions (`Callable` Wrapper):** Thin wrapper classes (`DynamicMCPTool` and `DynamicMCPResource`) handle registering capabilities on-the-fly using GDScript Lambdas to avoid writing explicit files for simple bindings.
3. **Cross-Language Bridging:** The server must accept C# delegate mappings passed through `Callable.From<T>` or read decoupled node schemas via duck-typing logic checking for standard lifecycle hooks in both PascalCase and snake_case.
4. **Interactive App Integration:** Allow attaching metadata UI links to tools and registering HTML pages with MIME type `text/html;profile=mcp-app` to display visual controls inside the LLM client.

---

## 4. Specific Coding Standards & Constraints

### A. Engine Threading Safety (The Execution Rule)
* **Constraint:** AI network polling occurs asynchronously or in a non-blocking loop. Any operations altering node states, instantiating objects, editing tree layouts, or switching scenes **MUST NOT** execute during a background thread slice.
* **Standard:** Wrap all active mutators, logic hooks, or scene changes inside a `.call_deferred()` invocation or yield to the next idle frame using `await get_tree().process_frame` to respect frame stability constraints.

### B. Serialization and Strict Data Typing
* **Constraint:** GDScript engine-specialized data types (`Vector2`, `Vector3`, `Transform2D`, `Color`) cannot be serialized directly by standard JSON engines.
* **Standard:**
  * Every tool's input schema must conform to explicit, structured JSON parameters.
  * Run `./tests/csharp/compile_check.sh` after changing any `.cs` file; the .NET editor is not needed.
  * When writing tools in **C#**, you **MUST NOT** use generic C# types (`System.Collections.Generic.Dictionary`). You must exclusively use `Godot.Collections.Dictionary` and `Godot.Collections.Array` to maintain native Variant compliance over the interop layer.

### C. Guarding the Context Window
* **Constraint:** Exposing the entire game configuration tree layout will immediately cause an LLM context overflow or network stutter.
* **Standard:** Any tool querying topology must enforce pagination, depth-clipping, or regional spatial/group filters (e.g., limiting object collection inspection to specific ranges or node types).

### D. Strict Conformance Testing & Schema Validity
* **Constraint:** The official `@modelcontextprotocol/conformance` test suite strictly validates that all registered tools advertise a valid JSON Schema object. Tool schemas cannot be empty dictionaries (`{}`) and must specify at least `"type": "object"`.
* **Standard:**
  * When declaring custom tools, ensure `get_input_schema()` returns a dictionary with `"type": "object"`.
  * The server provides safety fallback normalization on registry paths to guarantee conformance for empty or partial user-provided schemas.
  * Run the conformance suite locally with `./run_conformance_tests.sh` to ensure any changes are fully compliant before submitting.
  * Give every new tool `annotations`. Tools that only read state must set `"readOnlyHint": true`; tools that delete or overwrite state must leave `destructiveHint` at its default (`true`).
  * If a tool declares an `outputSchema`, every successful result must carry matching `structuredContent`.
  * Keep `SUPPORTED_PROTOCOL_VERSIONS` in `mcp_protocol_handler.gd` in sync with features: only list a version once its MUST requirements are met.
  * Never write JSON-RPC error codes as numbers. Use `ErrorCode.*` from `core/mcp_error_codes.gd` (core scripts `preload` it; game code may use `MCPErrorCode`). Add new codes there with a comment saying who defines them.
  * When a resource's data changes, call `MCPServer.notify_resource_updated(uri)`. Prefer one resource template over many per-item resources.

### E. Optional MoldGodot Visuals (Never Redistribute)
* **Constraint:** [Mold](https://dkliao.itch.io/mold) is a non-commercial, proprietary library. Its license forbids distributing its source, its examples, or anything derived from them.
* **Standard:**
  * Never commit `addons/mold/`, the Mold zip, or code copied or adapted from Mold's examples. Write all Mold drawing code from scratch.
  * Demos must run without Mold. Only `examples/mold_skins/mold_skins.gd` may load a skin script, at runtime. Never `preload` a skin, and never use a Mold class name in a demo script.
  * Skin scripts have no `class_name`. Demos call them through duck-typed methods and keep their plain visuals as the fallback.
  * When Mold is loaded, show its credit in game (`MoldSkins.make_credit_label()`).

### F. Example Visuals
* **Standard:** Before changing how a demo looks or moves, read [`examples/VISUAL_GUIDELINES.md`](addons/mcp_server/examples/VISUAL_GUIDELINES.md). It covers game-event signals, skin hooks, node tree rules, palette, motion, effects and the testing checklist.

### G. Tasks (Long-Running Tool Calls)
* **Constraint:** A task's `execute()` keeps running across frames after the client got its task ID. The game can change under it: units die, scenes unload, the client cancels.
* **Standard:**
  * Only mark a tool `taskSupport: "optional"` or `"required"` when it has a real game-side end (arrival, training done, fight over). Standing orders finish at once.
  * Without a task (`MCPServer.get_task_id(args) == ""`), keep the old immediate behaviour.
  * Mutate state only after `await get_tree().process_frame` (Execution Rule), then wait with `await get_tree().physics_frame` or game signals.
  * Check `MCPServer.is_task_active(task_id)` every iteration. When it turns false, undo or stop the game-side work (halt units, refund queues) and return.
  * Re-check that game objects still exist (`is_instance_valid`) after every `await`.
  * Disconnect any signal you connected for the task before returning.
  * To wait for the user inside a task, `await MCPServer.request_input(args, requests)`. Do not call `send_client_request` from tools.
  * Tool errors stay tool errors (`isError`). Use `MCPServer.protocol_error(code, ...)` only for protocol failures; in the 2026-07-28 tasks extension that ends the task as `failed`.

### H. Two Protocol Eras on One Endpoint
* **Constraint:** The server speaks the stateless 2026-07-28 protocol and the session-based 2025-11-25 (and older) protocols at the same time. Stateless requests have no session, no server->client requests and no broadcast stream.
* **Standard:**
  * Keep the legacy wire output unchanged. Both conformance runs in `./run_conformance_tests.sh` (stable for legacy, `conformance-next` with `--requirements 2026-07-28`) must pass, plus `tests/modern_features_test.mjs`.
  * Tools ask the client for input with `return MCPServer.input_required(requests, state)` and read answers with `get_input_response(args, key)` / `get_request_state(args)`. Only ask for what `client_supports(args, ...)` allows. The server bridges this to server->client requests for legacy clients.
  * Pass the tool's `args` to `send_log_message(level, data, logger, args)`. Use `send_progress(args._meta.progressToken, ...)`. Long synchronous tools check `MCPServer.is_request_active(args)` (a closed response stream cancels a 2026-07-28 call).
  * Never treat `args._meta.session_id` as always set: it is `""` for 2026-07-28 calls.
  * `x-mcp-header` only on string, integer or boolean properties directly under `properties`; the registry refuses other tools.
  * Use the named codes `HEADER_MISMATCH`, `MISSING_REQUIRED_CLIENT_CAPABILITY` and `UNSUPPORTED_PROTOCOL_VERSION` (`MCPErrorCode`) for 2026-07-28 errors.

### I. Game-Wide Tools, Exposed Members and Events
* **Constraint:** Tools that act on the whole game (input, time, node access) can break any scene, and events can flood a client.
* **Standard:**
  * Never add a tool that sets arbitrary properties or calls arbitrary methods. Use `MCPServer.expose_property` / `expose_method` for the members a scene allows.
  * Convert JSON values with `core/mcp_variant.gd` (`to_json`, `from_json` by declared type). Refuse what does not convert.
  * Emit events from the game-event signals (VISUAL_GUIDELINES §2.2), not from tool code. Keep payloads to ids, types, owners and positions; tools give the details.
  * Unregister a scene's event types and tools in `_exit_tree`.

### K. GDExtension (Rust, C++) Tools
* **Contract:** The registries call user objects by method name only (snake_case or PascalCase). Never add `is MCPTool`, `get_script()` or class-name checks on the registration or call paths. Every duck call goes through the type-checked helpers in `core/mcp_tool_registry.gd` (`ProxyMCPTool.duck_call`, `run_execute`) or `_duck` in the resource registry.
* **Values:** Only Variant types cross the boundary (`Dictionary`, `Array`, `String`, numbers, `bool`), as for C#.
* **Async:** Long-running GDExtension tools return a `Signal` emitted once with a Dictionary, one object (and signal) per call, emitted through `call_deferred`. Input requests use `input_required` / `get_input_response` / `get_request_state`, never `request_input` (a GDScript coroutine).
* **Threads:** No GDExtension thread calls the server or touches nodes; results go back through `call_deferred`.
* **Projects:** Never commit a `.gdextension` file into the main project. The Rust crate stays in `examples/gdextension_rust/` (with `.gdignore`, export-ignored); its test builds a throwaway project in `.tmp/`.

### J. Agent Skills
* **Constraint:** Skills reach the model as instructions, and clients verify them by digest.
* **Standard:**
  * Keep game knowledge (strategies, routines, writing rules) in `SKILL.md` folders, not in long tool descriptions or ad-hoc resources. Point to them from `instructions`.
  * The folder name equals the frontmatter `name`. Write frontmatter values on one line (no `|` or `>` blocks).
  * Register a scene's skills in `_ready` and `unregister_skill()` them in `_exit_tree`.
  * Never generate skill text from untrusted input. Prefer static skills; use `register_dynamic_skill` only for live data.

### L. Quality-of-Life APIs (Validation, Middleware, Visibility, Owners)
* **Standard:**
  * Prefer `MCPServer.register_method()` and `MCPResult.*` helpers for new GDScript game tools when a method signature expresses the schema cleanly; keep `options.owner = self` on scene-owned tools/resources so they unregister when the scene unloads.
  * Argument validation errors are tool errors (`isError: true`), never JSON-RPC `-32602`, so the model can retry. Global validation (`validate_tool_arguments`) defaults to `false` in 2.x.
  * Middleware (`add_middleware`) runs inside `_execute_tool` for both protocol eras, tasks, and each MRTR round; first added is outermost, and `ctx.metadata` is shared between middleware and the tool.
  * Hidden tools (disabled by name, tag, or `read_only_mode`) are omitted from `tools/list` and return `-32602 Unknown tool` on `tools/call`. `read_only_mode` only allows tools with `annotations.readOnlyHint == true`.
  * Keep the activity overlay (`debug/mcp_activity_overlay.gd`) mouse-transparent (`MOUSE_FILTER_IGNORE`) and never auto-created in headless runs.

---

## 5. Directory & File Structure

Implementations must be organized precisely under the following structure inside the Godot `res://` directory:

```text
res://
├── run_conformance_tests.sh         # Headless conformance test runner bash script
├── CHANGELOG.md                     # Release notes; add an entry with every user-visible change
├── .gitattributes                   # export-ignore: release archives hold only the addon, LICENSE, README, CHANGELOG
├── scripts/                         # package_addon.sh (release zip), aoe_agents.js, inspect.sh (MCP Inspector)
├── tests/
│   ├── spec_features_test.mjs       # SDK-client checks for newer spec features (run by the script above)
│   ├── modern_features_test.mjs     # 2026-07-28 checks and the bridges between protocol eras
│   ├── game_tools_test.mjs          # Game-wide tools, exposed members and the events extension
│   ├── vn_input_test.mjs            # Visual novel input requests and reader waits (port 9092)
│   ├── skills_test.mjs              # Skills: digests, dynamic skills, directories, legacy reads
│   ├── mcp_app_test.mjs             # MCP App demo and bearer token (port 9093)
│   ├── qol_test.mjs                 # End-to-end QoL checks against tests/godot/qol_server.tscn (port 9096)
│   ├── csharp/compile_check.sh      # Compiles the C# examples against GodotSharp (needs dotnet)
│   ├── godot/duck_contract_test.gd  # Tools/resources/groups that are not MCPTool, headless (godot -s)
│   ├── godot/qol_unit_test.gd       # QoL core helpers unit test, headless (godot -s)
│   ├── godot/qol_server.tscn        # Dedicated QoL test scene (port 9096)
│   ├── gdextension/build_and_test.sh # Builds examples/gdextension_rust, runs gdextension_test.mjs (needs cargo)
│   ├── gdextension_test.mjs         # Rust tools in both protocol eras (port 9094)
│   ├── webmcp_test.mjs              # WebMCP JS glue against a mock modelContext
│   ├── godot/webmcp_bridge_test.gd  # WebMCP bridge helpers, headless (godot -s)
│   ├── lib/mcp_http.mjs             # Raw 2026-07-28 HTTP helpers shared by the tests
│   └── aoe_tasks_test.mjs           # Task checks against the running AoE demo (port 9091)
├── examples/gdextension_rust/       # godot-rust crate: tools, resource, command group (.gdignore, not in release zips)
├── bin/                             # Optional repo-local Godot binary (git-ignored, tried first by the test runner)
└── addons/
    └── mcp_server/
        ├── plugin.cfg               # Editor plugin descriptor
        ├── mcp_plugin.gd            # Editor plugin registration script
        ├── mcp_server.gd            # Core Autoload managing server loops and connections
        ├── dynamic_mcp_tool.gd      # Dynamic tool wrapper for inline Lambdas
        ├── dynamic_mcp_resource.gd  # Dynamic resource wrapper for inline Lambdas
        │
        ├── core/                    # Core protocol base classes
        │   ├── mcp_base_transport.gd      # Abstract base class for server transport
        │   ├── mcp_websocket_transport.gd # WebSocket server transport (deprecated)
        │   ├── mcp_webmcp_bridge.gd       # Web exports: tools for document.modelContext (WebMCP)
        │   ├── mcp_sse_transport.gd       # Streamable HTTP transport (/mcp; deprecated /sse and HTTP+SSE)
        │   ├── mcp_protocol_handler.gd    # Both protocol eras: handshake, stateless requests, MRTR, tasks, middleware, timeouts
        │   ├── mcp_request_context.gd     # One Streamable HTTP request: headers, response stream, status
        │   ├── mcp_call_context.gd        # MCPCallContext: per-call helpers and shared middleware metadata
        │   ├── mcp_result.gd              # MCPResult: static CallToolResult builders & return-value coercion
        │   ├── mcp_schema_validator.gd    # JSON Schema subset validator for tool arguments
        │   ├── mcp_tool.gd                # Base class interface for static script tools
        │   ├── mcp_tool_registry.gd       # Handles static/dynamic tool registry
        │   ├── mcp_task_store.gd          # In-memory MCP task store (2025-11-25 tasks and the tasks extension)
        │   ├── mcp_error_codes.gd         # MCPErrorCode: named JSON-RPC error codes
        │   ├── mcp_event_hub.gd           # Events extension: event types, ring buffers, cursors, push streams
        │   ├── mcp_exposure.gd            # Allowlisted node properties/methods (expose_property / expose_method)
        │   ├── mcp_log_capture.gd         # Logger keeping recent engine errors/warnings (Godot 4.5+)
        │   ├── mcp_skill_registry.gd      # Agent Skills: SKILL.md folders, digests, directory reads
        │   ├── mcp_variant.gd             # Variant <-> JSON conversion shared by tools
        │   ├── mcp_resource.gd            # Base class interface for static script resources
        │   ├── mcp_resource_registry.gd   # Handles static/dynamic resource registry
        │   └── mcp_command_group.gd       # Base descriptor class for custom groups
        │
        ├── debug/
        │   └── mcp_activity_overlay.gd    # Optional non-interactive in-game overlay of recent tool calls
        │
        ├── tools/                   # Pre-packaged observability tools
        │   ├── tool_get_tree.gd     # Highly scoped scene structural investigator
        │   ├── tool_inspect_node.gd # Safe runtime node variant property scanner
        │   ├── tool_get_metrics.gd  # Client status performance/telemetry reporter
        │   ├── tool_screenshot.gd   # Downscaled image of the current frame
        │   ├── tool_simulate_input.gd # Actions, keys and mouse through Input.parse_input_event
        │   ├── tool_time_control.gd # Pause, time scale, frame stepping
        │   └── tool_get_logs.gd     # Captured engine errors and warnings
        │
        ├── skills/godot-playtest/   # Agent Skill shipped with the addon (play-testing routine)
        ├── docs/                    # Usage guides linked from README; update them with every API change
        │
        └── examples/                # Demo configurations & scenes
            ├── VISUAL_GUIDELINES.md       # How demos build visuals, motion and effects
            ├── sample_registration.gd     # Exemplary usage of the GDScript runtime API
            ├── CSharpToolExample.cs       # Reference layout for a decoupled C# module
            ├── demo_game.tscn             # Playable 2D RPG Demo Game scene
            ├── demo_game.gd               # 2D RPG gameplay logic & tools
            ├── aoe_demo.tscn              # Playable 2D RTS AoE Demo scene
            ├── aoe_demo.gd                # 2D RTS gameplay logic & tools
            ├── mcp_app_demo.tscn          # Visual MCP visual widget demonstration scene
            ├── mcp_app_demo.gd            # Interactive visual app backend
            ├── card_battle_demo.tscn      # Turn-based card battler scene
            ├── card_battle_demo.gd        # Phase-scoped tools & MCP App card table
            ├── visual_novel_demo.tscn     # Visual novel scene (AI co-writer)
            ├── visual_novel_demo.gd       # Story graph, per-node resources & writing tools
            ├── skills/                    # Demo Agent Skills: aoe-strategy, card-battle-tactics, vn-writing
            ├── mold_skins/                # Optional MoldGodot visuals, loaded only when addons/mold/ exists
            │   ├── mold_skins.gd          # Loader, availability check & in-game credit
            │   ├── card_battle_mold_skin.gd
            │   ├── visual_novel_mold_skin.gd
            │   └── aoe_mold_skin.gd
            ├── conformance_test_runner.tscn # Conformance testing scene
            └── conformance_test_runner.gd # Conformance mock implementations
```

---

## 6. Standard Code Templates

### Base Tool Struct ([mcp_tool.gd](file:///home/bogay/workspace/in-game-mcp-godot/addons/mcp_server/core/mcp_tool.gd))

```gdscript
extends Node
class_name MCPTool

func get_tool_name() -> String:
    return "unnamed_tool"

func get_description() -> String:
    return "No description."

func get_input_schema() -> Dictionary:
    return { "type": "object", "properties": {}, "required": [] }

func execute(_args: Dictionary) -> Dictionary:
    return { "isError": true, "content": [{"type": "text", "text": "Not Implemented"}] }

# Optional hooks (C# tools use GetTitle / GetAnnotations / GetOutputSchema).
# Empty values are left out of the manifest.
func get_title() -> String:
    return ""

func get_annotations() -> Dictionary:  # readOnlyHint, destructiveHint, idempotentHint, openWorldHint
    return {}

func get_output_schema() -> Dictionary:  # when set, execute() must return structuredContent (or plain data)
    return {}

func get_task_support() -> String:  # "forbidden" (default), "optional" or "required"
    return "forbidden"

func to_manifest() -> Dictionary:
    # Adds title, annotations, outputSchema and _meta when non-empty.
    return {
        "name": get_tool_name(),
        "description": get_description(),
        "inputSchema": get_input_schema()
    }
```

### Base Resource Struct ([mcp_resource.gd](file:///home/bogay/workspace/in-game-mcp-godot/addons/mcp_server/core/mcp_resource.gd))

```gdscript
extends Node
class_name MCPResource

func get_uri() -> String:
    return "proto://unnamed"

func get_name() -> String:
    return "Unnamed Resource"

func get_description() -> String:
    return ""

func get_mime_type() -> String:
    return "text/plain"

func read() -> Dictionary:
    return { "text": "" }

func to_manifest() -> Dictionary:
    var manifest = {
        "uri": get_uri(),
        "name": get_name(),
        "mimeType": get_mime_type()
    }
    var desc = get_description()
    if desc != "":
        manifest["description"] = desc
    return manifest
```

### Thin Wrapper Registry Signatures ([mcp_server.gd](file:///home/bogay/workspace/in-game-mcp-godot/addons/mcp_server/mcp_server.gd))

```gdscript
# Tool Registration
# options: "title", "annotations", "outputSchema"
func register_function(tool_name: String, desc: String, schema: Dictionary, target: Callable, metadata: Dictionary = {}, options: Dictionary = {}) -> void:
    tool_registry.register_function(tool_name, desc, schema, target, metadata, options)

# Resource Registration (options: "title", "icons")
func register_dynamic_resource(uri: String, name: String, mime_type: String, desc: String, read_callback: Callable, options: Dictionary = {}) -> void:
    resource_registry.register_dynamic_resource(uri, name, mime_type, desc, read_callback, options)

# Parameterized resources: read_callback(params), completions: var -> Array or Callable(prefix)
func register_resource_template(uri_template: String, name: String, mime_type: String, desc: String, read_callback: Callable, completions: Dictionary = {}) -> void:
    resource_registry.register_resource_template(uri_template, name, mime_type, desc, read_callback, completions)

# Tell subscribers a resource changed (rate-limited, safe to call every frame)
func notify_resource_updated(uri: String) -> void

# Ask the client for input (both eras); the tool runs again with the answers
func input_required(input_requests: Dictionary, state: Dictionary = {}) -> Dictionary
func get_input_response(args: Dictionary, key: String) -> Variant
func get_request_state(args: Dictionary) -> Dictionary
func client_supports(args: Dictionary, capability: String) -> bool
# Inside tasks: wait for answers without returning
func request_input(args: Dictionary, input_requests: Dictionary) -> Dictionary  # await it

# Per-call logs and progress, cancellation
func send_log_message(level: String, data: Variant, logger: String = "", args: Dictionary = {}) -> void
func send_progress(progress_token: Variant, progress: float, total: float, message: String = "") -> void
func is_request_active(args: Dictionary) -> bool
func protocol_error(code: int, message: String, data: Variant = null) -> Dictionary

# Allowlisted node access and game events
func expose_property(node: Node, property: String, writable: bool = true) -> void
func expose_method(node: Node, method: String, description: String = "") -> void
func register_event(event_name: String, description: String, payload_schema: Dictionary, input_schema: Dictionary = {}, filter: Callable = Callable()) -> void
func emit_event(event_name: String, data: Dictionary, event_id: String = "") -> void
func register_event_poll_tool() -> void

# Agent Skills (skill://<prefix>/<name>/...)
func register_skill_directory(res_dir: String, prefix: String = "") -> String
func register_skill(prefix: String, files: Dictionary) -> String
func register_dynamic_skill(prefix: String, build: Callable) -> String
func unregister_skill(skill_path: String) -> void
```
