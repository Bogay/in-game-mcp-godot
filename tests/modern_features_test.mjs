// Checks for protocol 2026-07-28 behaviour the conformance suite does not cover, and for
// the bridges that keep both protocol eras working on one endpoint:
// discovery, logs and progress on the response stream, subscriptions/listen,
// cancellation by closing the stream, x-mcp-header validation, signed requestState,
// and input requests answered by legacy (2025-11-25) clients.
//
// Usage: node tests/modern_features_test.mjs [url]
// Expects the conformance runner scene to be running (see run_conformance_tests.sh).

const URL_ = process.argv[2] ?? "http://127.0.0.1:9090/sse";
const VERSION = "2026-07-28";
const TASKS = "io.modelcontextprotocol/tasks";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let failures = 0;
let nextId = 1;

function check(name, cond, detail = "") {
    if (cond) {
        console.log(`  ✓ ${name}`);
    } else {
        failures++;
        console.log(`  ✗ ${name}${detail ? ` — ${detail}` : ""}`);
    }
}

// Reads an SSE body, pushing each JSON message into `messages`. Resolves when the stream ends.
async function readSse(res, messages) {
    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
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
                if (data) {
                    try { messages.push(JSON.parse(data)); } catch {}
                }
            }
        }
    } catch {}
}

function modernBody(method, params = {}, { caps = { elicitation: {}, sampling: {}, roots: {} }, meta = {} } = {}) {
    return {
        jsonrpc: "2.0", id: nextId++, method,
        params: {
            ...params,
            _meta: {
                "io.modelcontextprotocol/protocolVersion": VERSION,
                "io.modelcontextprotocol/clientCapabilities": caps,
                ...meta,
                ...(params._meta ?? {}),
            },
        },
    };
}

function modernHeaders(method, params = {}) {
    const headers = {
        "Content-Type": "application/json",
        Accept: "application/json, text/event-stream",
        "MCP-Protocol-Version": VERSION,
        "Mcp-Method": method,
    };
    const name = method === "resources/read" ? params.uri : method.startsWith("tasks/") ? params.taskId : params.name;
    if (typeof name === "string") headers["Mcp-Name"] = name;
    return headers;
}

// One modern request. Returns { status, response, messages } where messages holds
// everything on an SSE response (notifications and the final response).
async function modern(method, params = {}, options = {}) {
    const res = await fetch(URL_, {
        method: "POST",
        headers: { ...modernHeaders(method, params), ...(options.headers ?? {}) },
        body: JSON.stringify(modernBody(method, params, options)),
        signal: options.signal,
    });
    const messages = [];
    if ((res.headers.get("content-type") ?? "").startsWith("text/event-stream")) {
        if (options.background) {
            readSse(res, messages);
            return { status: res.status, messages };
        }
        await readSse(res, messages);
    } else {
        const text = await res.text();
        try { messages.push(JSON.parse(text)); } catch {}
    }
    const response = messages.find((m) => "result" in m || "error" in m) ?? null;
    return { status: res.status, response, messages };
}

const text = (r) => r?.result?.content?.[0]?.text;
const withTasks = { caps: { elicitation: {}, extensions: { [TASKS]: {} } } };

console.log("Discovery and era selection");
{
    const d = await modern("server/discover");
    const r = d.response?.result;
    check("server/discover lists only stateless versions", JSON.stringify(r?.supportedVersions) === JSON.stringify([VERSION]), JSON.stringify(r?.supportedVersions));
    check("discover advertises the tasks extension", r?.capabilities?.extensions?.[TASKS] !== undefined);
    check("discover has serverInfo in _meta", r?._meta?.["io.modelcontextprotocol/serverInfo"]?.name === "godot-in-game-mcp-server");
    check("discover has instructions and caching hints", r?.instructions === "Conformance runner: test fixtures only."
        && Number.isInteger(r?.ttlMs) && r?.cacheScope === "private");

    const init = await modern("initialize", { protocolVersion: VERSION, capabilities: {}, clientInfo: { name: "x", version: "0" } });
    check("initialize with modern _meta is 404 / -32601", init.status === 404 && init.response?.error?.code === -32601, JSON.stringify(init.response));

    const legacy = await fetch(URL_, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize",
            params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "legacy", version: "0" } } }),
    });
    const legacyJson = await legacy.json();
    check("legacy initialize still works on the same endpoint", legacyJson.result?.protocolVersion === "2025-11-25"
        && !!legacy.headers.get("mcp-session-id") && legacyJson.result?.capabilities?.extensions === undefined);

    const list = await modern("tools/list");
    const names = list.response?.result?.tools?.map((t) => t.name) ?? [];
    check("tool with a valid x-mcp-header is listed", names.includes("test_custom_header"));
    check("tool with an invalid x-mcp-header is refused", !names.includes("test_bad_header_tool"));
}

