# Plan: GDExtension (Rust) tools and bearer-token follow-ups

Status: done (steps 1-6). Open questions answered with the suggestions: (1) crate at
`examples/gdextension_rust/` in the repo root, export-ignored; (2) minimal headless scene; (3) yes,
duck-typed command groups (any object with `get_tools()` and a `prefix`), shown by `RustToolGroup`.
Findings: the sandbox cannot run `/usr/libexec/gcc/.../collect2`, so the harness falls back to a Nix gcc
wrapper as linker; the first `--import` of a fresh project with a GDExtension aborts after the scan
(the second is clean), so the harness retries once; completion signals must be emitted with
`call_deferred` because the server calls back into the tool when it resumes. Follows `2026-07-28-dual-era.md` (steps 1-4 done).
Last commit when this plan was written: `15cfd85 test: compile the C# examples against GodotSharp`.

## 0. Working environment

Same as section 0 of `2026-07-28-dual-era.md` (nono sandbox, `GIT_CONFIG_NOSYSTEM=1`, Node path,
`.tmp/` for scratch files, `./bin/godot` 4.7.2 non-.NET, how to kill Godot). In addition:

- Rust: `~/.cargo/bin/cargo` 1.100 works. crates.io is reachable (API answered).
  Keep build state in the repo, the way `tests/csharp/compile_check.sh` does:
  `CARGO_HOME=$PWD/.tmp/cargo-home` (copy or reuse `~/.cargo/registry` if writing there is denied),
  `CARGO_TARGET_DIR=$PWD/.tmp/rust-target`.
- godot-rust: crate `godot` 0.5.6 (2026-11-22) has the feature `api-4-7`, which matches `./bin/godot` 4.7.2.
  Check the type names against the 0.5.6 docs before writing code (`Dictionary` vs `VarDictionary`,
  `Array<Variant>` vs `VarArray`, `#[func]` / `#[godot_api]` / `ExtensionLibrary`).

## 1. Current state

### Bearer token: done

- `483835d` adds `auth_token` (ProjectSettings `mcp_server/auth_token`, `MCP_AUTH_TOKEN`, `--mcp-auth-token`).
  Every HTTP request except the CORS preflight must send `Authorization: Bearer <token>`. Other requests get
  401 with `WWW-Authenticate: Bearer realm="godot-mcp"`. The token is compared in constant time. The WebSocket
  transport refuses to start with a token. A non-loopback bind without a token logs a warning. The MCP App demo
  only binds `0.0.0.0` when a token is set.
- `ded0881`: `tests/mcp_app_test.mjs` runs on port 9093 with a random token
  (no token -> 401, wrong token -> 401, right token -> 200, SDK client with the header).
- The MCP spec makes authorization OPTIONAL. Its full form is OAuth 2.1 with the MCP server as a resource
  server (RFC 9728 metadata at `/.well-known/oauth-protected-resource`, audience-bound tokens). The 2026-07-28
  security best practices name "require an authorization token" as the fix for local HTTP servers.
  We stay with the static token. We send no `resource_metadata`, so OAuth-aware clients (Inspector) do not try
  an OAuth flow. Research copies: `.tmp/v26_auth_index.md`, `.tmp/v26_auth_authorization-server-discovery.md`,
  `.tmp/v26_auth_security.md`, `.tmp/v26_security.md`.

### GDExtension: works in theory, not tested or documented

- The tool registry only uses `has_method()` / `call()` (snake_case or PascalCase), with no `is MCPTool` or
  `get_script()` checks (checked with grep in `core/` and `mcp_server.gd`). The resource registry works the same
  way (`get_uri`, `get_name`, `get_mime_type`, `get_description`, `read`). A godot-rust class that exports these
  methods with `#[func]` should register through `MCPServer.register_tool(obj)`. A method on such a class should
  register through `register_function(..., Callable(obj, "execute"))`.
- `MCPCommandGroup` is a GDScript base class. GDExtension classes cannot extend it, so command groups stay
  GDScript/C#-only (decided, see section 3).
- Async: `execute_duck_tool` does `return await tool.execute(args)`. A plain `Dictionary` return passes through.
  A returned `Signal` should be awaited, but nobody has tried it. GDScript coroutines on `MCPServer`
  (`request_input`) cannot be awaited from Rust: `call()` returns at the first `await`.
- There is no prompt registration API for user code, so prompts are out of scope.

## 2. Design decisions

- The contract is language-neutral: tools, resources and dynamic Callables are found by method name. Values
  crossing the boundary are Variants only (`Dictionary`, `Array`, `String`, numbers, bool). This is the same rule
  as for C# (AGENTS.md §4.B).
- Long-running GDExtension tools: `execute` may return a `Signal` that is later emitted with one `Dictionary`
  argument. `execute_duck_tool` awaits it explicitly (`if result is Signal: result = await result`) and checks
  that it got a Dictionary. Otherwise it returns a tool error, not a crash.
