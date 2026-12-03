// Checks Agent Skills (io.modelcontextprotocol/skills) beyond the conformance scenarios:
// digests match the bytes served, in-memory and dynamic skills, refused skills,
// directory reads, and older clients reading skills as plain resources.
//
// Usage: node tests/skills_test.mjs [url]
// Expects the conformance runner scene to be running (see run_conformance_tests.sh).

import { createHash } from "node:crypto";
import { URL_, check, modern, results } from "./lib/mcp_http.mjs";

const result = async (method, params) => (await modern(method, params)).response?.result;
const sha = (text) => "sha256:" + createHash("sha256").update(Buffer.from(text, "utf8")).digest("hex");

console.log("Listing and entries");
{
    const discover = await result("server/discover");
    check("discover declares skills with directoryRead", discover?.capabilities?.extensions?.["io.modelcontextprotocol/skills"]?.directoryRead === true);
    const list = await result("skills/list");
    const byName = Object.fromEntries((list?.skills ?? []).map((s) => [s.frontmatter.name, s]));
    check("lists file, memory and dynamic skills", byName["godot-playtest"] && byName["memory-skill"] && byName["live-counter"], Object.keys(byName).join());
    check("an invalid skill name is refused", !Object.keys(byName).some((n) => n.toLowerCase() === "bad_name"));
    check("listing has caching hints", Number.isInteger(list?.ttlMs) && list.cacheScope === "private");

    const playtest = byName["godot-playtest"];
    check("prefix-less skill URI", playtest?.uri === "skill://godot-playtest/SKILL.md");
    check("frontmatter keeps nested metadata", playtest?.frontmatter?.metadata?.version === "1" && playtest.frontmatter.license === "MIT",
        JSON.stringify(playtest?.frontmatter));
    const memory = byName["memory-skill"];
    check("prefixed in-memory skill", memory?.uri === "skill://fixtures/memory-skill/SKILL.md"
        && memory.resources.map((r) => r.uri).sort().join() === [
            "skill://fixtures/memory-skill/SKILL.md", "skill://fixtures/memory-skill/notes/a.txt", "skill://fixtures/memory-skill/notes/deeper/b.json"].join(),
        JSON.stringify(memory?.resources));
    check("dynamic skill has no digests", byName["live-counter"]?.resources === "dynamic");

    let verified = 0;
    for (const skill of [playtest, memory]) {
        for (const file of skill.resources) {
            const read = await result("resources/read", { uri: file.uri });
            const text = read?.contents?.[0]?.text ?? "";
            if (sha(text) === file.digest && Buffer.byteLength(text, "utf8") === file.size) verified++;
            else check(`digest of ${file.uri}`, false, `${sha(text)} vs ${file.digest}`);
        }
    }
    check("every listed file matches its digest and size", verified === playtest.resources.length + memory.resources.length);

    const got = await result("skills/get", { uri: playtest.uri });
    check("skills/get returns the same entry", JSON.stringify(got?.skill) === JSON.stringify(playtest) && Number.isInteger(got.ttlMs));
    const missing = (await modern("skills/get", { uri: "skill://nope/SKILL.md" })).response;
    check("unknown skill is -32602", missing?.error?.code === -32602);
}

console.log("Dynamic skills and directories");
{
    const before = (await result("resources/read", { uri: "skill://fixtures/live-counter/SKILL.md" }))?.contents?.[0]?.text;
    await modern("tools/call", { name: "test_bump_counter", arguments: { times: 3 } });
    const after = (await result("resources/read", { uri: "skill://fixtures/live-counter/SKILL.md" }))?.contents?.[0]?.text;
    check("dynamic skill content is rebuilt on read", before !== after && /Counter: \d+/.test(after), `${before} / ${after}`);

    const root = await result("resources/directory/read", { uri: "skill://fixtures/memory-skill" });
    check("directory read lists direct children", JSON.stringify(root?.resources?.map((r) => [r.name, r.mimeType])) ===
        JSON.stringify([["SKILL.md", "text/markdown"], ["notes", "inode/directory"]]), JSON.stringify(root?.resources));
    const deeper = await result("resources/directory/read", { uri: "skill://fixtures/memory-skill/notes" });
    check("subdirectories can be read", deeper?.resources?.some((r) => r.name === "deeper" && r.mimeType === "inode/directory")
        && deeper.resources.some((r) => r.name === "a.txt" && r.mimeType === "text/plain"));
    const notDir = (await modern("resources/directory/read", { uri: "skill://fixtures/memory-skill/notes/a.txt" })).response;
    check("a file is not a directory (-32602)", notDir?.error?.code === -32602);
    const json = (await result("resources/read", { uri: "skill://fixtures/memory-skill/notes/deeper/b.json" }))?.contents?.[0];
    check("supporting files get a MIME type by extension", json?.mimeType === "application/json" && json.text.includes("\"b\""));
}

console.log("Older clients see skills as resources");
{
    const post = async (body, headers = {}) => (await fetch(URL_, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json, text/event-stream", ...headers },
        body: JSON.stringify(body),
    }));
    const init = await post({ jsonrpc: "2.0", id: 1, method: "initialize",
        params: { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "legacy", version: "0" } } });
    const headers = { "Mcp-Session-Id": init.headers.get("mcp-session-id"), "MCP-Protocol-Version": "2025-11-25" };
    await post({ jsonrpc: "2.0", method: "notifications/initialized" }, headers);
    const resources = (await (await post({ jsonrpc: "2.0", id: 2, method: "resources/list", params: {} }, headers)).json()).result?.resources ?? [];
    const skillMd = resources.find((r) => r.uri === "skill://godot-playtest/SKILL.md");
    check("resources/list has each SKILL.md with name and description", skillMd?.name === "godot-playtest" && skillMd.mimeType === "text/markdown"
        && skillMd.description.startsWith("Play-test"));
    const read = (await (await post({ jsonrpc: "2.0", id: 3, method: "resources/read", params: { uri: "skill://godot-playtest/references/report-template.md" } }, headers)).json());
    check("supporting files can be read", read.result?.contents?.[0]?.text?.startsWith("# Play-test report"));
    const unknown = (await (await post({ jsonrpc: "2.0", id: 4, method: "resources/read", params: { uri: "skill://godot-playtest/nope.md" } }, headers)).json());
    check("an unknown skill file is not found", unknown.error?.code === -32002);
}

console.log(results.failures === 0 ? "\nAll skills checks passed." : `\n${results.failures} check(s) failed.`);
process.exit(results.failures === 0 ? 0 : 1);
