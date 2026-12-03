// Checks the WebMCP glue script of core/mcp_webmcp_bridge.gd in Node, against a mock
// document.modelContext that follows the spec (duplicate names are rejected, tools are
// removed by aborting the registration signal, execute gets an AbortSignal).
// The GDScript half is checked by tests/godot/webmcp_bridge_test.gd.
//
// Usage: node tests/webmcp_test.mjs

import { readFileSync } from "node:fs";

let failures = 0;
function check(name, cond, detail = "") {
    if (cond) {
        console.log(`  ✓ ${name}`);
    } else {
        failures++;
        console.log(`  ✗ ${name}${detail ? ` — ${detail}` : ""}`);
    }
}
const tick = () => new Promise((r) => setTimeout(r, 0));

// Mock modelContext per https://webmachinelearning.github.io/webmcp/
const tools = new Map();
let registrations = 0;
let waits = 0;
const modelContext = {
    registerTool(tool, options = {}) {
        if (tools.has(tool.name)) return Promise.reject(new Error("InvalidStateError: duplicate " + tool.name));
        if (!tool.description) return Promise.reject(new Error("InvalidStateError: empty description"));
        if (tool.name === "rejected_tool") return Promise.reject(new Error("NotAllowedError"));
        tools.set(tool.name, tool);
        registrations++;
        options.signal?.addEventListener("abort", () => { if (tools.get(tool.name) === tool) tools.delete(tool.name); });
        return Promise.resolve();
    },
    waitForToolsUntil(promise) { waits++; },
};
globalThis.window = globalThis;
globalThis.document = { modelContext };
const warnings = [];
console.warn = (msg) => warnings.push(String(msg));

const source = readFileSync(new URL("../addons/mcp_server/core/mcp_webmcp_bridge.gd", import.meta.url), "utf8");
const glue = source.slice(source.indexOf('const JS_GLUE := """') + 'const JS_GLUE := """'.length);
(0, eval)(glue.slice(0, glue.indexOf('"""')));
const g = globalThis.__godotWebMCP;

const calls = [];
g.call = (name, argsJson, id) => calls.push({ name, args: JSON.parse(argsJson), id });

const toolA = { name: "get_state", title: "Get State", description: "Reads.", inputSchema: { type: "object", properties: {} },
    outputSchema: { type: "object" }, annotations: { readOnlyHint: true } };
const toolB = { name: "move", description: "Moves.", inputSchema: { type: "object", properties: { x: { type: "number" } } },
    annotations: { consequentialHint: false } };

console.log("Sync");
check("available() sees document.modelContext", g.available() === true);
check("first sync registers every tool", g.sync(JSON.stringify([toolA, toolB])) === 2 && tools.size === 2);
await tick();
check("title, outputSchema and annotations are passed on", tools.get("get_state").title === "Get State"
    && tools.get("get_state").outputSchema.type === "object" && tools.get("get_state").annotations.readOnlyHint === true);
check("waitForToolsUntil covers async registration", waits === 1);
const before = registrations;
check("an unchanged list registers nothing", g.sync(JSON.stringify([toolA, toolB])) === 0 && registrations === before);
const changedB = { ...toolB, description: "Moves the player." };
check("a changed tool is re-registered without a duplicate error", g.sync(JSON.stringify([toolA, changedB])) === 1
    && tools.get("move").description === "Moves the player." && warnings.length === 0, warnings.join());
await tick();
check("a removed tool is unregistered by aborting its signal", g.sync(JSON.stringify([toolA])) === 0 && !tools.has("move"));
g.sync(JSON.stringify([toolA, { name: "rejected_tool", description: "x", inputSchema: { type: "object" } }]));
await tick();
check("a rejected registration is logged and forgotten", warnings.some((w) => w.includes("rejected_tool")) && !g.registered.rejected_tool);

console.log("Execute");
{
    const p = tools.get("get_state").execute({ depth: 2 }, { signal: new AbortController().signal });
    const call = calls.at(-1);
    check("execute calls into Godot with name and JSON arguments", call.name === "get_state" && call.args.depth === 2);
    g.resolve(call.id, JSON.stringify({ hp: 10 }));
    check("resolve() settles the promise with the result", (await p).hp === 10);

    const failing = tools.get("get_state").execute({}, { signal: new AbortController().signal });
    g.reject(calls.at(-1).id, "boom");
    check("reject() rejects with the message", await failing.then(() => false, (e) => e.message === "boom"));

    const controller = new AbortController();
    const cancelled = tools.get("get_state").execute({}, { signal: controller.signal });
    const cancelledId = calls.at(-1).id;
    controller.abort();
    check("aborting the execution rejects at once", await cancelled.then(() => false, () => true));
    g.resolve(cancelledId, "{}"); // late answer from Godot is ignored
    check("late answers for cancelled calls are dropped", !(cancelledId in g.pending));
}

console.log("Clear");
g.clear();
check("clear() unregisters everything", tools.size === 0 && Object.keys(g.registered).length === 0);

console.log(failures === 0 ? "\nAll WebMCP glue checks passed." : `\n${failures} check(s) failed.`);
process.exit(failures === 0 ? 0 : 1);