- Asking for input from GDExtension: use the stateless path `MCPServer.input_required(requests, state)` plus
  `get_input_response` / `get_request_state`. These are plain synchronous calls and work in both eras. For tasks,
  add a Signal-based variant of `request_input` (name to decide, e.g. `request_input_signal(args, requests) -> Signal`
  emitting the responses Dictionary) only if the example needs it.
- A `.gdextension` file must never sit in the main project. Godot loads every `.gdextension` it finds, and a
  missing library gives errors on every start for people without Rust. The test builds the library and copies
  the addon, the example and a generated `.gdextension` into `.tmp/gdext-project/`, a throwaway Godot project
  with its own `project.godot` and the `MCPServer` autoload.
- The Rust crate gets a `.gdignore` (and a `target/` entry in `.gitignore`) so the main project's import does not
  scan it.
- Like the C# check, the GDExtension test is skipped (exit 0, with a message) when `cargo` is missing.
- C++ (godot-cpp) uses the same contract through `ClassDB::bind_method`. Document it, do not test it.

## 3. Decisions (answered)

1. Location: at the repo root, outside the addon and outside the Asset Library zip.
   - Rust crate: `examples/gdextension_rust/` (with `.gdignore`; README links to it).
   - Test harness and the minimal scene template: `tests/gdextension/` (with `.gdignore`).
   The addon zip stays GDScript-only.
2. Minimal headless scene that only serves the tests. No Rust in the playable demos; they keep running
   without a Rust toolchain.
3. No command groups from GDExtension. Rust users register each tool on its own. README lists this as a
   known limit; a duck-typed `get_tools()` path can come later if someone asks.

## 4. Steps (commit after each; `./run_conformance_tests.sh` stays green)

- [x] Step 1: contract audit
  - Read `core/mcp_tool_registry.gd`, `core/mcp_resource_registry.gd`, `dynamic_mcp_tool.gd`,
    `dynamic_mcp_resource.gd` and the `tools/call` path in `core/mcp_protocol_handler.gd`. List every method the
    server may call on a tool or resource, and the return type it expects.
  - Make the registry checks robust against non-GDScript objects: a null or wrong-type return from a duck method
    must fall back to defaults (empty string, `{ "type": "object" }`) with a `push_error`, not a script error.
  - `execute_duck_tool`: await a returned `Signal` explicitly and turn non-Dictionary results into tool errors.
  - Add a GDScript test fixture in `conformance_test_runner.gd` (or a small test scene) that registers a plain
    `Object` with methods added through `set_script`-free means (e.g. a `RefCounted` with `Callable`s) to cover
    the non-`MCPTool` path without Rust. If that is not possible in GDScript, rely on step 3.
- [x] Step 2: Rust example crate in `examples/gdextension_rust/`
  - `Cargo.toml` (`crate-type = ["cdylib"]`, `godot = { version = "0.5.6", features = ["api-4-7"] }`), `src/lib.rs`
    with `ExtensionLibrary`.
  - `RustStatsTool` (read-only, sync): input schema, `annotations { readOnlyHint: true }`, `outputSchema`,
    returns `structuredContent`.
  - `RustCountdownTool` (`taskSupport: "optional"`): returns a `Signal` and finishes after N physics frames.
    Checks `MCPServer.is_task_active(task_id)` each tick and stops when cancelled. Without a task it finishes
    at once (AGENTS.md §4.G).
  - `RustAskTool`: uses `input_required` / `get_input_response` (MRTR) with `client_supports(args, "elicitation")`.
  - `RustStatsResource`: `rust://stats`, `text/plain` or `application/json`. Calls
    `MCPServer.notify_resource_updated(uri)` when its data changes.
  - One `register_function` with `Callable(obj, "method")`.
  - A registrar node (`RustMcpRegistrar`) that gets `/root/MCPServer` and registers everything in `ready()`, and
    unregisters it all in `exit_tree()` (AGENTS.md §4.I).
  - Threading: no Rust threads touch nodes. If any are used, results go back through `call_deferred`.
- [x] Step 3: build and test harness
  - `tests/gdextension/build_and_test.sh`: skip without `cargo`. `cargo build` with the `.tmp/` env vars. Create
    `.tmp/gdext-project/` from the template in `tests/gdextension/project/` (project.godot with the MCPServer
    autoload, a minimal scene `gdext_test.tscn` holding only the registrar node), plus a copy of
    `addons/mcp_server` and a generated `.gdextension` pointing at the built `.so`.
    The registrar also registers a `rust_unregister_all` test tool so the test can trigger `list_changed`. Run
    `./bin/godot --headless --path .tmp/gdext-project --import` once, then start the scene on port 9094.
  - `tests/gdextension_test.mjs`: `tools/list` contains the Rust tools with schema, annotations and outputSchema.
    Calls succeed in both eras (legacy SDK client + raw 2026-07-28 via `tests/lib/mcp_http.mjs`). The task is
    created, polled, completed, and cancelled in a second run. MRTR round trip. `resources/read` on `rust://stats`.
    Unregistering the tools sends `notifications/tools/list_changed`.
  - Wire it into `run_conformance_tests.sh` after the C# compile check, as an optional stage like the C# one.
