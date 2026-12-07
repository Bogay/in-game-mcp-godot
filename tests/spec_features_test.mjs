// Checks MCP 2025-06-18+ features that the official conformance suite does not cover:
// version negotiation, tool title/annotations/outputSchema, structured output,
// batching rules, MCP-Protocol-Version header and session lifecycle (DELETE / 404).
//
// Usage: node tests/spec_features_test.mjs [url]
// Expects the conformance runner scene to be running (see run_conformance_tests.sh).

import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";

import { readFileSync } from "node:fs";

const URL_ = process.argv[2] ?? "http://127.0.0.1:9090/mcp";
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

{
    const init = await post({
        jsonrpc: "2.0", id: 1, method: "initialize",
        params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "version", version: "0" } },
    });
    const pluginVersion = readFileSync(new URL("../addons/mcp_server/plugin.cfg", import.meta.url), "utf8").match(/^version="([^"]+)"/m)?.[1];
    check("serverInfo.version matches plugin.cfg", init.json?.result?.serverInfo?.version === pluginVersion,
        `${init.json?.result?.serverInfo?.version} vs ${pluginVersion}`);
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

console.log("Tasks (2025-11-25)");
{
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/;

    // A session bound to one protocol version, with a small request helper.
    async function session(version) {
        const init = await post({
            jsonrpc: "2.0", id: 1, method: "initialize",
            params: { protocolVersion: version, capabilities: {}, clientInfo: { name: "tasks", version: "0" } },
        });
        const sid = init.session;
        const headers = { "Mcp-Session-Id": sid, "MCP-Protocol-Version": version };
        await post({ jsonrpc: "2.0", method: "notifications/initialized" }, headers);
        let nextId = 100;
        const rpc = async (method, params) => (await post({ jsonrpc: "2.0", id: nextId++, method, params }, headers)).json;
        return { sid, init: init.json, rpc };
    }
    const cleanups = async (s) => (await s.rpc("tools/call", { name: "test_task_cleanups", arguments: {} })).result.structuredContent.count;

    const s = await session("2025-11-25");
    check("tasks capability on 2025-11-25", !!s.init.result.capabilities.tasks?.requests?.tools?.call
        && !!s.init.result.capabilities.tasks?.cancel && !!s.init.result.capabilities.tasks?.list);
    const old = await session("2025-06-18");
    check("no tasks capability on 2025-06-18", !("tasks" in old.init.result.capabilities));

    const tools = Object.fromEntries((await s.rpc("tools/list", {})).result.tools.map((t) => [t.name, t]));
    check("taskSupport advertised in execution", tools.test_task_wait?.execution?.taskSupport === "optional"
        && tools.test_task_required?.execution?.taskSupport === "required");
    check("forbidden tools have no execution field", !("execution" in tools.test_simple_text));

    // Create, poll, fetch result
    const started = Date.now();
    const created = await s.rpc("tools/call", { name: "test_task_wait", arguments: { ms: 400 }, task: { ttl: 60000 } });
    const task = created.result?.task;
    check("task call returns CreateTaskResult right away", task?.status === "working" && Date.now() - started < 300, JSON.stringify(created));
    check("task fields are well-formed", /^[0-9a-f]{32}$/.test(task?.taskId ?? "") && ISO.test(task?.createdAt ?? "")
        && ISO.test(task?.lastUpdatedAt ?? "") && task?.ttl === 60000 && task?.pollInterval > 0, JSON.stringify(task));
    const polled = await s.rpc("tasks/get", { taskId: task.taskId });
    check("tasks/get reports working", polled.result?.status === "working", JSON.stringify(polled));
    const result = await s.rpc("tasks/result", { taskId: task.taskId });
    check("tasks/result waits for the tool", Date.now() - started >= 350, `${Date.now() - started} ms`);
    check("tasks/result returns the tool result", result.result?.content?.[0]?.text === "waited", JSON.stringify(result));
    check("tasks/result carries related-task _meta",
        result.result?._meta?.["io.modelcontextprotocol/related-task"]?.taskId === task.taskId);
    check("tasks/get reports completed", (await s.rpc("tasks/get", { taskId: task.taskId })).result?.status === "completed");

    const clamped = await s.rpc("tools/call", { name: "test_task_wait", arguments: { ms: 1 }, task: { ttl: 1 } });
    check("tiny ttl is clamped to the minimum", clamped.result?.task?.ttl === 10000, JSON.stringify(clamped.result));
    const defaulted = await s.rpc("tools/call", { name: "test_task_wait", arguments: { ms: 1 }, task: {} });
    check("missing ttl gets the default", defaulted.result?.task?.ttl === 300000, JSON.stringify(defaulted.result));

    // taskSupport enforcement
    const required = await s.rpc("tools/call", { name: "test_task_required", arguments: {} });
    check("required tool without task is -32601", required.error?.code === -32601, JSON.stringify(required));
    const forbidden = await s.rpc("tools/call", { name: "test_simple_text", arguments: {}, task: {} });
    check("forbidden tool with task is -32601", forbidden.error?.code === -32601, JSON.stringify(forbidden));
    const sync = await s.rpc("tools/call", { name: "test_task_wait", arguments: { ms: 1 } });
    check("optional tool still works without a task", sync.result?.content?.[0]?.text === "waited", JSON.stringify(sync));

    // Older sessions ignore task metadata and have no tasks/* methods
    const oldCall = await old.rpc("tools/call", { name: "test_task_wait", arguments: { ms: 1 }, task: {} });
    check("2025-06-18 session ignores task metadata", oldCall.result?.content?.[0]?.text === "waited", JSON.stringify(oldCall));
    check("2025-06-18 session has no tasks/get", (await old.rpc("tasks/get", { taskId: task.taskId })).error?.code === -32601);

    // Failure
    const failing = (await s.rpc("tools/call", { name: "test_task_fail", arguments: {}, task: {} })).result.task;
    const failResult = await s.rpc("tasks/result", { taskId: failing.taskId });
    const failTask = (await s.rpc("tasks/get", { taskId: failing.taskId })).result;
    check("isError result fails the task", failResult.result?.isError === true && failTask?.status === "failed"
        && failTask?.statusMessage === "boom", JSON.stringify(failTask));

    // Cancellation reaches the game code
    const before = await cleanups(s);
    const forever = (await s.rpc("tools/call", { name: "test_task_forever", arguments: {}, task: {} })).result.task;
    await sleep(100);
    const running = (await s.rpc("tasks/get", { taskId: forever.taskId })).result;
    check("tool can set a status message", running?.statusMessage === "running", JSON.stringify(running));
    const cancelled = await s.rpc("tasks/cancel", { taskId: forever.taskId });
    check("tasks/cancel returns cancelled task", cancelled.result?.status === "cancelled", JSON.stringify(cancelled));
    const again = await s.rpc("tasks/cancel", { taskId: forever.taskId });
    check("cancelling a finished task is -32602", again.error?.code === -32602, JSON.stringify(again));
    const cancelledResult = await s.rpc("tasks/result", { taskId: forever.taskId });
    check("cancelled task result is an error", cancelledResult.result?.isError === true, JSON.stringify(cancelledResult));
    await sleep(150);
    check("tool loop sees cancellation and cleans up", (await cleanups(s)) === before + 1);

    // Isolation, listing, errors
    const other = await session("2025-11-25");
    const stolen = await other.rpc("tasks/get", { taskId: task.taskId });
    check("other sessions cannot see the task", stolen.error?.code === -32602, JSON.stringify(stolen));
    const listed = (await s.rpc("tasks/list", {})).result?.tasks?.map((t) => t.taskId) ?? [];
    check("tasks/list shows own tasks", listed.includes(task.taskId) && listed.includes(forever.taskId));
    check("tasks/list of another session is empty", (await other.rpc("tasks/list", {})).result?.tasks?.length === 0);
    check("invalid cursor is -32602", (await s.rpc("tasks/list", { cursor: "nope" })).error?.code === -32602);
    check("unknown task is -32602", (await s.rpc("tasks/get", { taskId: "deadbeef" })).error?.code === -32602);

    // A replaced tool fails its running tasks (scene reload)
    const orphan = (await s.rpc("tools/call", { name: "test_task_forever", arguments: {}, task: {} })).result.task;
    await s.rpc("tools/call", { name: "test_task_reload_tools", arguments: {} });
    let orphanStatus = null;
    for (let i = 0; i < 30 && orphanStatus?.status !== "failed"; i++) {
        await sleep(100);
        orphanStatus = (await s.rpc("tasks/get", { taskId: orphan.taskId })).result;
    }
    check("task fails when its tool is replaced", orphanStatus?.status === "failed", JSON.stringify(orphanStatus));

    // Ending the session cancels its tasks and stops the game code
    const beforeDelete = await cleanups(other);
    const dying = await session("2025-11-25");
    await dying.rpc("tools/call", { name: "test_task_forever", arguments: {}, task: {} });
    await sleep(100);
    await fetch(URL_, { method: "DELETE", headers: { "Mcp-Session-Id": dying.sid } });
    await sleep(150);
    check("DELETE cancels the session's tasks", (await cleanups(other)) === beforeDelete + 1);

    // Expiry: finished tasks are dropped after ttl; running ones fail and stop (min ttl is 10 s)
    const beforeExpiry = await cleanups(other);
    const done = (await other.rpc("tools/call", { name: "test_task_wait", arguments: { ms: 1 }, task: { ttl: 1 } })).result.task;
    const stuck = (await other.rpc("tools/call", { name: "test_task_forever", arguments: {}, task: { ttl: 1 } })).result.task;
    await other.rpc("tasks/result", { taskId: done.taskId });
    await sleep(11000);
    check("finished task is dropped after ttl", (await other.rpc("tasks/get", { taskId: done.taskId })).error?.code === -32602);
    check("running task expires and is dropped", (await other.rpc("tasks/get", { taskId: stuck.taskId })).error?.code === -32602);
    check("expired task stops the game code", (await cleanups(other)) === beforeExpiry + 1);

    // The official SDK client drives the same flow (create, poll, result)
    const client = new Client({ name: "spec-test-tasks", version: "0" });
    const transport = new StreamableHTTPClientTransport(new URL(URL_));
    await client.connect(transport);
    await client.listTools();
    const seen = [];
    let final = null;
    for await (const msg of client.experimental.tasks.callToolStream(
        { name: "test_task_wait", arguments: { ms: 200 } }, undefined, { task: { ttl: 60000 } })) {
        seen.push(msg.type);
        if (msg.type === "result") final = msg.result;
        if (msg.type === "error") final = { error: String(msg.error) };
    }
    check("SDK client: task created and result received", seen[0] === "taskCreated" && final?.content?.[0]?.text === "waited",
        `${seen.join(",")} ${JSON.stringify(final)}`);
    await transport.terminateSession();
    await client.close();
}

