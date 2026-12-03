// Checks the Rust (godot-rust) example tools against a real server, in both protocol eras:
// manifests, calls, a Signal-based task (complete and cancel), input requests, a resource
// with update notifications, a duck-typed command group, and tools/list_changed.
//
// Usage: node tests/gdextension_test.mjs [url]
// tests/gdextension/build_and_test.sh builds the crate and starts the scene (port 9094).

import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";
import { ElicitRequestSchema } from "@modelcontextprotocol/sdk/types.js";
import { URL_, sleep, check, readSse, modern, text, withTasks, results } from "./lib/mcp_http.mjs";

const call = async (name, args = {}, options = {}) =>
    (await modern("tools/call", { name, arguments: args, ...(options.params ?? {}) }, options)).response;
const stats = async () => (await call("rust_stats"))?.result?.structuredContent;

// A legacy (2025-11-25) session with its GET notification stream.
async function legacySession() {
    let nextId = 1;
    const post = (body, headers = {}) => fetch(URL_, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...headers },
        body: JSON.stringify(body),
    });
    const init = await post({ jsonrpc: "2.0", id: nextId++, method: "initialize",
        params: { protocolVersion: "2025-11-25", capabilities: { tasks: { requests: { tools: { call: {} } } } }, clientInfo: { name: "gdext", version: "0" } } });
    const headers = { "Mcp-Session-Id": init.headers.get("mcp-session-id"), "MCP-Protocol-Version": "2025-11-25" };
    await post({ jsonrpc: "2.0", method: "notifications/initialized" }, headers);
    const controller = new AbortController();
    const messages = [];
    readSse(await fetch(URL_, { headers: { ...headers, Accept: "text/event-stream" }, signal: controller.signal }), messages);
    await sleep(100);
    const rpc = async (method, params) => (await post({ jsonrpc: "2.0", id: nextId++, method, params }, headers)).json();
    return { rpc, messages, close: () => controller.abort() };
}

async function waitForTask(get, taskId, ms = 5000) {
    const end = Date.now() + ms;
    let task;
    while (Date.now() < end) {
        task = await get(taskId);
        if (["completed", "failed", "cancelled"].includes(task?.status)) return task;
        await sleep(100);
    }
    return task;
}

console.log("Manifests");
{
    const tools = Object.fromEntries(((await modern("tools/list")).response?.result?.tools ?? []).map((t) => [t.name, t]));
    check("every Rust tool is listed", ["rust_stats", "rust_countdown", "rust_ask_color", "rust_group_echo", "rust_add", "rust_set_ask_enabled"]
        .every((n) => n in tools), Object.keys(tools).join(", "));
    const s = tools.rust_stats;
    check("rust_stats has title, annotations and outputSchema", s?.title === "Rust Stats" && s.annotations?.readOnlyHint === true
        && s.outputSchema?.required?.includes("countdowns_finished"), JSON.stringify(s));
    check("rust_countdown advertises taskSupport optional", tools.rust_countdown?.execution?.taskSupport === "optional"
        && tools.rust_countdown.inputSchema?.properties?.ticks?.maximum === 600, JSON.stringify(tools.rust_countdown));
    check("the command group tool is prefixed and has a schema", tools.rust_group_echo?.inputSchema?.required?.includes("text"));
    check("the Callable tool keeps its title and annotations", tools.rust_add?.title === "Add (Rust)" && tools.rust_add.annotations?.idempotentHint === true);
}

console.log("Calls (2026-07-28)");
{
    const st = await call("rust_stats");
    check("structuredContent comes from Rust", Number.isInteger(st?.result?.structuredContent?.physics_frames)
        && JSON.parse(text(st)).sums_computed === st.result.structuredContent.sums_computed, JSON.stringify(st));
    check("the Callable tool adds", text(await call("rust_add", { a: 2, b: 3.5 })) === "5.5");
    check("bad arguments give a tool error", (await call("rust_add", { a: 1 }))?.result?.isError === true);
    check("the group tool echoes", text(await call("rust_group_echo", { text: "crab" })) === "crab");
    check("without a task the countdown answers at once", /at once/.test(text(await call("rust_countdown", { ticks: 5 })) ?? ""));
}

