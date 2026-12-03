// Checks the MCP App demo (ui:// resource and tool links) and the optional bearer token:
// the scene runs with MCP_AUTH_TOKEN set, so it listens on all interfaces and every
// HTTP request must carry "Authorization: Bearer <token>".
//
// Usage: node tests/mcp_app_test.mjs [url] [token]
// Expects addons/mcp_server/examples/mcp_app_demo.tscn to be running with MCP_AUTH_TOKEN
// (port 9093 in run_conformance_tests.sh).

import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";

const URL_ = process.argv[2] ?? "http://127.0.0.1:9093/sse";
const TOKEN = process.argv[3] ?? "test-token";
let failures = 0;

function check(name, cond, detail = "") {
    if (cond) {
        console.log(`  ✓ ${name}`);
    } else {
        failures++;
        console.log(`  ✗ ${name}${detail ? ` — ${detail}` : ""}`);
    }
}

const initialize = (headers) => fetch(URL_, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...headers },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize",
        params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "auth", version: "0" } } }),
});

console.log("Bearer token");
{
    const none = await initialize({});
    check("no token is 401 with WWW-Authenticate", none.status === 401 && /Bearer/.test(none.headers.get("www-authenticate") ?? ""));
    check("a wrong token is 401", (await initialize({ Authorization: "Bearer nope" })).status === 401);
    check("the right token is accepted", (await initialize({ Authorization: `Bearer ${TOKEN}` })).status === 200);
    check("a Basic scheme is 401", (await initialize({ Authorization: `Basic ${Buffer.from(`user:${TOKEN}`).toString("base64")}` })).status === 401);
    check("the scheme name is case-insensitive", (await initialize({ Authorization: `bearer ${TOKEN}` })).status === 200);
    const preflight = await fetch(URL_, { method: "OPTIONS" });
    check("CORS preflight needs no token", preflight.status === 204);

    // 2026-07-28 requests have no session, so every single one is checked.
    const discover = (headers) => fetch(URL_, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream",
            "MCP-Protocol-Version": "2026-07-28", "Mcp-Method": "server/discover", ...headers },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "server/discover",
            params: { _meta: { "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": {} } } }),
    });
    check("a 2026-07-28 request without a token is 401", (await discover({})).status === 401);
    const ok = await discover({ Authorization: `Bearer ${TOKEN}` });
    check("a 2026-07-28 request with the token is answered", ok.status === 200 && (await ok.json())?.result?.supportedVersions?.includes("2026-07-28"));
}

console.log("MCP App demo");
{
    const client = new Client({ name: "mcp-app-test", version: "0" });
    await client.connect(new StreamableHTTPClientTransport(new URL(URL_), { requestInit: { headers: { Authorization: `Bearer ${TOKEN}` } } }));
    const { resources } = await client.listResources();
    const panel = resources.find((r) => r.uri === "ui://demo/panel");
    check("ui://demo/panel is an MCP App resource", panel?.mimeType === "text/html;profile=mcp-app", JSON.stringify(panel));
    const content = (await client.readResource({ uri: "ui://demo/panel" })).contents[0];
    check("the panel HTML talks to its host", content?.text?.includes("Godot Control Center") && content.text.includes("window.parent.postMessage"));
    const { tools } = await client.listTools();
    check("tools link to the panel", tools.find((t) => t.name === "app_demo_spawn")?._meta?.ui?.resourceUri === "ui://demo/panel");
    const slowmo = await client.callTool({ name: "app_demo_slowmo", arguments: { scale: 0.1 } });
    check("app_demo_slowmo runs", !slowmo.isError, JSON.stringify(slowmo));
    await client.callTool({ name: "app_demo_slowmo", arguments: { scale: 1 } });
    await client.close();
}

console.log(failures === 0 ? "\nAll MCP App checks passed." : `\n${failures} check(s) failed.`);
process.exit(failures === 0 ? 0 : 1);