console.log("Protocol fixes: instructions, logging, requests, templates, completions, subscriptions, icons");
{
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

    async function session(version = "2025-11-25") {
        const init = await post({
            jsonrpc: "2.0", id: 1, method: "initialize",
            params: { protocolVersion: version, capabilities: { elicitation: {} }, clientInfo: { name: "proto", version: "0" } },
        });
        const sid = init.session;
        const headers = { "Mcp-Session-Id": sid, "MCP-Protocol-Version": version };
        await post({ jsonrpc: "2.0", method: "notifications/initialized" }, headers);
        let nextId = 200;
        const rpc = async (method, params) => (await post({ jsonrpc: "2.0", id: nextId++, method, params }, headers)).json;
        return { sid, headers, init: init.json, rpc };
    }

    // Opens the server->client SSE stream of a session and collects JSON messages.
    async function openStream(s) {
        const controller = new AbortController();
        const res = await fetch(URL_, { headers: { ...s.headers, Accept: "text/event-stream" }, signal: controller.signal });
        const messages = [];
        const reader = res.body.getReader();
        const decoder = new TextDecoder();
        let buffer = "";
        (async () => {
            try {
                for (;;) {
                    const { value, done } = await reader.read();
                    if (done) break;
                    buffer += decoder.decode(value, { stream: true });
                    let idx;
                    while ((idx = buffer.indexOf("\n\n")) !== -1) {
                        const event = buffer.slice(0, idx);
                        buffer = buffer.slice(idx + 2);
                        const data = event.split("\n").filter((l) => l.startsWith("data: ")).map((l) => l.slice(6)).join("");
                        try { messages.push(JSON.parse(data)); } catch {}
                    }
                }
            } catch {}
        })();
        await sleep(100);
        return { messages, close: () => controller.abort() };
    }

    const early = await post({ jsonrpc: "2.0", id: 1, method: "tools/list", params: {} });
    check("request before initialize is -32000", early.json?.error?.code === -32000, early.text);

    const a = await session();
    check("initialize returns instructions", a.init.result?.instructions === "Conformance runner: test fixtures only.");

    // Logging levels
    const streamA = await openStream(a);
    const b = await session();
    const streamB = await openStream(b);
    check("invalid log level is -32602", (await a.rpc("logging/setLevel", { level: "loud" })).error?.code === -32602);
    await a.rpc("logging/setLevel", { level: "info" });
    await a.rpc("tools/call", { name: "test_log_levels", arguments: {} });
    await sleep(200);
    const levels = (st) => st.messages.filter((m) => m.method === "notifications/message" && m.params?.logger === "fixture").map((m) => m.params.level);
    check("setLevel info filters debug for that session", JSON.stringify(levels(streamA)) === JSON.stringify(["info", "error"]), JSON.stringify(levels(streamA)));
    check("other sessions keep their own level", JSON.stringify(levels(streamB)) === JSON.stringify(["debug", "info", "error"]), JSON.stringify(levels(streamB)));

    // Server->client requests: timeout, cancellation, session binding
    const timedOut = await a.rpc("tools/call", { name: "test_ask_client", arguments: { timeout: 0.5 } });
    const timeoutResp = JSON.parse(timedOut.result.content[0].text);
    check("unanswered server request times out", timeoutResp.error?.code === -32001, JSON.stringify(timeoutResp));
    const asked = streamA.messages.filter((m) => m.method === "elicitation/create");
    const cancelled = streamA.messages.find((m) => m.method === "notifications/cancelled");
    check("request ids are unique counters", asked.length === 1 && /^srv-\d+$/.test(asked[0].id), JSON.stringify(asked));
    check("client is told to cancel on timeout", cancelled?.params?.requestId === asked[0]?.id, JSON.stringify(cancelled));

    // Answer from the wrong session is ignored; the right session's answer is used
    const pending = a.rpc("tools/call", { name: "test_ask_client", arguments: { timeout: 3 } });
    await sleep(300);
    const req = streamA.messages.filter((m) => m.method === "elicitation/create").at(-1);
    await post({ jsonrpc: "2.0", id: req.id, result: { action: "decline" } }, b.headers);
    await sleep(100);
    await post({ jsonrpc: "2.0", id: req.id, result: { action: "accept", content: { ok: true } } }, a.headers);
    const answered = JSON.parse((await pending).result.content[0].text);
    check("only the asked session can answer", answered.result?.action === "accept", JSON.stringify(answered));

    // Resource templates and completions
    const templates = (await a.rpc("resources/templates/list", {})).result?.resourceTemplates ?? [];
    check("templates are listed", templates.some((t) => t.uriTemplate === "fixture://item/{name}"), JSON.stringify(templates));
    const read = await a.rpc("resources/read", { uri: "fixture://item/pear%20tree" });
    check("template read gets decoded variables", read.result?.contents?.[0]?.text === "item:pear tree"
        && read.result.contents[0].uri === "fixture://item/pear%20tree", JSON.stringify(read));
    check("template does not match extra path segments", (await a.rpc("resources/read", { uri: "fixture://item/a/b" })).error?.code === -32002);
    check("unknown resource is -32002", (await a.rpc("resources/read", { uri: "fixture://nope" })).error?.code === -32002);
    const comp = await a.rpc("completion/complete", { ref: { type: "ref/resource", uri: "fixture://item/{name}" }, argument: { name: "name", value: "ap" } });
    check("completion filters template values", JSON.stringify(comp.result?.completion?.values) === JSON.stringify(["apple", "apricot"])
        && comp.result.completion.total === 2 && comp.result.completion.hasMore === false, JSON.stringify(comp));
    const noComp = await a.rpc("completion/complete", { ref: { type: "ref/resource", uri: "fixture://unknown/{x}" }, argument: { name: "x", value: "" } });
    check("unknown template completes to nothing", noComp.result?.completion?.values?.length === 0, JSON.stringify(noComp));
    check("completion without ref is -32602", (await a.rpc("completion/complete", {})).error?.code === -32602);

    // Subscriptions
    check("subscribing to an unknown resource is -32002", (await a.rpc("resources/subscribe", { uri: "fixture://nope" })).error?.code === -32002);
    await a.rpc("resources/subscribe", { uri: "fixture://counter" });
    await b.rpc("tools/call", { name: "test_bump_counter", arguments: { times: 20 } });
    await sleep(150);
    const updates = (st) => st.messages.filter((m) => m.method === "notifications/resources/updated" && m.params?.uri === "fixture://counter").length;
    check("subscriber gets resources/updated", updates(streamA) >= 1);
    check("updates are rate-limited", updates(streamA) <= 2, `${updates(streamA)} updates for 20 changes`);
    await sleep(400);
    check("the last change is still delivered", updates(streamA) === 2, `${updates(streamA)}`);
    check("non-subscribers get nothing", updates(streamB) === 0);
    await a.rpc("resources/unsubscribe", { uri: "fixture://counter" });
    await b.rpc("tools/call", { name: "test_bump_counter", arguments: {} });
    await sleep(400);
    check("unsubscribe stops updates", updates(streamA) === 2, `${updates(streamA)}`);

    // Icons and resource title
    const tools = Object.fromEntries((await a.rpc("tools/list", {})).result.tools.map((t) => [t.name, t]));
    const icon = tools.test_bump_counter?.icons?.[0];
    check("tool icon is a PNG data URI", icon?.mimeType === "image/png" && icon.src.startsWith("data:image/png;base64,iVBOR")
        && icon.sizes?.[0] === "48x48", JSON.stringify(icon)?.slice(0, 120));
    const counter = (await a.rpc("resources/list", {})).result.resources.find((r) => r.uri === "fixture://counter");
    check("resource has title and icon", counter?.title === "Fixture Counter" && counter?.icons?.[0]?.sizes?.[0] === "16x16", JSON.stringify(counter)?.slice(0, 160));

    streamA.close();
    streamB.close();
}