console.log("Tasks (Signal results)");
{
    const before = (await stats())?.countdowns_finished;
    const created = (await call("rust_countdown", { ticks: 20 }, withTasks))?.result;
    check("a task-capable client gets a task", created?.resultType === "task" && typeof created.taskId === "string", JSON.stringify(created));
    const get = async (taskId) => (await modern("tasks/get", { taskId }, withTasks)).response?.result;
    const done = await waitForTask(get, created?.taskId);
    check("the task completes when Rust emits the signal", done?.status === "completed" && done.result?.content?.[0]?.text === "Counted 20 ticks.",
        JSON.stringify(done));
    check("the counter went up", (await stats())?.countdowns_finished === before + 1);

    const long = (await call("rust_countdown", { ticks: 600 }, withTasks))?.result;
    await sleep(400);
    const mid = await get(long?.taskId);
    check("progress shows in statusMessage", mid?.status === "working" && /\d+\/600 ticks/.test(mid.statusMessage ?? ""), JSON.stringify(mid));
    await modern("tasks/cancel", { taskId: long?.taskId }, withTasks);
    await sleep(200);
    check("cancelling stops the countdown", (await get(long?.taskId))?.status === "cancelled" && (await stats())?.countdowns_finished === before + 1);

    // Two at once: each call has its own signal.
    const [a, b] = await Promise.all([call("rust_countdown", { ticks: 10 }, withTasks), call("rust_countdown", { ticks: 25 }, withTasks)]);
    const [da, db] = await Promise.all([waitForTask(get, a?.result?.taskId), waitForTask(get, b?.result?.taskId)]);
    check("concurrent tasks finish with their own results", da?.result?.content?.[0]?.text === "Counted 10 ticks."
        && db?.result?.content?.[0]?.text === "Counted 25 ticks.", JSON.stringify([da?.result, db?.result]));

    const session = await legacySession();
    const legacy = (await session.rpc("tools/call", { name: "rust_countdown", arguments: { ticks: 15 }, task: { ttl: 60000 } }))?.result?.task;
    const legacyDone = await waitForTask(async (taskId) => (await session.rpc("tasks/get", { taskId }))?.result, legacy?.taskId);
    const legacyResult = (await session.rpc("tasks/result", { taskId: legacy?.taskId }))?.result;
    check("legacy task-augmented calls work too", legacyDone?.status === "completed" && legacyResult?.content?.[0]?.text === "Counted 15 ticks.",
        JSON.stringify([legacyDone, legacyResult]));
    session.close();
}

console.log("Input requests");
{
    const first = (await call("rust_ask_color"))?.result;
    check("asks with an elicitation form", first?.resultType === "input_required"
        && first.inputRequests?.color?.params?.requestedSchema?.properties?.color?.enum?.includes("green") && typeof first.requestState === "string",
        JSON.stringify(first));
    const answer = { color: { action: "accept", content: { color: "green" } } };
    check("the retry with the answer finishes", text(await call("rust_ask_color", {}, { params: { inputResponses: answer, requestState: first?.requestState } }))
        === "The crab is green now.");
    check("an answer without the signed state is refused", (await call("rust_ask_color", {}, { params: { inputResponses: answer } }))?.result?.isError === true);
    check("clients without elicitation get a tool error", (await call("rust_ask_color", {}, { caps: {} }))?.result?.isError === true);

    const client = new Client({ name: "gdext-sdk", version: "0" }, { capabilities: { elicitation: {} } });
    client.setRequestHandler(ElicitRequestSchema, async () => ({ action: "accept", content: { color: "blue" } }));
    await client.connect(new StreamableHTTPClientTransport(new URL(URL_)));
    const r = await client.callTool({ name: "rust_ask_color", arguments: {} });
    check("legacy SDK clients answer through elicitation/create", r.content?.[0]?.text === "The crab is blue now.", JSON.stringify(r));
    const sum = await client.callTool({ name: "rust_add", arguments: { a: 40, b: 2 } });
    check("legacy SDK calls reach Rust", sum.content?.[0]?.text === "42");
    await client.close();
}

console.log("Resource and notifications");
{
    const read = (await modern("resources/read", { uri: "rust://stats" })).response?.result?.contents?.[0];
    const data = JSON.parse(read?.text ?? "null");
    check("rust://stats reads as JSON from a String", read?.mimeType === "application/json" && Number.isInteger(data?.sums_computed), JSON.stringify(read));

    const session = await legacySession();
    await session.rpc("resources/subscribe", { uri: "rust://stats" });
    await session.rpc("tools/call", { name: "rust_add", arguments: { a: 1, b: 1 } });
    await sleep(500);
    check("changing the counters sends resources/updated", session.messages.some((m) => m.method === "notifications/resources/updated"
        && m.params?.uri === "rust://stats"), JSON.stringify(session.messages));

    await session.rpc("tools/call", { name: "rust_set_ask_enabled", arguments: { enabled: false } });
    await sleep(300);
    const listed = (await session.rpc("tools/list", {}))?.result?.tools?.map((t) => t.name) ?? [];
    check("unregistering from Rust sends tools/list_changed", session.messages.some((m) => m.method === "notifications/tools/list_changed")
        && !listed.includes("rust_ask_color"), listed.join(", "));
    await session.rpc("tools/call", { name: "rust_set_ask_enabled", arguments: { enabled: true } });
    await sleep(300);
    check("registering it again lists it", ((await session.rpc("tools/list", {}))?.result?.tools ?? []).some((t) => t.name === "rust_ask_color"));
    session.close();
}

console.log(results.failures === 0 ? "\nAll GDExtension checks passed." : `\n${results.failures} check(s) failed.`);
process.exit(results.failures === 0 ? 0 : 1);
