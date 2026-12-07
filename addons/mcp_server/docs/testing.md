# Testing

How to run the conformance suites and feature checks.


Ensure that all tools adhere strictly to the JSON Schema specification using the built-in conformance runner:

```bash
./run_conformance_tests.sh
```

The script will launch Godot in headless mode, trigger `conformance_mode` to load mockup entities, and execute the official `@modelcontextprotocol/conformance` test suite. It runs it twice: the stable release for the session-based protocols, and the pre-release (installed as `conformance-next`) with `--requirements 2026-07-28`, which also covers input requests and the tasks extension. [`tests/modern_features_test.mjs`](../../../tests/modern_features_test.mjs) adds checks for listen streams, logs and progress on response streams, cancellation, signed state and the bridge that lets older clients answer input requests. [`tests/game_tools_test.mjs`](../../../tests/game_tools_test.mjs) checks the game-wide tools, exposed members and the events extension, [`tests/skills_test.mjs`](../../../tests/skills_test.mjs) checks skills (the three `sep-2640-skills-*` conformance scenarios also run), and [`tests/vn_input_test.mjs`](../../../tests/vn_input_test.mjs) runs the visual novel on port 9092 to check input requests in both eras and waiting for the reader. It then runs [`tests/spec_features_test.mjs`](../../../tests/spec_features_test.mjs), which checks version negotiation, tool annotations, structured output, batching, the HTTP session lifecycle and tasks with the official SDK client. It starts the AoE demo on port 9091 and runs [`tests/aoe_tasks_test.mjs`](../../../tests/aoe_tasks_test.mjs) against the real game simulation, and the MCP App demo on port 9093 with a bearer token for [`tests/mcp_app_test.mjs`](../../../tests/mcp_app_test.mjs).

The script then runs checks that need no running demo or extra tools:

- the WebMCP glue and bridge ([`tests/webmcp_test.mjs`](../../../tests/webmcp_test.mjs), [`tests/godot/webmcp_bridge_test.gd`](../../../tests/godot/webmcp_bridge_test.gd)),
- the duck-typed contract for tools that are not `MCPTool` ([`tests/godot/duck_contract_test.gd`](../../../tests/godot/duck_contract_test.gd)),
- the QoL helpers headless ([`tests/godot/qol_unit_test.gd`](../../../tests/godot/qol_unit_test.gd)) and end to end on port 9096 ([`tests/qol_test.mjs`](../../../tests/qol_test.mjs)),
- the C# compile check (skipped without `dotnet`) and the Rust GDExtension build and test (skipped without `cargo`).

`npm test` runs the same script. To try the server by hand, start a demo and run `scripts/inspect.sh` (MCP Inspector) or `node scripts/aoe_agents.js` (two sample agents playing the AoE demo).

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
