extends Node

func _ready() -> void:
    print("[Conformance Runner] Starting test environment...")
    
    # 1. Enable conformance mode to advertise prompts/resources and enable mock behaviors
    MCPServer.conformance_mode = true
    
    # 2. Register all conformance mock tools
    _register_conformance_tools()
    
    # 3. Fixtures for tests/spec_features_test.mjs (2025-06-18+ features)
    _register_spec_feature_tools()
    _register_task_tools()
    _register_protocol_fixtures()
    
    print("[Conformance Runner] Ready. Waiting for conformance tests to connect on port %d..." % MCPServer.port)

func _register_spec_feature_tools() -> void:
    # Static MCPTool with title, annotations and outputSchema (to_manifest path)
    var metrics_tool = load("res://addons/mcp_server/tools/tool_get_metrics.gd").new()
    add_child(metrics_tool)
    MCPServer.register_tool(metrics_tool)
    
    # Lambda returning plain data; the registry wraps it as structuredContent
    MCPServer.register_function(
        "test_structured_plain",
        "Returns plain data that becomes structuredContent.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return { "x": 1.5, "y": -2.0 },
        {},
        {
            "title": "Structured Plain",
            "annotations": { "readOnlyHint": true },
            "outputSchema": {
                "type": "object",
                "properties": { "x": { "type": "number" }, "y": { "type": "number" } },
                "required": ["x", "y"]
            }
        }
    )
    
    # Lambda that declares an outputSchema but forgets structuredContent
    MCPServer.register_function(
        "test_structured_missing",
        "Declares an outputSchema but only returns text.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return { "content": [{ "type": "text", "text": "oops" }] },
        {},
        { "outputSchema": { "properties": { "value": { "type": "number" } } } }
    )
    
    # Duck-typed tool inside a command group (ProxyMCPTool forwarding path)
    var group = MCPCommandGroup.new()
    group.prefix = "grp_"
    add_child(group)
    group.add_child(DuckAnnotatedTool.new())
    MCPServer.register_command_group(group)

var _counter := 0

func _register_protocol_fixtures() -> void:
    MCPServer.instructions = "Conformance runner: test fixtures only."
    
    # Resource template with completions for {name}
    MCPServer.register_resource_template(
        "fixture://item/{name}",
        "Fixture item",
        "text/plain",
        "Echoes the item name.",
        func(params: Dictionary) -> String:
            return "item:" + str(params["name"]),
        { "name": ["apple", "apricot", "banana"] }
    )
    
    # A resource that changes when test_bump_counter runs (subscriptions)
    MCPServer.register_dynamic_resource(
        "fixture://counter",
        "Counter",
        "text/plain",
        "A number that test_bump_counter increases.",
        func() -> String:
            return str(_counter),
        { "title": "Fixture Counter", "icons": [MCPServer.make_icon(Image.create(8, 8, false, Image.FORMAT_RGBA8), 16)] }
    )
    MCPServer.register_function(
        "test_bump_counter",
        "Increases fixture://counter `times` times in one go (updates are rate-limited).",
        { "type": "object", "properties": { "times": { "type": "integer", "default": 1 } } },
        func(args: Dictionary) -> Dictionary:
            for i in int(args.get("times", 1)):
                _counter += 1
                MCPServer.notify_resource_updated("fixture://counter")
            return { "content": [{ "type": "text", "text": str(_counter) }] },
        {},
        { "icons": [MCPServer.make_icon(Image.create(8, 8, false, Image.FORMAT_RGBA8))] }
    )
    
    # One log message per level: debug, info, error
    MCPServer.register_function(
        "test_log_levels",
        "Sends debug, info and error log messages.",
        {},
        func(_args: Dictionary) -> Dictionary:
            for level in ["debug", "info", "error"]:
                MCPServer.send_log_message(level, "level " + level, "fixture")
            return { "content": [{ "type": "text", "text": "logged" }] }
    )
    
    # Asks the calling client a question and reports what came back (or the timeout)
    MCPServer.register_function(
        "test_ask_client",
        "Sends elicitation/create with a short timeout and returns the raw response.",
        { "type": "object", "properties": { "timeout": { "type": "number", "default": 1.0 } } },
        func(args: Dictionary) -> Dictionary:
            var session_id = args["_meta"]["session_id"]
            var response = await MCPServer.send_client_request(session_id, "elicitation/create", {
                "message": "Pick one",
                "requestedSchema": { "type": "object", "properties": { "ok": { "type": "boolean" } } }
            }, float(args.get("timeout", 1.0)))
            return { "content": [{ "type": "text", "text": JSON.stringify(response) }] }
    )