// Deprecated routes: /sse stays an alias of /mcp, and the HTTP+SSE transport
// (GET /sse, POST /message) keeps working there until 3.0.
{
    console.log("Deprecated /sse endpoint and HTTP+SSE transport");
    const sseUrl = new URL("/sse", URL_);
    const mcpUrl = new URL("/mcp", URL_);
    const init = {
        jsonrpc: "2.0", id: 1, method: "initialize",
        params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "alias-check", version: "1" } },
    };
    const aliasRes = await fetch(sseUrl, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream" },
        body: JSON.stringify(init),
    });
    const aliasText = await aliasRes.text();
    check("Streamable HTTP still works on /sse", aliasRes.status === 200 && aliasText.includes("2025-11-25") && aliasRes.headers.get("mcp-session-id"),
        `${aliasRes.status} ${aliasText.slice(0, 120)}`);

    const noSession = await fetch(mcpUrl, { headers: { Accept: "text/event-stream" } });
    await noSession.body?.cancel();
    check("GET /mcp without a session is 400 (HTTP+SSE only lives on /sse)", noSession.status === 400, `${noSession.status}`);

    const { SSEClientTransport } = await import("@modelcontextprotocol/sdk/client/sse.js");
    const legacy = new Client({ name: "legacy-sse-check", version: "1" });
    try {
        await legacy.connect(new SSEClientTransport(sseUrl));
        const listed = await legacy.listTools();
        check("HTTP+SSE client lists tools on /sse", listed.tools.length > 0, `${listed.tools.length} tools`);
    } catch (e) {
        check("HTTP+SSE client lists tools on /sse", false, String(e));
    } finally {
        await legacy.close().catch(() => {});
    }
}

console.log(failures === 0 ? "\nAll spec feature checks passed." : `\n${failures} check(s) failed.`);
process.exit(failures === 0 ? 0 : 1);