console.log("Logs and progress on the response stream");
{
    const quiet = await modern("tools/call", { name: "test_logging_tool", arguments: {} });
    check("no logs without _meta logLevel", !quiet.messages.some((m) => m.method === "notifications/message") && text(quiet.response) === "logged");

    const warn = await modern("tools/call", { name: "test_logging_tool", arguments: {} }, { meta: { "io.modelcontextprotocol/logLevel": "warning" } });
    const levels = warn.messages.filter((m) => m.method === "notifications/message").map((m) => m.params.level);
    check("logLevel filters logs and they ride the response stream", JSON.stringify(levels) === JSON.stringify(["warning"]), JSON.stringify(levels));
    check("final response ends the log stream", text(warn.messages.at(-1)) === "logged");

    const prog = await modern("tools/call", { name: "test_tool_with_progress", arguments: {}, _meta: { progressToken: "p1" } });
    const steps = prog.messages.filter((m) => m.method === "notifications/progress" && m.params.progressToken === "p1").map((m) => m.params.progress);
    check("progress goes on the request's own stream", JSON.stringify(steps) === JSON.stringify([0, 50, 100]), JSON.stringify(steps));
}

console.log("subscriptions/listen");
{
    const controller = new AbortController();
    const listen = await modern("subscriptions/listen", {
        notifications: { toolsListChanged: true, resourceSubscriptions: ["fixture://counter"], promptsListChanged: false },
    }, { background: true, signal: controller.signal });
    await sleep(150);
    const ack = listen.messages[0];
    const subId = ack?.params?._meta?.["io.modelcontextprotocol/subscriptionId"];
    check("acknowledgement comes first with the honored filter", ack?.method === "notifications/subscriptions/acknowledged"
        && ack.params.notifications.toolsListChanged === true && !("promptsListChanged" in ack.params.notifications), JSON.stringify(ack));

    await modern("tools/call", { name: "test_bump_counter", arguments: { times: 5 } });
    await modern("tools/call", { name: "test_trigger_tool_change", arguments: {} });
    await modern("tools/call", { name: "test_trigger_tool_change", arguments: {} }); // remove the tool again
    await sleep(500);
    const updates = listen.messages.filter((m) => m.method === "notifications/resources/updated" && m.params.uri === "fixture://counter");
    const toolChanges = listen.messages.filter((m) => m.method === "notifications/tools/list_changed");
    check("resource updates reach the listen stream (rate-limited)", updates.length >= 1 && updates.length <= 2, `${updates.length}`);
    check("tools list_changed reaches the listen stream", toolChanges.length === 2, `${toolChanges.length}`);
    check("every message carries the subscription id",
        listen.messages.every((m) => m.params?._meta?.["io.modelcontextprotocol/subscriptionId"] === subId), JSON.stringify(listen.messages.map((m) => m.params?._meta)));
    check("no unrequested notification types", !listen.messages.some((m) => m.method === "notifications/resources/list_changed"
        || m.method === "notifications/prompts/list_changed"));
    controller.abort();

    // Task status notifications for the task IDs a stream asked for
    const created = await modern("tools/call", { name: "slow_compute", arguments: { seconds: 0.6 } }, withTasks);
    const taskId = created.response?.result?.taskId;
    const taskController = new AbortController();
    const taskListen = await modern("subscriptions/listen", { notifications: { taskIds: [taskId] } },
        { ...withTasks, background: true, signal: taskController.signal });
    await sleep(1200);
    const taskNotes = taskListen.messages.filter((m) => m.method === "notifications/tasks");
    check("notifications/tasks reports the finished task", taskNotes.some((m) => m.params.taskId === taskId && m.params.status === "completed"
        && m.params.result?.content?.[0]?.text?.startsWith("Computed")), JSON.stringify(taskNotes).slice(0, 300));
    taskController.abort();
}

console.log("Cancellation and server requests");
{
    const cleanups = async () => (await modern("tools/call", { name: "test_task_cleanups", arguments: {} })).response?.result?.structuredContent?.count;
    const before = await cleanups();
    const controller = new AbortController();
    const call = modern("tools/call", { name: "slow_compute", arguments: { seconds: 5 } }, { signal: controller.signal }).catch(() => null);
    await sleep(300);
    controller.abort();
    await call;
    await sleep(300);
    check("closing the response stream cancels the tool", (await cleanups()) === before + 1);

    const ask = await modern("tools/call", { name: "test_ask_client", arguments: { timeout: 5 } });
    const asked = JSON.parse(text(ask.response) ?? "{}");
    check("server->client requests fail at once on modern requests", asked.error?.code === -32600, JSON.stringify(asked));
}

