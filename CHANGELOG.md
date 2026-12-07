# Changelog

All notable changes to the In-Game MCP Server addon. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). The version lives in
`addons/mcp_server/plugin.cfg` and is reported as `serverInfo.version`.

## [Unreleased]

### Added

- **Quality-of-life framework APIs:**
  - `MCPResult` (`text`, `error`, `json`, `structured`, `image`, `from_value`) and `MCPCallContext` (`MCPServer.get_context(args)` or injected `ctx` parameter).
  - `MCPServer.register_method()` / `register_methods()` inferring JSON Schema from GDScript parameter types and defaults, with automatic argument validation and return-value conversion.
  - JSON Schema argument validator (`core/mcp_schema_validator.gd`), enabled per tool (`options.validate`), for `register_method()`, or globally (`validate_tool_arguments` / `MCP_VALIDATE_ARGUMENTS=1`).
  - Tool middleware (`add_middleware` / `remove_middleware`), per-tool and default timeouts (`options.timeout_sec`, `default_tool_timeout_sec` / `MCP_TOOL_TIMEOUT_SEC`), and a call-history ring buffer (`get_call_history()`, `tool_call_finished` signal).
  - Tool visibility controls: `options.tags`, `set_tool_enabled()`, `set_tag_enabled()`, `is_tool_enabled()`, spectator `read_only_mode` (`MCP_READ_ONLY=1` / `--mcp-read-only`), `options.owner` auto-unregistration, and pruning of freed Node tools.
  - Folder registration (`register_tools_in()`, `mcp_server/tool_directories`) and MCP App helpers (`register_app()`, `options.app`).
  - Optional in-game activity overlay (`debug/mcp_activity_overlay.gd`, `show_activity_overlay` / `MCP_ACTIVITY_OVERLAY=1` / `--mcp-activity-overlay`) and `scripts/inspect.sh` wrapper for the MCP Inspector.
- **GDExtension (Rust, C++) tools, resources and command groups.** The duck-typed contract
  is documented and tested; `examples/gdextension_rust/` is a godot-rust example (not in
  the addon zip) with a task that finishes on a Signal, input requests, a resource and a group.
- `execute()` and `read()` may return a `Signal`, which the server awaits; `read()` may
  also return a String or PackedByteArray.

### Changed

