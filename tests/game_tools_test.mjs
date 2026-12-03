// Checks the game-wide tools (screenshot, input, time, logs, exposed members) and the
// events extension (events/list, events/poll, events/stream, poll_game_events).
//
// Usage: node tests/game_tools_test.mjs [url]
// Expects the conformance runner scene to be running headless (see run_conformance_tests.sh).

import { sleep, check, modern, text, results } from "./lib/mcp_http.mjs";

const call = async (name, args = {}) => (await modern("tools/call", { name, arguments: args })).response?.result;
const structured = async (name, args = {}) => (await call(name, args))?.structuredContent;

console.log("Screenshot and input");
{
    const shot = await call("take_screenshot", {});
    check("screenshot explains the headless case", shot?.isError === true && /headless/.test(shot.content?.[0]?.text), JSON.stringify(shot));

    const tools = (await modern("tools/list")).response?.result?.tools ?? [];
    const input = tools.find((t) => t.name === "simulate_input");
    const actions = input?.inputSchema?.properties?.action?.enum ?? [];
    check("input schema lists game actions, not ui_*", actions.includes("mcp_test_jump") && !actions.some((a) => a.startsWith("ui_")), JSON.stringify(actions));

    const before = (await structured("test_input_stats")).jump_presses;
    const press = await call("simulate_input", { action: "mcp_test_jump", duration_ms: 50 });
    check("action press reaches the game", !press?.isError && (await structured("test_input_stats")).jump_presses === before + 1, text({ result: press }));
    await call("simulate_input", { key: "Space", duration_ms: 0 });
    check("key press reaches the game", (await structured("test_input_stats")).last_key === "Space");
    check("built-in ui_* actions are not allowed", (await call("simulate_input", { action: "ui_accept" }))?.isError === true);
    check("unknown key is an error", (await call("simulate_input", { key: "NotAKey" }))?.isError === true);
    check("two inputs at once are refused", (await call("simulate_input", { key: "A", action: "mcp_test_jump" }))?.isError === true);
}

console.log("Time control");
{
    const state = await structured("control_time", {});
    check("reports state without changes", state?.paused === false && state?.time_scale === 1, JSON.stringify(state));
    const paused = await structured("control_time", { paused: true });
    check("pauses the tree", paused?.paused === true);
    check("the server still answers while paused", (await modern("tools/list")).response?.result?.tools?.length > 0);
    const step = await structured("control_time", { step_frames: 5 });
    check("steps frames and pauses again", step?.stepped === 5 && step.paused === true && step.physics_frames >= paused.physics_frames + 5, JSON.stringify(step));
    const fast = await structured("control_time", { paused: false, time_scale: 100 });
    check("time scale is clamped", fast?.time_scale === 4 && fast.paused === false, JSON.stringify(fast));
    await call("control_time", { time_scale: 1 });
    check("bad argument types are errors", (await call("control_time", { paused: "yes" }))?.isError === true);
}

console.log("Log capture");
{
    const start = (await structured("get_game_logs", { min_level: "info", after_seq: 0, limit: 1 })).next_seq;
    await call("test_make_error", { marker: "m-4711" });
    const logs = await structured("get_game_logs", { after_seq: start, limit: 200 });
    const mine = logs.entries.filter((e) => e.message.includes("m-4711"));
    check("captures push_warning and push_error", mine.some((e) => e.level === "warning") && mine.some((e) => e.level === "error"), JSON.stringify(mine));
    check("entries carry a source location", mine.every((e) => typeof e.source === "string" && e.seq > start));
    const errorsOnly = await structured("get_game_logs", { after_seq: start, min_level: "error", limit: 200 });
    check("min_level filters", errorsOnly.entries.every((e) => e.level === "error") && errorsOnly.entries.some((e) => e.message.includes("m-4711")));
    const after = await structured("get_game_logs", { after_seq: logs.next_seq });
    check("after_seq pages past seen entries", !after.entries.some((e) => e.message.includes("m-4711")));
}

console.log("Exposed members");
{
    const listed = (await structured("list_exposed", {})).nodes.find((n) => n.path.endsWith("ExposedTarget"));
    const path = listed?.path;
    check("lists exposed properties only", listed && Object.keys(listed.properties).sort().join() === "label,speed,spot,tint", JSON.stringify(listed?.properties));
    check("properties have values, types and writability", listed?.properties.label.writable === false && listed.properties.spot.type === "[x, y]"
        && listed.properties.speed.value === 1);
    check("methods list their arguments", listed?.methods.find((m) => m.name === "move_by")?.args.map((a) => a.type).join() === "[x, y],an integer",
        JSON.stringify(listed?.methods));

    const set = (property, value) => call("set_exposed_property", { node_path: path, property, value });
    check("sets a number", !(await set("speed", 2.5))?.isError);
    check("sets a Vector2 from [x, y]", /\[3(\.0)?,4(\.0)?\]/.test(text({ result: await set("spot", [3, 4]) })));
    check("sets a Color from a hex string", /ff0000ff/.test(text({ result: await set("tint", "#ff0000") })));
    check("read-only property is refused", /read-only/.test(text({ result: await set("label", "x") })));
    check("unexposed property is refused", /not exposed/.test(text({ result: await set("hidden_secret", 1) })));
    check("wrong value type is refused", /Invalid value/.test(text({ result: await set("speed", "fast") })));
    const again = (await structured("list_exposed", {})).nodes.find((n) => n.path === path);
    check("list shows the new values", again?.properties.speed.value === 2.5);

    const run = (method, args) => call("call_exposed_method", { node_path: path, method, args });
    check("calls a method with converted arguments", text({ result: await run("add", [2, 3]) })?.endsWith("-> 5"));
    check("non-integer for an int argument is refused", (await run("add", [2.5, 1]))?.isError === true);
    check("default arguments may be left out", /\[4(\.0)?,6(\.0)?\]/.test(text({ result: await run("move_by", [[1, 2]]) })));
    check("too many arguments are refused", (await run("add", [1, 2, 3]))?.isError === true);
    check("coroutine methods are awaited", text({ result: await run("wait_and_echo", ["hi"]) })?.endsWith("\"echo:hi\""));
    check("unexposed method is refused", /not exposed/.test(text({ result: await run("queue_free", []) })));
}