## How many task loops saw their task stop being active (game-side cleanup ran).
var _task_cleanups := 0

func _register_task_tools() -> void:
    # Waits `ms` milliseconds, then succeeds. Works with or without a task.
    MCPServer.register_function(
        "test_task_wait",
        "Waits, then returns. Task-capable.",
        { "type": "object", "properties": { "ms": { "type": "integer", "default": 300 } } },
        func(args: Dictionary) -> Dictionary:
            await get_tree().create_timer(int(args.get("ms", 300)) / 1000.0).timeout
            return { "content": [{ "type": "text", "text": "waited" }] },
        {},
        { "taskSupport": "optional", "annotations": { "readOnlyHint": true } }
    )
    
    # Only callable as a task.
    MCPServer.register_function(
        "test_task_required",
        "Must be called as a task.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return { "content": [{ "type": "text", "text": "ok" }] },
        {},
        { "taskSupport": "required", "annotations": { "readOnlyHint": true } }
    )
    
    # Runs until its task is no longer active, then cleans up (like stopping units).
    MCPServer.register_function(
        "test_task_forever",
        "Runs until cancelled.",
        {},
        func(args: Dictionary) -> Dictionary:
            var task_id = MCPServer.get_task_id(args)
            MCPServer.set_task_status_message(task_id, "running")
            while MCPServer.is_task_active(task_id):
                await get_tree().process_frame
            _task_cleanups += 1
            return { "content": [{ "type": "text", "text": "stopped" }] },
        {},
        { "taskSupport": "required" }
    )
    
    # Reports how many task loops cleaned up. Lets tests see game-side cancellation.
    MCPServer.register_function(
        "test_task_cleanups",
        "Returns the number of task cleanups.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return { "count": _task_cleanups },
        {},
        { "outputSchema": { "type": "object", "properties": { "count": { "type": "integer" } }, "required": ["count"] } }
    )
    
    # Fails after one frame, so the task ends in "failed".
    MCPServer.register_function(
        "test_task_fail",
        "Fails as a task.",
        {},
        func(_args: Dictionary) -> Dictionary:
            await get_tree().process_frame
            return { "isError": true, "content": [{ "type": "text", "text": "boom" }] },
        {},
        { "taskSupport": "optional" }
    )
    
    # Re-registers test_task_forever, like a scene reload replacing its tools.
    # Running tasks of the old tool must fail.
    MCPServer.register_function(
        "test_task_reload_tools",
        "Replaces test_task_forever with a new instance.",
        {},
        func(_args: Dictionary) -> Dictionary:
            var old_tool = MCPServer.available_tools["test_task_forever"]
            MCPServer.unregister_tool_name("test_task_forever")
            MCPServer.tool_registry.register_tool(_clone_dynamic_tool(old_tool))
            return { "content": [{ "type": "text", "text": "reloaded" }] }
    )

func _clone_dynamic_tool(tool: DynamicMCPTool) -> DynamicMCPTool:
    return DynamicMCPTool.new(tool._tool_name, tool._description, tool._schema, tool._target, tool._metadata, tool._options)