- The usage guide moved from the README to `addons/mcp_server/docs/` (configuration, tools,
  resources, C# and GDExtension, game-wide tools, skills, protocol, testing). It ships with the addon.
- The MCP endpoint is now `/mcp` (`http://127.0.0.1:9090/mcp`). `/sse` still works; update
  your client config to `/mcp`. A `GET /mcp` without `Mcp-Session-Id` gets `400`.
- The transport setting is now called `HTTP` (`transport = "HTTP"`, `--mcp-transport=HTTP`).
  `SSE` is accepted as the old name.
- `register_command_group()` accepts any object with `get_tools()` and an optional `prefix`.
- Tool and resource hooks that return the wrong type fall back to their defaults with one
  error in the log instead of a script error; a non-Dictionary tool result becomes a tool error.

### Deprecated

- The WebSocket transport (`transport = "WebSocket"`, `--mcp-transport=WebSocket`). It is
  not an MCP transport (the spec defines stdio and Streamable HTTP), cannot check
  `auth_token`, and logs a warning at start. It still works and will be removed in a
  future major version; use `HTTP` (Streamable HTTP).
- The `/sse` endpoint path, and the HTTP+SSE transport (`GET /sse` with no session, then
  `POST /message`) that MCP deprecated in 2025-03-26. Each logs one warning the first time
  a client uses it. Both will be removed in 3.0; use Streamable HTTP on `/mcp`.

## [2.0.0] - 2026-12-04

### Added

- **MCP 2026-07-28, next to the older protocols.** One endpoint serves stateless
  requests (per-request `_meta`, `server/discover`, `resultType`, caching hints,
  `Mcp-Method` / `Mcp-Name` / `Mcp-Param-*` header checks, `subscriptions/listen`,
  progress and logs on the request's response stream, cancellation by closing it)
  and session-based 2025-11-25, 2025-06-18, 2025-03-26 and 2024-11-05 clients.
- **Input requests.** Tools return `MCPServer.input_required(requests, state)` to ask
  the user or the client's model; the state is HMAC-signed. 2026-07-28 clients answer
  with a retry; older clients get elicitation, sampling or roots requests from the server.
  `request_input()` waits for answers inside tasks.
- **Tasks.** 2025-11-25 task-augmented `tools/call`, and the 2026-07-28 tasks extension
  (`io.modelcontextprotocol/tasks`: server-directed tasks, `tasks/get` with inlined
  results, `tasks/update`, `notifications/tasks`). `get_task_id`, `is_task_active`,
  `set_task_status_message`, `protocol_error`.
- **Events extension** (`io.modelcontextprotocol/events`): `register_event`, `emit_event`,
  `events/list`, `events/poll`, `events/stream` with filters, resumable cursors and
  heartbeats, plus the `poll_game_events` tool for other clients.
- **Agent Skills** (`io.modelcontextprotocol/skills`): `register_skill_directory`,
  `register_skill`, `register_dynamic_skill`; `skill://` resources with SHA-256 digests,
  `skills/list`, `skills/get` and `resources/directory/read`. Ships a `godot-playtest` skill.
- **Game-wide tools:** `take_screenshot`, `simulate_input`, `control_time`,
  `get_game_logs` (engine log capture through `Logger`, Godot 4.5+).
- **Allowlisted node access:** `expose_property` / `expose_method` with the
  `list_exposed`, `set_exposed_property` and `call_exposed_method` tools.
- Tool titles, annotations, `outputSchema` / `structuredContent`, icons (`make_icon`),
  `x-mcp-header` parameters (validated at registration).
- Server `instructions`, resource templates with `completion/complete`, real resource
  subscriptions (`notify_resource_updated`, rate-limited), per-session log levels,
  `notify_prompts_list_changed`, named error codes (`MCPErrorCode`).
- Server-to-client requests time out (`REQUEST_TIMEOUT`) and only the asked session may answer.
- Optional **bearer token** (`MCP_AUTH_TOKEN`, see Security).
- **WebMCP** bridge for Web exports, synced incrementally with the current spec.
- Demos: AoE tasks for orders, training and construction, AoE game events, the visual
  novel asks the reader (`vn_ask_reader`) and waits for in-game choices
  (`vn_wait_for_reader`), strategy and writing skills for the AoE, card battle and VN demos.
- Tests: the 2026-07-28 conformance suite (pre-release) next to the stable one, and
  checks for every feature above, the MCP App demo, the WebMCP glue and a C# compile check.

### Changed

- Requests before `initialize` get `-32000` (was `-32002`); `-32002` now only means
  "resource not found" on older protocols. 2026-07-28 uses `-32602` with `data.uri`.
- An unsupported `MCP-Protocol-Version` that is not a known older version is treated as a
  2026-07-28 request and gets a JSON `-32022` error (HTTP 400) instead of a text 400.
- JSON-RPC batches are rejected on 2025-06-18 and newer sessions.
- `MCPServer` keeps processing while the scene tree is paused (`process_mode` ALWAYS).
- `send_client_request()` fails at once when there is no session to ask (2026-07-28
  requests); use `input_required()`.
- `send_log_message()` and `send_progress()` take the tool call into account: pass `args`
  to log for that call only; progress goes to the request that sent the token.
- Tool names must match `^[a-zA-Z0-9_-]{1,64}$`; the sample command group prefix is
  `admin_` (was `admin/`).
- `stop_server()` ends listen and event streams before closing the transport.
- The VN demo's writing guide is the `vn-writing` skill (`vn://writing-guide` is gone).

### Fixed

- The C# example called APIs that do not exist (`OS.GetLocaleFocus`, `Json.SchemaStringify`).
- PascalCase (C#) tools in command groups were not registered.
- The VN Mold skin could tween a speaker bust that was already freed.

### Security

- `auth_token` / `MCP_AUTH_TOKEN`: HTTP requests must send `Authorization: Bearer <token>`
  (401 otherwise, constant-time compare). The WebSocket transport refuses to start with a
  token, and binding to a non-loopback address without one logs a warning.
- The MCP App demo no longer listens on `0.0.0.0` with every host allowed unless a token is set.
- Session IDs are 128-bit random values; `DELETE` ends a session and unknown sessions get 404.

### Removed

- Root scratch scripts and `mcp_config.json`; `aoe_agents.js` moved to `scripts/`,
  the MCP App integration test to `tests/mcp_app_test.mjs`.

## [1.0.0] - 2026-06-25

First release: MCP server autoload with SSE (Streamable HTTP and legacy HTTP+SSE) and
WebSocket transports, static, dynamic (lambda), command-group and C# duck-typed tools,
static and dynamic resources, MCP App metadata, DNS-rebinding protection with configurable
allowed hosts, the official conformance suite, and the RPG, AoE and MCP App demos.

