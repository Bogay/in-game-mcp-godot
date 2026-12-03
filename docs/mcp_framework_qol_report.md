# Convenience Features in High-Level MCP Frameworks (follow-up, Dec 3, 2026)

## Question
What convenience features do high-level MCP packages typically add on top of the official SDKs?

## Sub-questions
1. What does the official SDK already provide, so we can tell what the frameworks actually add?
2. What does FastMCP (Python) add?
3. What do the TypeScript frameworks (mcp-framework, xmcp, mcp-use) add?
4. Which convenience features show up in most of these frameworks?

## 1. What the official SDK already provides
The official Python SDK took in FastMCP 1.0's decorator-based API, which is now the `MCPServer` class in mcp 2.x ([AgenticWire](https://www.agenticwire.news/article/fastmcp-vs-mcp-python-sdk), a secondary source). So writing a tool with a decorator and getting its schema generated from type hints is **no longer a framework-only feature in Python**. Frameworks compete on everything beyond that. mcp-use's own comparison marks the official TypeScript SDK v2 as having only "primitives" for OAuth and no built-in Inspector ([mcp-use README](https://github.com/mcp-use/mcp-use)). That comparison comes from a competitor, so treat it as a vendor claim.

## 2. FastMCP (Python), from its official docs
- **Server composition:** `mount()` combines several servers into one. The link is live, so tools added to a child server later show up through the parent ([Composing Servers](https://gofastmcp.com/servers/composition)).
- **Namespacing** (v3.0+): avoids naming collisions between mounted servers (same page).
- **Proxying:** `create_proxy()` can mount a remote HTTP server, a local script, or an npm/uvx package (for example `npx @modelcontextprotocol/server-github`) inside your server (same page).
- **OpenAPI/FastAPI generation:** `FastMCP.from_openapi()` turns API endpoints into tools. The docs themselves say hand-curated servers perform "significantly better" and recommend generation for prototyping ([OpenAPI integration](https://gofastmcp.com/docs/integrations/openapi)).
- **Dependency injection:** add a `Context` parameter or `Depends()` to get logging, progress reporting, the HTTP request or the access token. These parameters are "automatically excluded from the MCP schema" ([Dependency Injection](https://gofastmcp.com/servers/dependency-injection)).
- **FastMCP 3.0 additions**, from the maintainer's release post ([What's New in FastMCP 3.0](https://jlowin.dev/blog/fastmcp-3-whats-new), Jan 20, 2026):
  - Providers (filesystem, OpenAPI, proxy, skills) and transforms (renaming tools, filtering by version, controlling visibility).
  - Authorization per component and per server, plus CIMD support.
  - Component versioning and session-scoped state.
  - OpenTelemetry tracing, background tasks, tool timeouts, pagination and ping middleware.
  - Hot reload, an automatic threadpool for sync functions, composable lifespans and rich result classes.

## 3. TypeScript frameworks
- **mcp-framework** ([mcp-framework.com](https://www.mcp-framework.com/)):
  - A CLI scaffolder (`npx create-mcp-framework`) and `mcp add tool`.
  - Auto-discovery: drop files into `tools/`, `resources/` or `prompts/` and they are registered.
  - Zod schemas with automatic validation and JSON Schema generation.
  - Switch transports (stdio, SSE, HTTP streaming) with one config change.
  - Built-in OAuth 2.1, JWT and API-key auth, plus custom middleware.
- **xmcp** ([xmcp.dev](https://xmcp.dev/)):
  - File-based routing ("Automatically register tools, prompts, and resources with zero configuration").
  - Zod validation and middleware.
  - Better Auth and Polar (payments) integrations.
  - Adapters for existing Next.js and Express apps.
  - Templates for MCP Apps with React widgets.
- **mcp-use** ([GitHub README](https://github.com/mcp-use/mcp-use)): builds on the official TS SDK v2 and adds:
  - UI "Views" (MCP Apps) with typed tool-to-UI contracts.
  - A built-in Inspector and screenshot checks run from the CLI.
  - Built-in tunneling to expose a local server publicly for testing, and one-line OAuth adapters.
  - One-command deployment to its vendor cloud.

## 4. Convenience features most frameworks share
| Category | Typical features | Where found |
|---|---|---|
| Less boilerplate | Decorators or classes; schemas generated from types, Pydantic or Zod; validation | All; already in the official Python SDK |
| Project structure | Scaffolding CLI; registering tools from files or folders | mcp-framework, xmcp, FastMCP FileSystemProvider |
| Auth | Ready-made OAuth/JWT/API-key providers; per-tool authorization | FastMCP, mcp-framework, xmcp, mcp-use |
| Middleware & context | Middleware hooks; injected context, request and token | FastMCP, mcp-framework, xmcp |
| Composition | Mounting and proxying servers, namespaces, transforms | Mostly FastMCP |
| Generation from APIs | OpenAPI/FastAPI to MCP | FastMCP |
| Dev loop | Hot reload, Inspector, tunneling, screenshots | FastMCP, mcp-use |
| Production | Tracing, timeouts, background tasks, pagination, deployment | FastMCP, mcp-use |
| Integration | Transport switching; Next.js/Express adapters | mcp-framework, xmcp |
| UI | MCP Apps / Views tooling | xmcp, mcp-use |

## Confidence & gaps
- **High confidence:** the existence of each feature listed. Every one comes from the framework's own official docs or README, which are the primary sources for what that framework offers.
- **Caution:** these are vendor self-descriptions. I did not test whether the features work well or how mature they are.
- **mcp-use's comparison table and benchmarks:** these are a competitor's marketing and could be biased. Its claim that xmcp lacks support for the 2026 protocol was not independently checked.
- **Official SDK baseline:** the point that the official Python SDK already includes the decorator API rests on a secondary source (see the prior report).
- **Not covered:** frameworks for other languages, such as Spring AI for Java, Go and Rust macros, or C# attribute-based tools; FastMCP for TypeScript (the separate punkpeye project) in depth; and Cloudflare's Agents SDK.
