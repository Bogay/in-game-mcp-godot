# Configuration

How the server reads its settings, and every option it accepts.


Server settings are evaluated in the following order of precedence (highest to lowest):

1. **Command-Line Arguments:**
   - `--mcp-transport=HTTP` (default; `SSE` is the old name for it; `WebSocket` is deprecated and logs a warning)
   - `--mcp-port=9090`
   - `--mcp-bind-address=127.0.0.1`
   - `--mcp-allowed-hosts=localhost,127.0.0.1`
   - `--mcp-auto-start=true`
   - `--mcp-conformance-mode=true`
   - `--mcp-auth-token=<secret>`
   - `--mcp-read-only` (spectator mode: only read-only tools)
   - `--mcp-validate-arguments` (check every tool's arguments against its schema)
   - `--mcp-tool-timeout-sec=<seconds>` (default timeout for non-task calls)
   - `--mcp-activity-overlay` (show recent tool calls in game)
2. **Environment Variables:**
   - `MCP_TRANSPORT`
   - `MCP_PORT`
   - `MCP_BIND_ADDRESS`
   - `MCP_ALLOWED_HOSTS`
   - `MCP_AUTO_START`
   - `MCP_CONFORMANCE_MODE`
   - `MCP_READ_ONLY`, `MCP_VALIDATE_ARGUMENTS`, `MCP_TOOL_TIMEOUT_SEC`, `MCP_ACTIVITY_OVERLAY`
   - `MCP_TOOL_DIRECTORIES` (folders for `register_tools_in()`)
   - `MCP_AUTH_TOKEN` (preferred for the token: it stays out of the project files, and unlike `--mcp-auth-token=` it does not show up in the process list, e.g. `ps aux`)
3. **Project Settings:** Options configured via the Godot Project Settings inspector under `mcp_server/*`.
4. **Script Defaults:** Managed internally by [mcp_server.gd](../../../addons/mcp_server/mcp_server.gd).
