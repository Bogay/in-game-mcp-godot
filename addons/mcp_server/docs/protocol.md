# Protocol Support

Which MCP versions, transports and methods the server speaks.


The server is **dual-era**: it serves both protocol generations on the same endpoint and picks per request.

- **Stateless (`2026-07-28`):** a request whose `params._meta` carries `io.modelcontextprotocol/protocolVersion` (or whose `MCP-Protocol-Version` header names a non-legacy version) is served without a session. `server/discover` lists `supportedVersions: ["2026-07-28"]`. Every request must carry the version and `io.modelcontextprotocol/clientCapabilities` in `_meta` (else `-32602`, HTTP 400), and on HTTP the `MCP-Protocol-Version`, `Mcp-Method` and `Mcp-Name` headers (else `-32020`). Results carry `resultType`, `serverInfo` in `_meta`, and `ttlMs`/`cacheScope` on lists and reads. Removed methods (`initialize`, `ping`, `logging/setLevel`, `resources/subscribe`, `tasks/result`, `tasks/list`) get `-32601` with HTTP 404.
- **Session-based (`2025-11-25` and older):** `initialize` negotiates the version. The server answers with the client's version if it supports it, otherwise with `2025-11-25`:

| Version | Notes |
| :--- | :--- |
| `2025-11-25`, `2025-06-18` | JSON-RPC batches are rejected (removed from the spec). |
| `2025-03-26`, `2024-11-05` | JSON-RPC batches are accepted. |

The HTTP transport speaks Streamable HTTP on `/mcp` for both eras:

- **Streamable HTTP, `2026-07-28`:** every message is a `POST /mcp`. The response is JSON, or an SSE stream when the server sends progress or logs first. Closing that stream cancels the request. `subscriptions/listen` keeps its stream open (with keep-alive comments) for the notifications the client asked for.
- **Streamable HTTP, sessions:** `POST /mcp` (the first `initialize` gets an `Mcp-Session-Id`), `GET /mcp` with the session header for a server-to-client stream, and `DELETE /mcp` to end the session. A `GET` without the header gets `400`. Unknown or ended sessions get `404`, which tells clients to initialize again (for example after the game restarts). An unsupported `MCP-Protocol-Version` header gets `400`.
- **Deprecated, removed in 3.0:** `/sse` still works as an alias of `/mcp`. It is also the only path for the old HTTP+SSE transport (deprecated by MCP 2025-03-26): `GET /sse` without a session header returns an `endpoint` event, and messages go to `POST /message?sessionId=...`. The server logs one warning the first time a client uses either.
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

## Web exports (WebMCP)

In a Web export there is no socket server. When `webmcp` is on (the default) and the browser offers [WebMCP](https://webmachinelearning.github.io/webmcp/) (`document.modelContext`), the registered tools are offered to the browser's agent instead:

- Tools keep their name, title, description, input and output schemas; `readOnlyHint` and `destructiveHint` become WebMCP's `readOnlyHint` and `consequentialHint`.
- The tool list stays in sync: added, changed and removed tools are (un)registered as they change (removal aborts the registration signal).
- Calls run on the next frame through the same protocol handler as other transports. Tools with an `outputSchema` return their `structuredContent`; others return the whole tool result so the agent can read error text. Cancelling an execution in the browser rejects it at once.
- Not available over WebMCP: resources, prompts, skills, events, tasks (task-only tools are left out) and input requests (those tools return an error).

This repository has no web export templates, so the bridge is tested without a browser: [`tests/webmcp_test.mjs`](../../../tests/webmcp_test.mjs) runs the JS glue against a mock `modelContext` that follows the spec, and [`tests/godot/webmcp_bridge_test.gd`](../../../tests/godot/webmcp_bridge_test.gd) checks the GDScript side.
