// Raw Streamable HTTP helpers for 2026-07-28 requests (the SDK does not speak it yet),
// shared by the test scripts.

export const URL_ = process.argv[2] ?? "http://127.0.0.1:9090/sse";
export const VERSION = "2026-07-28";
export const TASKS = "io.modelcontextprotocol/tasks";
export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let nextId = 1;
export const results = { failures: 0 };

export function check(name, cond, detail = "") {
    if (cond) {
        console.log(`  ✓ ${name}`);
    } else {
        results.failures++;
        console.log(`  ✗ ${name}${detail ? ` — ${detail}` : ""}`);
    }
}

// Reads an SSE body, pushing each JSON message into `messages`. Resolves when the stream ends.
export async function readSse(res, messages) {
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

export function modernBody(method, params = {}, { caps = { elicitation: {}, sampling: {}, roots: {} }, meta = {} } = {}) {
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

export function modernHeaders(method, params = {}) {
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
export async function modern(method, params = {}, options = {}) {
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

export const text = (r) => r?.result?.content?.[0]?.text;
export const withTasks = { caps: { elicitation: {}, extensions: { [TASKS]: {} } } };