console.log("Events extension");
{
    const discover = (await modern("server/discover")).response?.result;
    check("discover advertises events with listChanged", discover?.capabilities?.extensions?.["io.modelcontextprotocol/events"]?.listChanged === true);
    const list = (await modern("events/list")).response?.result?.events ?? [];
    const ping = list.find((e) => e.name === "fixture.ping");
    check("events/list describes the type", JSON.stringify(ping?.delivery) === JSON.stringify(["poll", "push"]) && ping.payloadSchema?.type === "object");

    const poll = async (params) => (await modern("events/poll", { name: "fixture.ping", ...params })).response;
    const start = (await poll({ arguments: {}, cursor: null })).result;
    check("null cursor starts from now", start.events.length === 0 && typeof start.cursor === "string" && start.nextPollMs > 0);
    await call("test_emit_event", { count: 3, team: "red" });
    await call("test_emit_event", { count: 2, team: "blue" });
    const red = (await poll({ arguments: { team: "red" }, cursor: start.cursor })).result;
    check("arguments filter on payload fields", red.events.length === 3 && red.events.every((e) => e.data.team === "red" && e.eventId && e.timestamp), JSON.stringify(red.events));
    check("events carry no per-event cursor in poll", red.events.every((e) => !("cursor" in e)));
    const none = (await poll({ arguments: { team: "red" }, cursor: red.cursor })).result;
    check("the returned cursor moves past seen events", none.events.length === 0 && none.truncated === false);
    const page = (await poll({ arguments: {}, cursor: start.cursor, maxEvents: 2 })).result;
    check("maxEvents pages with hasMore", page.events.length === 2 && page.hasMore === true);
    const rest = (await poll({ arguments: {}, cursor: page.cursor })).result;
    check("the next page continues", rest.events.length === 3 && rest.hasMore === false && rest.events[0].data.n === 2, JSON.stringify(rest.events.map((e) => e.data)));
    check("a foreign cursor reports truncated", (await poll({ arguments: {}, cursor: "beef.3" })).result?.truncated === true);
    const unknown = await modern("events/poll", { name: "nope", arguments: {}, cursor: null });
    check("unknown event type is -32023", unknown.response?.error?.code === -32023 && unknown.response.error.data?.kind === "event");
    const badHeader = await modern("events/poll", { name: "fixture.ping", arguments: {}, cursor: null }, { headers: { "Mcp-Name": "other" } });
    check("Mcp-Name must match the event name", badHeader.status === 400 && badHeader.response?.error?.code === -32020);
    const webhook = await modern("events/subscribe", { name: "fixture.ping", arguments: {} });
    check("webhook delivery is unsupported (-32026)", webhook.response?.error?.code === -32026);

    const controller = new AbortController();
    const stream = await modern("events/stream", { name: "fixture.ping", arguments: { team: "blue" }, cursor: null, heartbeatMs: 1000 },
        { background: true, signal: controller.signal });
    await sleep(150);
    await call("test_emit_event", { count: 2, team: "blue" });
    await call("test_emit_event", { count: 1, team: "red" });
    await sleep(5800);
    const [active, ...rest2] = stream.messages;
    const delivered = rest2.filter((m) => m.method === "notifications/events/event");
    check("stream starts with notifications/events/active", active?.method === "notifications/events/active" && active.params.heartbeatMs === 5000,
        JSON.stringify(active));
    check("stream delivers matching events with cursors", delivered.length === 2 && delivered.every((m) => m.params.data.team === "blue" && m.params.cursor));
    check("stream messages carry the subscription id", stream.messages.every((m) => m.params?._meta?.["io.modelcontextprotocol/subscriptionId"] !== undefined));
    check("quiet streams get heartbeats", rest2.some((m) => m.method === "notifications/events/heartbeat" && m.params.cursor));
    controller.abort();

    const legacyList = JSON.parse(text({ result: await call("poll_game_events", {}) }) ?? "{}");
    check("poll_game_events lists event types", legacyList.eventTypes?.some((t) => t.name === "fixture.ping"));
    const first = JSON.parse(text({ result: await call("poll_game_events", { name: "fixture.ping", cursor: null }) }));
    await call("test_emit_event", { count: 1, team: "green" });
    const next = JSON.parse(text({ result: await call("poll_game_events", { name: "fixture.ping", cursor: first.cursor }) }));
    check("poll_game_events reads the same events", next.events?.length === 1 && next.events[0].data.team === "green", JSON.stringify(next));

    const listenController = new AbortController();
    const listen = await modern("subscriptions/listen", { notifications: { eventsListChanged: true } }, { background: true, signal: listenController.signal });
    await sleep(100);
    await call("test_toggle_event_type");
    await call("test_toggle_event_type");
    await sleep(200);
    check("listen honors eventsListChanged", listen.messages[0]?.params?.notifications?.eventsListChanged === true
        && listen.messages.filter((m) => m.method === "notifications/events/list_changed").length === 2);
    listenController.abort();
}

console.log(results.failures === 0 ? "\nAll game tool checks passed." : `\n${results.failures} check(s) failed.`);
process.exit(results.failures === 0 ? 0 : 1);