- [x] Step 4: docs
  - README: "Tools in GDExtension (Rust, C++)" with the method contract table, a minimal Rust snippet, the
    Signal-based async rule, the "no `.gdextension` in the main project unless you ship the library" warning
    and the known limit "no command groups from GDExtension".
  - AGENTS.md: add `examples/gdextension_rust/` and `tests/gdextension/` to §5, and the GDExtension rules to §4 (Variant-only types,
    threading, Signal results).
  - Update `2026-07-28-dual-era.md`: mark the bearer token, repo cleanup and C# compile check done, fix the
    stale section 0 note (`.tmp/modern` -> `conformance-next` alias) and the stale section 5 events question.

## 5. Bearer token follow-ups (small, optional; do in one commit)

- [x] `tests/mcp_app_test.mjs`: also check a 2026-07-28 request without a token (401) and with one (200), a
      `Basic` scheme (401), and that `OPTIONS` passes without a token.
- [x] Check that no log line prints request headers or the token (`grep -n print core/mcp_sse_transport.gd`).
- [x] README: note that `--mcp-auth-token=` is visible in the process list, so prefer `MCP_AUTH_TOKEN`.
- [x] Workshop / `.mcp.json` / `.vscode/mcp.json`: show the `Authorization` header with an env variable, commented
      or documented, so remote setups are copy-paste.
- [x] Not planned: OAuth 2.1 resource-server mode (RFC 9728 metadata, JWT/JWKS validation). Godot `Crypto` has
      RSA but no ECDSA verification, and a game addon does not need it. Note this in README as a known limit.
- Out of scope: tokens on the WebSocket transport. It is not a standard MCP transport (the spec defines stdio and
  Streamable HTTP only), so it gets no token support and no new features. It keeps refusing to start with a token.
  Step 6 deprecates it.

## 6. Step 6: deprecate the WebSocket transport (one commit, independent of the steps above)

The MCP spec defines only stdio and Streamable HTTP. WebSocket stays working for now, but it is deprecated
and gets no new features. Removal is a later decision (next major version).

- [x] `mcp_server.gd`: when `transport == "WebSocket"`, `push_warning` once at start:
      "The WebSocket transport is deprecated and not part of the MCP spec. Use SSE (Streamable HTTP)."
      Mark the `transport` export and the `auth_token` comment as deprecated (`## Deprecated:` doc comment).
- [x] `core/mcp_websocket_transport.gd`: header comment saying it is deprecated, with the reason.
- [x] `mcp_plugin.gd`: keep the `mcp_server/transport` enum values as they are (`"WebSocket"` is stored in
      existing projects and must still load). Only reorder them to `"SSE,WebSocket"` so SSE comes first.
      The deprecation goes in the docs and in the startup warning.
- [x] README: line 15 "Dual Transport Layers", line 54 structure entry, line 167 `--mcp-transport`, line 634
      era note. Say SSE (Streamable HTTP) is the transport and WebSocket is deprecated.
- [x] AGENTS.md: §2 "Network Transport Layer" -> Streamable HTTP (SSE) only, WebSocket deprecated. §5 structure
      entry gets "(deprecated)". Add a rule: no new features or fixes beyond keeping it running.
- [x] `examples/mcp_app_demo.gd:172`: the "via WebSocket/SSE" label text becomes "via HTTP".
- [x] CHANGELOG: "Deprecated" entry.
- [x] Comments in `core/mcp_webmcp_bridge.gd:8` and `core/mcp_protocol_handler.gd:109` stay accurate (WebMCP
      also has no request context); adjust wording only.
- [x] Check: start a scene with `--mcp-transport=WebSocket` and confirm the warning appears and the transport
      still listens. `./run_conformance_tests.sh` stays green (it uses SSE only).

## 7. Risks

- The godot-rust build may need network or write access that nono blocks (crates.io downloads, `~/.cargo`).
  Diagnose with `nono why` and fall back to the `.tmp/` env vars.
- Loading a `.so` from `.tmp/` inside the sandbox may be denied (exec mapping). Check it first, in step 3.
- `has_method` sees only methods exported with `#[func]`. Rust trait methods like `ready()` are not visible, which
  is fine because the server never calls them.
- If `await` on a Signal from a GDExtension call behaves differently than expected, the explicit `is Signal`
  branch in step 1 is the fix. Verify it with the countdown tool.