# Not an MCPTool: only duck-typed PascalCase hooks, like a C# node would expose.
class DuckAnnotatedTool extends Node:
    func GetToolName() -> String:
        return "duck_tool"
    func GetDescription() -> String:
        return "Duck-typed tool with hints."
    func GetTitle() -> String:
        return "Duck Tool"
    func GetAnnotations() -> Dictionary:
        return { "destructiveHint": true }
    func GetOutputSchema() -> Dictionary:
        return { "type": "object", "properties": { "ok": { "type": "boolean" } }, "required": ["ok"] }
    func Execute(_args: Dictionary) -> Dictionary:
        return { "structuredContent": { "ok": true } }

func _register_conformance_tools() -> void:
    # A. Simple Text
    MCPServer.register_function(
        "test_simple_text",
        "Returns a simple text response.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return {
                "isError": false,
                "content": [{"type": "text", "text": "This is a simple text response for testing."}]
            }
    )
    
    # B. Image Content
    MCPServer.register_function(
        "test_image_content",
        "Returns a 1x1 red PNG image.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return {
                "isError": false,
                "content": [{
                    "type": "image",
                    "data": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
                    "mimeType": "image/png"
                }]
            }
    )
    
    # C. Audio Content
    MCPServer.register_function(
        "test_audio_content",
        "Returns a minimal WAV audio file.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return {
                "isError": false,
                "content": [{
                    "type": "audio",
                    "data": "UklGRigAAABXQVZFZm10IBIAAAABAAEARKwAAIhYAQACABAAAABkYXRhAgAAAAAA",
                    "mimeType": "audio/wav"
                }]
            }
    )
    
    # D. Embedded Resource
    MCPServer.register_function(
        "test_embedded_resource",
        "Returns an embedded resource.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return {
                "isError": false,
                "content": [{
                    "type": "resource",
                    "resource": {
                        "uri": "test://embedded-resource",
                        "mimeType": "text/plain",
                        "text": "Embedded resource text"
                    }
                }]
            }
    )
    
    # E. Multiple Content Types
    MCPServer.register_function(
        "test_multiple_content_types",
        "Returns multiple content blocks.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return {
                "isError": false,
                "content": [
                    { "type": "text", "text": "Some text content" },
                    {
                        "type": "image",
                        "data": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
                        "mimeType": "image/png"
                    },
                    {
                        "type": "resource",
                        "resource": {
                            "uri": "test://res",
                            "mimeType": "text/plain",
                            "text": "Resource content"
                        }
                    }
                ]
            }
    )
    
    # F. Tool with Logging
    MCPServer.register_function(
        "test_tool_with_logging",
        "Sends log messages during execution.",
        {},
        func(_args: Dictionary) -> Dictionary:
            for i in range(3):
                MCPServer.send_log_message("debug", "Log message %d from tool execution" % (i + 1), "conformance")
                await get_tree().create_timer(0.05).timeout
            return {
                "isError": false,
                "content": [{"type": "text", "text": "Logging test completed successfully"}]
            }
    )
    
    # G. Error Handling
    MCPServer.register_function(
        "test_error_handling",
        "Fails intentionally with an error.",
        {},
        func(_args: Dictionary) -> Dictionary:
            return {
                "isError": true,
                "content": [{"type": "text", "text": "An intentional test error occurred."}]
            }
    )
    
    # H. Tool with Progress
    MCPServer.register_function(
        "test_tool_with_progress",
        "Sends progress updates during execution.",
        {},
        func(args: Dictionary) -> Dictionary:
            var meta = args.get("_meta", {})
            var token = meta.get("progressToken")
            if token != null:
                for i in range(3):
                    MCPServer.send_progress(token, float(i + 1), 3.0)
                    await get_tree().create_timer(0.05).timeout
            return {
                "isError": false,
                "content": [{"type": "text", "text": "Progress test completed successfully"}]
            }
    )
    
    # I. Sampling
    MCPServer.register_function(
        "test_sampling",
        "Requests sampling from client.",
        {
            "type": "object",
            "properties": {
                "prompt": { "type": "string" }
            },
            "required": ["prompt"]
        },
        func(args: Dictionary) -> Dictionary:
            var meta = args.get("_meta", {})
            var session_id = meta.get("session_id", "")
            var prompt = args.get("prompt", "")
            
            var result = await MCPServer.send_client_request(session_id, "sampling/createMessage", {
                "messages": [
                    {
                        "role": "user",
                        "content": { "type": "text", "text": prompt }
                    }
                ],
                "maxTokens": 100
            })
            
            # The client response structure is: result: { role: "assistant", content: { type: "text", text: "..." }, ... }
            var client_result = result.get("result", {})
            var content = client_result.get("content", {})
            
            return {
                "isError": false,
                "content": [content]
            }
    )
    
    # J. Elicitation (User input)
    MCPServer.register_function(
        "test_elicitation",
        "Requests user input/elicitation.",
        {
            "type": "object",
            "properties": {
                "message": { "type": "string" }
            },
            "required": ["message"]
        },
        func(args: Dictionary) -> Dictionary:
            var meta = args.get("_meta", {})
            var session_id = meta.get("session_id", "")
            var msg = args.get("message", "")
            
            var result = await MCPServer.send_client_request(session_id, "elicitation/create", {
                "message": msg,
                "requestedSchema": {
                    "type": "object",
                    "properties": {
                        "username": { "type": "string" },
                        "email": { "type": "string" }
                    }
                }
            })
            
            # Client returns result: { action: "accept", content: { username: "...", email: "..." } }
            var client_result = result.get("result", {})
            var content = client_result.get("content", {})
            
            return {
                "isError": false,
                "content": [{"type": "text", "text": JSON.stringify(content)}]
            }
    )
    
    # K. Elicitation defaults
    MCPServer.register_function(
        "test_elicitation_sep1034_defaults",
        "Requests elicitation with default values.",
        {},
        func(args: Dictionary) -> Dictionary:
            var meta = args.get("_meta", {})
            var session_id = meta.get("session_id", "")
            
            var result = await MCPServer.send_client_request(session_id, "elicitation/create", {
                "message": "Please confirm elicitation defaults",
                "requestedSchema": {
                    "type": "object",
                    "properties": {
                        "name": { "type": "string", "default": "John Doe" },
                        "age": { "type": "integer", "default": 30 },
                        "score": { "type": "number", "default": 95.5 },
                        "status": { "type": "string", "enum": ["active", "inactive", "pending"], "default": "active" },
                        "verified": { "type": "boolean", "default": true }
                    }
                }
            })
            
            return {
                "isError": false,
                "content": [{"type": "text", "text": "Success"}]
            }
    )
    
    # L. Elicitation enums
    MCPServer.register_function(
        "test_elicitation_sep1330_enums",
        "Requests elicitation with enum schemas.",
        {},
        func(args: Dictionary) -> Dictionary:
            var meta = args.get("_meta", {})
            var session_id = meta.get("session_id", "")
            
            var result = await MCPServer.send_client_request(session_id, "elicitation/create", {
                "message": "Please confirm elicitation enums",
                "requestedSchema": {
                    "type": "object",
                    "properties": {
                        "untitledSingle": { "type": "string", "enum": ["option1", "option2"] },
                        "titledSingle": {
                            "type": "string",
                            "oneOf": [
                                { "const": "value1", "title": "Title 1" },
                                { "const": "value2", "title": "Title 2" }
                            ]
                        },
                        "legacyEnum": {
                            "type": "string",
                            "enum": ["opt1", "opt2"],
                            "enumNames": ["Opt Title 1", "Opt Title 2"]
                        },
                        "untitledMulti": {
                            "type": "array",
                            "items": { "type": "string", "enum": ["option1", "option2"] }
                        },
                        "titledMulti": {
                            "type": "array",
                            "items": {
                                "type": "string",
                                "anyOf": [
                                    { "const": "value1", "title": "Title 1" },
                                    { "const": "value2", "title": "Title 2" }
                                ]
                            }
                        }
                    }
                }
            })
            
            return {
                "isError": false,
                "content": [{"type": "text", "text": "Success"}]
            }
    )
