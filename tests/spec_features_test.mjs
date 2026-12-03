// Checks MCP 2025-06-18+ features that the official conformance suite does not cover:
// version negotiation, tool title/annotations/outputSchema, structured output,
// batching rules, MCP-Protocol-Version header and session lifecycle (DELETE / 404).
//
// Usage: node tests/spec_features_test.mjs [url]
// Expects the conformance runner scene to be running (see run_conformance_tests.sh).

import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";

const URL_ = process.argv[2] ?? "http://127.0.0.1:9090/sse";
let failures = 0;

function check(name, cond, detail = "") {
    if (cond) {
        console.log(`  ✓ ${name}`);
    } else {
        failures++;
        console.log(`  ✗ ${name}${detail ? ` — ${detail}` : ""}`);
    }
}

// Minimal raw client for transport-level checks the SDK hides.
async function post(body, headers = {}) {
    const res = await fetch(URL_, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...headers },
        body: JSON.stringify(body),
    });
    const text = await res.text();
    let json = null;
    try { json = JSON.parse(text); } catch {}
    return { status: res.status, session: res.headers.get("mcp-session-id"), json, text };
}

async function rawSession(protocolVersion) {
    const init = await post({
        jsonrpc: "2.0", id: 1, method: "initialize",
        params: { protocolVersion, capabilities: {}, clientInfo: { name: "raw", version: "0" } },
    });
    const session = init.session;
    await post({ jsonrpc: "2.0", method: "notifications/initialized" }, { "Mcp-Session-Id": session });
    return { session, version: init.json?.result?.protocolVersion };
}

console.log("Version negotiation");
for (const v of ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]) {
    const { version } = await rawSession(v);
    check(`echoes supported version ${v}`, version === v, `got ${version}`);
}
{
    const { version } = await rawSession("1999-01-01");
    check("answers unknown version with latest", version === "2025-11-25", `got ${version}`);
}

console.log("Tool manifests and structured output (SDK client)");
{
    const client = new Client({ name: "spec-test", version: "0" });
    const transport = new StreamableHTTPClientTransport(new URL(URL_));
    await client.connect(transport);
    const { tools } = await client.listTools();
    const byName = Object.fromEntries(tools.map((t) => [t.name, t]));

    const metrics = byName["get_performance_metrics"];
    check("static tool has title", metrics?.title === "Get Performance Metrics");
    check("static tool has readOnlyHint", metrics?.annotations?.readOnlyHint === true);
    check("static tool has outputSchema", metrics?.outputSchema?.type === "object");

    const plain = byName["test_structured_plain"];
    check("lambda tool has title/annotations", plain?.title === "Structured Plain" && plain?.annotations?.readOnlyHint === true);

    const missing = byName["test_structured_missing"];
    check("partial outputSchema is normalized", missing?.outputSchema?.type === "object");

    const duck = byName["grp_duck_tool"];
    check("PascalCase tool in a command group is registered", !!duck);
    check("proxy forwards title/annotations/outputSchema",
        duck?.title === "Duck Tool" && duck?.annotations?.destructiveHint === true && duck?.outputSchema?.required?.[0] === "ok");

    const simple = byName["test_simple_text"];
    check("tools without options have no extra fields", simple && !("annotations" in simple) && !("outputSchema" in simple));

    // The SDK validates structuredContent against outputSchema and throws on mismatch.
    const m = await client.callTool({ name: "get_performance_metrics", arguments: {} });
    check("metrics returns structuredContent", typeof m.structuredContent?.fps === "number");

    const p = await client.callTool({ name: "test_structured_plain", arguments: {} });
    check("plain data is wrapped as structuredContent", p.structuredContent?.x === 1.5 && p.structuredContent?.y === -2);
    check("structuredContent is mirrored as text content", p.content?.[0]?.type === "text" && JSON.parse(p.content[0].text).x === 1.5);

    const d = await client.callTool({ name: "grp_duck_tool", arguments: {} });
    check("structuredContent-only result gets content", d.structuredContent?.ok === true && Array.isArray(d.content) && d.content.length === 1);

    const bad = await client.callTool({ name: "test_structured_missing", arguments: {} });
    check("missing structuredContent becomes an error result", bad.isError === true);

    let unknownErr = null;
    try { await client.callTool({ name: "no_such_tool", arguments: {} }); } catch (e) { unknownErr = e; }
    check("unknown tool is -32602", unknownErr?.code === -32602, String(unknownErr));

    await transport.terminateSession();
    await client.close();
}

console.log("Batching");
{
    const batch = [{ jsonrpc: "2.0", id: 10, method: "ping" }, { jsonrpc: "2.0", id: 11, method: "ping" }];
    const modern = await rawSession("2025-06-18");
    const r1 = await post(batch, { "Mcp-Session-Id": modern.session, "MCP-Protocol-Version": "2025-06-18" });
    check("batch rejected on 2025-06-18 session", r1.json?.error?.code === -32600, r1.text);

    const old = await rawSession("2025-03-26");
    const r2 = await post(batch, { "Mcp-Session-Id": old.session });
    check("batch accepted on 2025-03-26 session", Array.isArray(r2.json) && r2.json.length === 2, r2.text);
}

console.log("HTTP transport");
{
    const { session } = await rawSession("2025-11-25");
    check("session id is 128-bit hex", /^[0-9a-f]{32}$/.test(session ?? ""), session);

    const ping = { jsonrpc: "2.0", id: 20, method: "ping" };
    const ok = await post(ping, { "Mcp-Session-Id": session, "MCP-Protocol-Version": "2025-11-25" });
    check("supported MCP-Protocol-Version accepted", ok.status === 200, `${ok.status}`);

    const badVer = await post(ping, { "Mcp-Session-Id": session, "MCP-Protocol-Version": "1999-01-01" });
    check("unsupported MCP-Protocol-Version is 400", badVer.status === 400, `${badVer.status}`);

    const noHeader = await post(ping, { "Mcp-Session-Id": session });
    check("missing MCP-Protocol-Version still accepted", noHeader.status === 200, `${noHeader.status}`);

    const unknown = await post(ping, { "Mcp-Session-Id": "deadbeef" });
    check("unknown session id is 404", unknown.status === 404, `${unknown.status}`);

    const noSessionDelete = await fetch(URL_, { method: "DELETE" });
    check("DELETE without session is 400", noSessionDelete.status === 400, `${noSessionDelete.status}`);

    const del = await fetch(URL_, { method: "DELETE", headers: { "Mcp-Session-Id": session } });
    check("DELETE ends session", del.status === 200, `${del.status}`);

    const after = await post(ping, { "Mcp-Session-Id": session });
    check("deleted session is 404", after.status === 404, `${after.status}`);

    const options = await fetch(URL_, { method: "OPTIONS" });
    check("CORS preflight allows DELETE", (options.headers.get("access-control-allow-methods") ?? "").includes("DELETE"));
}

console.log(failures === 0 ? "\nAll spec feature checks passed." : `\n${failures} check(s) failed.`);
process.exit(failures === 0 ? 0 : 1);
