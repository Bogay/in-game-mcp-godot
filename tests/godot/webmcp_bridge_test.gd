extends SceneTree

## Checks the pure helpers of core/mcp_webmcp_bridge.gd (no browser needed).
## Run: MCP_AUTO_START=false ./bin/godot --headless --path . -s res://tests/godot/webmcp_bridge_test.gd

const Bridge = preload("res://addons/mcp_server/core/mcp_webmcp_bridge.gd")

var failures := 0

func check(test_name: String, ok: bool, detail: Variant = "") -> void:
    if ok:
        print("  ✓ ", test_name)
    else:
        failures += 1
        print("  ✗ ", test_name, " — ", detail)

func _init() -> void:
    print("WebMCP tool definitions")
    var full := Bridge.to_webmcp_tool({
        "name": "get_state", "title": "Get State", "description": "Reads.",
        "inputSchema": { "type": "object", "properties": {} },
        "outputSchema": { "type": "object", "properties": { "hp": { "type": "integer" } } },
        "annotations": { "readOnlyHint": true, "destructiveHint": false, "idempotentHint": true },
        "execution": { "taskSupport": "optional" },
    })
    check("keeps name, title, schemas", full.get("title") == "Get State" and full["outputSchema"]["properties"].has("hp"), full)
    check("maps readOnlyHint and destructiveHint (as consequentialHint)",
        full.get("annotations") == { "readOnlyHint": true, "consequentialHint": false }, full.get("annotations"))
    check("tools that require tasks are left out", Bridge.to_webmcp_tool({ "name": "x", "execution": { "taskSupport": "required" } }).is_empty())
    var bare := Bridge.to_webmcp_tool({ "name": "bare", "description": " " })
    check("an empty description falls back to the name", bare["description"] == "bare" and bare["inputSchema"]["type"] == "object", bare)
    check("no title or annotations when there are none", not bare.has("title") and not bare.has("annotations"))

    print("Results for the JS promise")
    var ok_result := { "result": { "content": [{ "type": "text", "text": "fine" }] } }
    check("plain tools resolve with the whole result", Bridge.to_js_result(ok_result, false) == { "resolve": ok_result["result"] })
    var tool_error := { "result": { "isError": true, "content": [{ "type": "text", "text": "no gold" }] } }
    check("tool errors still resolve, so the agent reads the text", Bridge.to_js_result(tool_error, false)["resolve"]["isError"] == true)
    var structured := { "result": { "structuredContent": { "hp": 3 }, "content": [] } }
    check("outputSchema tools resolve with structuredContent", Bridge.to_js_result(structured, true) == { "resolve": { "hp": 3 } })
    check("outputSchema tools reject on tool errors", Bridge.to_js_result(tool_error, true) == { "reject": "no gold" })
    check("JSON-RPC errors reject with their message",
        Bridge.to_js_result({ "error": { "code": -32602, "message": "Unknown tool: x" } }, false) == { "reject": "Unknown tool: x" })
    check("an empty response rejects", Bridge.to_js_result(null, false).has("reject"))

    print("\nAll WebMCP bridge checks passed." if failures == 0 else "\n%d check(s) failed." % failures)
    quit(1 if failures > 0 else 0)
