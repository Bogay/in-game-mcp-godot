// End-to-end checks for the framework quality-of-life features against tests/godot/qol_server.tscn.
// Usage: node tests/qol_test.mjs [url]
// Expects tests/godot/qol_server.tscn on port 9096 in run_conformance_tests.sh.

import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";
import { URL_, check, modern, results, sleep, text } from "./lib/mcp_http.mjs";

const listToolNames = async () => {
    const r = await modern("tools/list");
    return (r.response?.result?.tools ?? []).map((t) => t.name);
};

console.log("register_method, validation & MCP Apps (2026-07-28)");
{
    const list = await modern("tools/list");
    const tools = list.response?.result?.tools ?? [];
    const move = tools.find((t) => t.name === "qol_move");
    check("qol_move is listed with inferred schema and hidden ctx",
        move?.inputSchema?.properties?.steps?.type === "integer"
        && move?.inputSchema?.properties?.steps?.minimum === 1
        && move?.inputSchema?.properties?.pos?.type === "array"
        && !move?.inputSchema?.properties?.ctx,
        JSON.stringify(move?.inputSchema));
    check("options.app attaches _meta.ui.resourceUri",
        move?._meta?.ui?.resourceUri === "ui://qol/panel", JSON.stringify(move?._meta));

    const resList = await modern("resources/list");
    const panel = (resList.response?.result?.resources ?? []).find((r) => r.uri === "ui://qol/panel");
    check("register_app registers ui://qol/panel with mcp-app MIME type",
        panel?.mimeType === "text/html;profile=mcp-app", JSON.stringify(panel));

    const bad = await modern("tools/call", { name: "qol_move", arguments: { steps: 0, pos: [1, 2] } });
    check("invalid arguments return a tool error with JSON path",
        bad.response?.result?.isError === true && text(bad.response)?.includes("/steps"),
        JSON.stringify(bad.response));

    const ok = await modern("tools/call", { name: "qol_move", arguments: { steps: 5, pos: [3, 4] } });
    check("valid call converts args, runs middleware, and returns structuredContent",
        !ok.response?.result?.isError
        && ok.response?.result?.structuredContent?.steps === 5
        && ok.response?.result?.structuredContent?.mw_era === "2026-07-28",
        JSON.stringify(ok.response));

    const asyncRes = await modern("tools/call", { name: "qol_ping_async", arguments: {} });
    check("async register_method with default arg works",
        text(asyncRes.response) === "pong world", JSON.stringify(asyncRes.response));
}

console.log("Middleware, timeout & call history");
{
    const blocked = await modern("tools/call", { name: "qol_blocked", arguments: {} });
    check("middleware short-circuits qol_blocked",
        blocked.response?.result?.isError === true && text(blocked.response) === "blocked by middleware",
        JSON.stringify(blocked.response));

    const slow = await modern("tools/call", { name: "qol_slow", arguments: {} });
    check("per-tool timeout returns a tool error",
        slow.response?.result?.isError === true && text(slow.response)?.includes("timed out"),
        JSON.stringify(slow.response));
    await sleep(550);
    const state = await modern("tools/call", { name: "qol_slow_state", arguments: {} });
    const parsedState = JSON.parse(text(state.response) ?? "{}");
    check("timed-out tool observed ctx.is_active() == false", parsedState.saw_inactive === true, JSON.stringify(parsedState));

    const histRes = await modern("tools/call", { name: "qol_history", arguments: {} });
    const hist = JSON.parse(text(histRes.response) ?? "[]");
    check("call history recorded ok, error and timeout statuses",
        Array.isArray(hist)
        && hist.some((e) => e.tool === "qol_move" && e.status === "ok")
        && hist.some((e) => e.tool === "qol_blocked" && e.status === "error")
        && hist.some((e) => e.tool === "qol_slow" && e.status === "timeout"),
        JSON.stringify(hist.slice(-6)));
}

console.log("Folder registration, visibility, read-only mode & owners");
{
    const names = await listToolNames();
    check("register_tools_in registered fixture_dir_tool", names.includes("fixture_dir_tool"));
    const dirRead = await modern("resources/read", { uri: "fixture://dir_res" });
    check("register_tools_in registered fixture://dir_res",
        dirRead.response?.result?.contents?.[0]?.text === "hello_dir", JSON.stringify(dirRead.response));

    // Disable single tool
    await modern("tools/call", { name: "qol_control", arguments: { action: "tool_secret", value: false } });
    check("disabled tool is hidden from tools/list", !(await listToolNames()).includes("qol_secret"));
    const hiddenCall = await modern("tools/call", { name: "qol_secret", arguments: {} });
    check("calling disabled tool returns -32602", hiddenCall.response?.error?.code === -32602, JSON.stringify(hiddenCall.response));
    await modern("tools/call", { name: "qol_control", arguments: { action: "tool_secret", value: true } });
    check("re-enabled tool is visible again", (await listToolNames()).includes("qol_secret"));

    // Disable tag
    await modern("tools/call", { name: "qol_control", arguments: { action: "tag_combat", value: false } });
    check("disabled tag hides tagged tool", !(await listToolNames()).includes("qol_move"));
    await modern("tools/call", { name: "qol_control", arguments: { action: "tag_combat", value: true } });
    check("re-enabled tag restores tagged tool", (await listToolNames()).includes("qol_move"));

    // Read-only mode
    await modern("tools/call", { name: "qol_control", arguments: { action: "read_only", value: true } });
    const roNames = await listToolNames();
    check("read_only_mode hides non-readOnlyHint tools and keeps readOnlyHint tools",
        !roNames.includes("qol_move") && roNames.includes("qol_ping_async") && roNames.includes("qol_control"),
        JSON.stringify(roNames));
    const roCall = await modern("tools/call", { name: "qol_move", arguments: { steps: 1, pos: [0, 0] } });
    check("calling mutating tool in read_only_mode returns -32602", roCall.response?.error?.code === -32602);
    await modern("tools/call", { name: "qol_control", arguments: { action: "read_only", value: false } });
    check("turning read_only_mode off restores mutating tools", (await listToolNames()).includes("qol_move"));

    // Owner-bound tool & resource
    await modern("tools/call", { name: "qol_control", arguments: { action: "spawn_owner" } });
    check("owner-bound tool appears while owner is in tree", (await listToolNames()).includes("qol_owned"));
    await modern("tools/call", { name: "qol_control", arguments: { action: "free_owner" } });
    check("owner-bound tool disappears when owner leaves tree", !(await listToolNames()).includes("qol_owned"));
}

console.log("Legacy SDK client interoperability");
{
    const client = new Client({ name: "qol-legacy", version: "0" });
    await client.connect(new StreamableHTTPClientTransport(new URL(URL_)));
    const r = await client.callTool({ name: "qol_move", arguments: { steps: 2, pos: [7, 8] } });
    check("legacy client calls register_method tool and middleware sees era=legacy",
        !r.isError && r.structuredContent?.mw_era === "legacy", JSON.stringify(r));
    await client.close();
}

console.log(results.failures === 0 ? "\nAll QoL end-to-end checks passed." : `\n${results.failures} check(s) failed.`);
process.exit(results.failures === 0 ? 0 : 1);
