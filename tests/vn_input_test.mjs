// Checks the visual novel's input tools against the real scene:
// vn_ask_reader (input_required: 2026-07-28 retry and the legacy elicitation bridge)
// and vn_wait_for_reader (a task that finishes when the reader picks a choice).
//
// Usage: node tests/vn_input_test.mjs [url]
// Expects addons/mcp_server/examples/visual_novel_demo.tscn to be running (port 9092 in run_conformance_tests.sh).

import { URL_, sleep, check, readSse, modern, withTasks, results } from "./lib/mcp_http.mjs";

const parse = (res) => { try { return JSON.parse(res?.result?.content?.[0]?.text); } catch { return null; } };
const call = async (name, args = {}, options = {}) => (await modern("tools/call", { name, arguments: args, ...(options.params ?? {}) }, options)).response;
const ask = (params = {}, options = {}) => call("vn_ask_reader", {}, { ...options, params });
const accept = (choice) => ({ reader_choice: { action: "accept", content: { choice } } });

await call("vn_jump", { node_id: "start", reset: true });

console.log("vn_ask_reader (2026-07-28)");
{
    const noForms = await ask({}, { caps: {} });
    check("clients without elicitation get a tool error", noForms?.result?.isError === true);

    const first = (await ask())?.result;
    const options = first?.inputRequests?.reader_choice?.params?.requestedSchema?.properties?.choice?.enum;
    check("asks with the scene's choices", first?.resultType === "input_required" && options?.includes("Check the lamp") && typeof first.requestState === "string",
        JSON.stringify(first));
    const done = parse(await ask({ inputResponses: accept("Check the lamp"), requestState: first.requestState }));
    check("the answer moves the story", done?.chosen === true && done.id === "lamp", JSON.stringify(done));

    const stale = (await ask())?.result;
    await call("vn_choose", { choice_index: 0 }); // the story moves on: lamp -> lamp_search
    const reasked = (await ask({ inputResponses: accept("Search the lamp room"), requestState: stale.requestState }))?.result;
    check("an answer about an old scene asks again",
        reasked?.resultType === "input_required" && reasked.inputRequests.reader_choice.params.requestedSchema.properties.choice.enum.includes("Follow the prints outside"),
        JSON.stringify(reasked));
    const declined = parse(await ask({ inputResponses: { reader_choice: { action: "decline" } }, requestState: reasked.requestState }));
    check("a declined question leaves the story where it is", declined?.chosen === false && parse(await call("vn_get_current"))?.id === "lamp_search");
}

console.log("vn_ask_reader (legacy client answers an elicitation request)");
{
    const post = (body, headers = {}) => fetch(URL_, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...headers },
        body: JSON.stringify(body),
    });
    const init = await post({ jsonrpc: "2.0", id: 1, method: "initialize",
        params: { protocolVersion: "2025-11-25", capabilities: { elicitation: {} }, clientInfo: { name: "vn", version: "0" } } });
    const headers = { "Mcp-Session-Id": init.headers.get("mcp-session-id"), "MCP-Protocol-Version": "2025-11-25" };
    await post({ jsonrpc: "2.0", method: "notifications/initialized" }, headers);
    const controller = new AbortController();
    const messages = [];
    readSse(await fetch(URL_, { headers: { ...headers, Accept: "text/event-stream" }, signal: controller.signal }), messages);
    await sleep(100);
    const pending = post({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "vn_ask_reader", arguments: {} } }, headers).then((r) => r.json());
    await sleep(300);
    const req = messages.find((m) => m.method === "elicitation/create");
    check("the question arrives as elicitation/create", req?.params?.requestedSchema?.properties?.choice?.enum?.includes("Pocket the feather and find Tobin"),
        JSON.stringify(req));
    await post({ jsonrpc: "2.0", id: req?.id, result: { action: "accept", content: { choice: "Pocket the feather and find Tobin" } } }, headers);
    const result = parse(await pending);
    check("the legacy answer moves the story", result?.chosen === true && result.id === "dock" && result.flags.includes("found_feather"), JSON.stringify(result));
    controller.abort();
}

console.log("vn_wait_for_reader");
{
    const created = (await call("vn_wait_for_reader", {}, withTasks))?.result;
    check("runs as a task for clients with the tasks extension", created?.resultType === "task" && created.status === "working", JSON.stringify(created));
    await sleep(200);
    await call("vn_choose", { choice_index: 0 }); // dock -> dock_lens, like a reader click
    let task = null;
    for (let i = 0; i < 20 && task?.status !== "completed"; i++) {
        await sleep(100);
        task = (await modern("tasks/get", { taskId: created.taskId }, withTasks)).response?.result;
    }
    const view = parse({ result: task?.result });
    check("the task finishes with the new scene", task?.status === "completed" && view?.moved === true && view.from === "dock" && view.id === "dock_lens",
        JSON.stringify(task));
    const quiet = parse(await call("vn_wait_for_reader", { timeout_seconds: 1 }));
    check("a plain call gives up after timeout_seconds", quiet?.moved === false && quiet.reason === "timeout", JSON.stringify(quiet));
}

console.log(results.failures === 0 ? "\nAll visual novel input checks passed." : `\n${results.failures} check(s) failed.`);
process.exit(results.failures === 0 ? 0 : 1);
