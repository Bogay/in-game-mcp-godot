// End-to-end checks for the task-capable AoE demo tools (aoe_command_units, aoe_spawn_unit).
// Runs against the real game simulation, so it takes a few seconds of game time.
//
// Usage: node tests/aoe_tasks_test.mjs [url]
// Expects addons/mcp_server/examples/aoe_demo.tscn to be running (see run_conformance_tests.sh).

const URL_ = process.argv[2] ?? "http://127.0.0.1:9091/sse";
const VERSION = "2025-11-25";
const PLAYER = 1;
let failures = 0;

function check(name, cond, detail = "") {
    if (cond) {
        console.log(`  ✓ ${name}`);
    } else {
        failures++;
        console.log(`  ✗ ${name}${detail ? ` — ${detail}` : ""}`);
    }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let headers = { "Content-Type": "application/json", Accept: "application/json, text/event-stream" };
let nextId = 1;

async function rpc(method, params) {
    const res = await fetch(URL_, {
        method: "POST",
        headers,
        body: JSON.stringify({ jsonrpc: "2.0", id: nextId++, method, params }),
    });
    const session = res.headers.get("mcp-session-id");
    return { json: await res.json(), session };
}

async function call(name, args, task) {
    const params = { name, arguments: args };
    if (task) params.task = task;
    return (await rpc("tools/call", params)).json;
}

async function state() {
    const res = await call("aoe_get_game_state", { player_id: PLAYER });
    return JSON.parse(res.result.content[0].text);
}

// Starts a task and waits for its final result.
async function runTask(name, args) {
    const created = await call(name, args, { ttl: 60000 });
    const task = created.result?.task;
    if (!task) return { created };
    const result = (await rpc("tasks/result", { taskId: task.taskId })).json.result;
    const final = (await rpc("tasks/get", { taskId: task.taskId })).json.result;
    return { created, task, result, final, data: tryParse(result?.content?.[0]?.text) };
}

function tryParse(text) {
    try { return JSON.parse(text); } catch { return null; }
}

// --- Session ---
const init = await rpc("initialize", { protocolVersion: VERSION, capabilities: {}, clientInfo: { name: "aoe-tasks", version: "0" } });
headers = { ...headers, "Mcp-Session-Id": init.session, "MCP-Protocol-Version": VERSION };
await fetch(URL_, { method: "POST", headers, body: JSON.stringify({ jsonrpc: "2.0", method: "notifications/initialized" }) });

const tools = Object.fromEntries((await rpc("tools/list", {})).json.result.tools.map((t) => [t.name, t]));
console.log("AoE task tools");
check("aoe_command_units is task-capable", tools.aoe_command_units?.execution?.taskSupport === "optional");
check("aoe_spawn_unit is task-capable", tools.aoe_spawn_unit?.execution?.taskSupport === "optional");
check("aoe_place_building is task-capable", tools.aoe_place_building?.execution?.taskSupport === "optional");

let s = await state();
const villagers = s.units.filter((u) => u.owner_id === PLAYER && u.type === "villager");
const tc = s.buildings.find((b) => b.owner_id === PLAYER && b.type === "town_center");
check("player has villagers and a town center", villagers.length >= 2 && !!tc);

console.log("Move order as a task");
{
    const [a, b] = villagers;
    const target = [Math.round(a.position[0] + 60), Math.round(a.position[1] - 40)];
    const started = Date.now();
    const run = await runTask("aoe_command_units", { player_id: PLAYER, unit_ids: [a.unit_id, b.unit_id], action: "move", target_position: target });
    check("task created", run.task?.status === "working", JSON.stringify(run.created));
    check("task completes when units stop", run.final?.status === "completed", JSON.stringify(run.final));
    const outcomes = run.data?.units?.map((u) => u.outcome) ?? [];
    check("each unit reports arrived", outcomes.length === 2 && outcomes.every((o) => o === "arrived"), JSON.stringify(run.data));
    check("took game time to finish", Date.now() - started > 100, `${Date.now() - started} ms`);
}

console.log("Cancelling a move order halts the units");
{
    s = await state();
    const unit = s.units.find((u) => u.unit_id === villagers[0].unit_id);
    const far = [unit.position[0] < 400 ? 780 : 20, unit.position[1] < 300 ? 620 : 20];
    const created = (await call("aoe_command_units", { player_id: PLAYER, unit_ids: [unit.unit_id], action: "move", target_position: far }, {})).result.task;
    await sleep(400);
    const mid = (await rpc("tasks/get", { taskId: created.taskId })).json.result;
    check("progress message while moving", /units done/.test(mid?.statusMessage ?? ""), JSON.stringify(mid));
    await rpc("tasks/cancel", { taskId: created.taskId });
    await sleep(200);
    const after = (await state()).units.find((u) => u.unit_id === unit.unit_id);
    const dist = Math.hypot(after.position[0] - far[0], after.position[1] - far[1]);
    check("unit is idle short of the target", after.state === "idle" && dist > 50, `${after.state}, ${Math.round(dist)} px left`);
}

console.log("Training as a task");
{
    s = await state();
    const before = s.units.filter((u) => u.owner_id === PLAYER).length;
    const poll = async (cursor) => JSON.parse((await call("poll_game_events",
        { name: "aoe.unit_trained", arguments: { owner: PLAYER }, cursor })).result.content[0].text);
    const start = await poll(null);
    const run = await runTask("aoe_spawn_unit", { player_id: PLAYER, building_id: tc.building_id, unit_type: "villager" });
    check("task completes when the unit appears", run.final?.status === "completed", JSON.stringify(run.final ?? run.created));
    s = await state();
    const trained = s.units.find((u) => u.unit_id === run.data?.unit_id);
    check("result names the new unit", trained?.type === "villager" && trained.owner_id === PLAYER, JSON.stringify(run.data));
    check("unit count went up", s.units.filter((u) => u.owner_id === PLAYER).length === before + 1);
    const events = (await poll(start.cursor)).events ?? [];
    check("aoe.unit_trained event names the unit", events.length === 1 && events[0].data.unit_id === run.data?.unit_id
        && events[0].data.owner === PLAYER, JSON.stringify(events));
}

console.log("Cancelling training refunds it");
{
    s = await state();
    const food = s.players.find((p) => p.player_id === PLAYER).food;
    const created = (await call("aoe_spawn_unit", { player_id: PLAYER, building_id: tc.building_id, unit_type: "villager" }, {})).result.task;
    await sleep(300);
    const queued = (await state()).buildings.find((b) => b.building_id === tc.building_id).spawn_queue.length;
    await rpc("tasks/cancel", { taskId: created.taskId });
    await sleep(200);
    s = await state();
    const after = s.buildings.find((b) => b.building_id === tc.building_id);
    check("unit was queued, then removed", queued === 1 && after.spawn_queue.length === 0, `queued ${queued}, now ${after.spawn_queue.length}`);
    check("food refunded", s.players.find((p) => p.player_id === PLAYER).food >= food);
}

console.log("Construction as a task (game at 4x speed via control_time)");
{
    await call("control_time", { time_scale: 4 });
    s = await state();
    const builder = s.units.find((u) => u.owner_id === PLAYER && u.type === "villager");
    const wood = s.players.find((p) => p.player_id === PLAYER).wood;
    const spot = { x: Math.round(tc.position[0] + 70), y: Math.round(tc.position[1] + 70) };
    const run = await runTask("aoe_place_building", { player_id: PLAYER, villager_id: builder.unit_id, building_type: "house", ...spot });
    check("task completes when the building is finished", run.final?.status === "completed", JSON.stringify(run.final ?? run.created));
    s = await state();
    const house = s.buildings.find((b) => b.building_id === run.data?.building_id);
    check("result names a finished house", house?.type === "house" && house.under_construction === false, JSON.stringify(house));
    check("wood was spent", s.players.find((p) => p.player_id === PLAYER).wood === wood - 50);

    const created = (await call("aoe_place_building", { player_id: PLAYER, villager_id: builder.unit_id, building_type: "barracks",
        x: spot.x - 140, y: spot.y }, {})).result.task;
    await sleep(300);
    const mid = (await rpc("tasks/get", { taskId: created.taskId })).json.result;
    check("progress message while building", /% built/.test(mid?.statusMessage ?? ""), JSON.stringify(mid));
    await rpc("tasks/cancel", { taskId: created.taskId });
    await sleep(200);
    s = await state();
    check("cancelling removes the site", !s.buildings.some((b) => b.type === "barracks" && b.owner_id === PLAYER && b.under_construction));
    check("cancelling refunds the wood", s.players.find((p) => p.player_id === PLAYER).wood === wood - 50);
    const failed = await runTask("aoe_place_building", { player_id: PLAYER, villager_id: 999999, building_type: "house", ...spot });
    check("a missing builder fails the task", failed.final?.status === "failed", JSON.stringify(failed.final));
    await call("control_time", { time_scale: 1 });
}

console.log("Other cases");
{
    s = await state();
    const res = s.resources.find((r) => r.type === "wood") ?? s.resources[0];
    const gather = await runTask("aoe_command_units", { player_id: PLAYER, unit_ids: [villagers[1].unit_id], action: "gather", target_id: res.resource_id });
    check("gather completes once the order is given", gather.final?.status === "completed" && /Gathering/.test(gather.data?.note ?? ""), JSON.stringify(gather.data));

    const bad = await runTask("aoe_command_units", { player_id: PLAYER, unit_ids: [999999], action: "move", target_position: [100, 100] });
    check("order nobody accepts fails the task", bad.final?.status === "failed", JSON.stringify(bad.final));

    const badTrain = await runTask("aoe_spawn_unit", { player_id: PLAYER, building_id: 999999, unit_type: "villager" });
    check("training in a missing building fails the task", badTrain.final?.status === "failed", JSON.stringify(badTrain.final));

    const sync = await call("aoe_spawn_unit", { player_id: PLAYER, building_id: tc.building_id, unit_type: "villager" });
    check("without a task the tool answers right away", /Spawn command queued/.test(sync.result?.content?.[0]?.text ?? ""), JSON.stringify(sync));
}

console.log(failures === 0 ? "\nAll AoE task checks passed." : `\n${failures} check(s) failed.`);
process.exit(failures === 0 ? 0 : 1);