console.log("requestState and capabilities");
{
    const first = await modern("tools/call", { name: "test_input_required_result_request_state", arguments: {} });
    const state = first.response?.result?.requestState;
    check("requestState is issued", typeof state === "string" && state.includes("."));
    const answer = { confirm: { action: "accept", content: { ok: true } } };
    const ok = await modern("tools/call", { name: "test_input_required_result_request_state", arguments: {}, inputResponses: answer, requestState: state });
    check("echoed requestState is accepted", text(ok.response)?.startsWith("state-ok"), JSON.stringify(ok.response));
    const moved = await modern("tools/call", { name: "test_input_required_result_tampered_state", arguments: {}, inputResponses: answer, requestState: state });
    check("requestState of another tool is rejected", moved.response?.error?.code === -32602, JSON.stringify(moved.response));

    const noCaps = await modern("tools/call", { name: "test_input_required_result_elicitation", arguments: {} }, { caps: {} });
    check("input request for an undeclared capability is -32021 / 400", noCaps.status === 400 && noCaps.response?.error?.code === -32021
        && noCaps.response.error.data?.requiredCapabilities?.elicitation !== undefined, JSON.stringify(noCaps.response));

    const required = await modern("tools/call", { name: "failing_job", arguments: {} }, { caps: {} });
    check("required task without the extension is -32021", required.response?.error?.code === -32021
        && required.response.error.data?.requiredCapabilities?.extensions?.[TASKS] !== undefined);
}

console.log("Legacy clients answer input requests (bridge)");
{
    async function legacySession(capabilities) {
        const post = async (body, headers = {}) => fetch(URL_, {
            method: "POST",
            headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...headers },
            body: JSON.stringify(body),
        });
        const init = await post({ jsonrpc: "2.0", id: 1, method: "initialize",
            params: { protocolVersion: "2025-11-25", capabilities, clientInfo: { name: "bridge", version: "0" } } });
        const headers = { "Mcp-Session-Id": init.headers.get("mcp-session-id"), "MCP-Protocol-Version": "2025-11-25" };
        await post({ jsonrpc: "2.0", method: "notifications/initialized" }, headers);
        const controller = new AbortController();
        const messages = [];
        const stream = await fetch(URL_, { headers: { ...headers, Accept: "text/event-stream" }, signal: controller.signal });
        readSse(stream, messages);
        await sleep(100);
        let id = 100;
        return {
            messages,
            rpc: async (method, params) => (await (await post({ jsonrpc: "2.0", id: id++, method, params }, headers)).json()),
            answer: (reqId, result) => post({ jsonrpc: "2.0", id: reqId, result }, headers),
            close: () => controller.abort(),
        };
    }

    const s = await legacySession({ elicitation: {} });
    const pending = s.rpc("tools/call", { name: "test_input_required_result_elicitation", arguments: {} });
    await sleep(300);
    const req = s.messages.find((m) => m.method === "elicitation/create");
    check("input request becomes elicitation/create", req?.params?.message === "What is your name?", JSON.stringify(req));
    await s.answer(req?.id, { action: "accept", content: { name: "Ada" } });
    check("tool finishes with the answer", text(await pending) === "Hello, Ada!");

    // Task waiting for input (request_input inside a legacy task)
    const created = await s.rpc("tools/call", { name: "confirm_delete", arguments: {}, task: { ttl: 60000 } });
    const taskId = created.result?.task?.taskId;
    await sleep(300);
    const taskReq = s.messages.find((m) => m.method === "elicitation/create" && m.params?._meta?.["io.modelcontextprotocol/related-task"]?.taskId === taskId);
    const status = (await s.rpc("tasks/get", { taskId })).result?.status;
    check("legacy task waits in input_required", status === "input_required" && !!taskReq, status);
    await s.answer(taskReq?.id, { action: "accept", content: { confirm: true } });
    const result = await s.rpc("tasks/result", { taskId });
    check("legacy task finishes after the answer", text(result) === "Deleted.", JSON.stringify(result));
    s.close();

    const plain = await legacySession({});
    const refused = await plain.rpc("tools/call", { name: "test_input_required_result_elicitation", arguments: {} });
    check("client without elicitation gets a tool error", refused.result?.isError === true && /needs input/.test(text(refused)), JSON.stringify(refused));
    plain.close();
}

console.log(failures === 0 ? "\nAll 2026-07-28 feature checks passed." : `\n${failures} check(s) failed.`);
process.exit(failures === 0 ? 0 : 1);
