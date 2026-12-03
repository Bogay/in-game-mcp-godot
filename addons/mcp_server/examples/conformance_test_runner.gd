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
    # 4. Fixtures for the 2026-07-28 conformance scenarios (stateless, MRTR, tasks extension)
    _register_modern_fixtures()
    _register_input_required_fixtures()
    _register_task_extension_fixtures()
    # 5. Game-wide tools (screenshot, input, time, logs, exposed members, events)
    _register_game_tool_fixtures()
    # 6. Agent Skills (skill:// resources, skills/list, skills/get, resources/directory/read)
    _register_skill_fixtures()
    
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

# --- 2026-07-28 fixtures ---

static func _elicit(message: String, properties: Dictionary) -> Dictionary:
    return {
        "method": "elicitation/create",
        "params": {
            "message": message,
            "requestedSchema": { "type": "object", "properties": properties, "required": properties.keys() }
        }
    }

static func _sample(text: String, max_tokens: int) -> Dictionary:
    return {
        "method": "sampling/createMessage",
        "params": {
            "messages": [{ "role": "user", "content": { "type": "text", "text": text } }],
            "maxTokens": max_tokens
        }
    }

const ROOTS_REQUEST := { "method": "roots/list", "params": {} }

## The value of `field` in an accepted elicitation answer, or null.
static func _accepted(answer: Variant, field: String) -> Variant:
    if not (answer is Dictionary) or answer.get("action") != "accept":
        return null
    var content = answer.get("content")
    return content.get(field) if content is Dictionary else null

static func _text(text: String) -> Dictionary:
    return { "content": [{ "type": "text", "text": text }] }

static func _sampled_text(answer: Variant) -> String:
    var content = answer.get("content") if answer is Dictionary else null
    return str(content.get("text", "")) if content is Dictionary else ""

func _register_modern_fixtures() -> void:
    MCPServer.register_function("test_missing_capability",
        "Needs the sampling capability; without it the call fails with -32021.",
        {},
        func(args: Dictionary) -> Dictionary:
            if not MCPServer.client_supports(args, "sampling"):
                return MCPServer.protocol_error(MCPServer.ErrorCode.MISSING_REQUIRED_CLIENT_CAPABILITY,
                    "This tool needs the sampling capability.", { "requiredCapabilities": { "sampling": {} } })
            return _text("sampling is available"),
        {}, { "annotations": { "readOnlyHint": true } })
    
    MCPServer.register_function("test_trigger_tool_change",
        "Adds or removes test_temporary_tool, so tools/list changes.",
        {},
        func(_args: Dictionary) -> Dictionary:
            if MCPServer.available_tools.has("test_temporary_tool"):
                MCPServer.unregister_tool_name("test_temporary_tool")
                return _text("removed test_temporary_tool")
            MCPServer.register_function("test_temporary_tool", "Exists between two test_trigger_tool_change calls.", {},
                func(_a: Dictionary) -> Dictionary: return _text("temporary"))
            return _text("added test_temporary_tool"))
    
    MCPServer.register_function("test_trigger_prompt_change",
        "Sends notifications/prompts/list_changed.",
        {},
        func(_args: Dictionary) -> Dictionary:
            MCPServer.notify_prompts_list_changed()
            return _text("prompts changed"))
    
    MCPServer.register_function("test_streaming_elicitation",
        "Asks for a name through an input request, never through a server request.",
        {},
        func(args: Dictionary) -> Dictionary:
            var token = args["_meta"].get("progressToken")
            if token != null:
                MCPServer.send_progress(token, 1.0, 2.0)
            var name = _accepted(MCPServer.get_input_response(args, "user_name"), "name")
            if name == null:
                return MCPServer.input_required({ "user_name": _elicit("What is your name?", { "name": { "type": "string" } }) })
            return _text("Hello, %s!" % name),
        {}, { "annotations": { "readOnlyHint": true } })
    
    MCPServer.register_function("test_logging_tool",
        "Logs at info and warning for this call only (needs _meta logLevel on 2026-07-28).",
        {},
        func(args: Dictionary) -> Dictionary:
            MCPServer.send_log_message("info", "info from test_logging_tool", "fixture", args)
            MCPServer.send_log_message("warning", "warning from test_logging_tool", "fixture", args)
            return _text("logged"),
        {}, { "annotations": { "readOnlyHint": true } })
    
    MCPServer.register_function("json_schema_2020_12_tool",
        "Tool with JSON Schema 2020-12 keywords.",
        {
            "$schema": "https://json-schema.org/draft/2020-12/schema",
            "type": "object",
            "$defs": { "address": { "$anchor": "addressDef", "type": "object",
                "properties": { "street": { "type": "string" }, "city": { "type": "string" } } } },
            "properties": {
                "name": { "type": "string" },
                "address": { "$ref": "#/$defs/address" },
                "contactMethod": { "type": "string", "enum": ["phone", "email"] },
                "phone": { "type": "string" },
                "email": { "type": "string" }
            },
            "allOf": [{ "anyOf": [{ "required": ["phone"] }, { "required": ["email"] }] }],
            "if": { "properties": { "contactMethod": { "const": "phone" } }, "required": ["contactMethod"] },
            "then": { "required": ["phone"] },
            "else": { "required": ["email"] },
            "additionalProperties": false
        },
        func(args: Dictionary) -> Dictionary:
            return _text("contact: " + str(args.get("name", ""))),
        {}, { "annotations": { "readOnlyHint": true } })
    
    MCPServer.register_function("test_custom_header",
        "Mirrors `region` into the Mcp-Param-Region header (x-mcp-header).",
        {
            "type": "object",
            "properties": {
                "region": { "type": "string", "x-mcp-header": "Region" },
                "query": { "type": "string" }
            },
            "required": ["region"]
        },
        func(args: Dictionary) -> Dictionary:
            return _text("region=" + str(args.get("region", ""))),
        {}, { "annotations": { "readOnlyHint": true } })
    
    # Invalid x-mcp-header (space in the name): the registry must refuse it.
    MCPServer.register_function("test_bad_header_tool", "Never registered.",
        { "type": "object", "properties": { "city": { "type": "string", "x-mcp-header": "Bad Header" } } },
        func(_args: Dictionary) -> Dictionary: return _text("unreachable"))

func _register_input_required_fixtures() -> void:
    var ask_name := { "user_name": _elicit("What is your name?", { "name": { "type": "string" } }) }
    
    MCPServer.register_function("test_input_required_result_elicitation", "Asks for a name, then greets.", {},
        func(args: Dictionary) -> Dictionary:
            var answer = MCPServer.get_input_response(args, "user_name")
            if answer is Dictionary and answer.get("action") in ["decline", "cancel"]:
                return _text("No name given.")
            var name = _accepted(answer, "name")
            if not (name is String):
                return MCPServer.input_required(ask_name)
            return _text("Hello, %s!" % name))
    
    MCPServer.register_function("test_input_required_result_sampling", "Asks the client's model a question.", {},
        func(args: Dictionary) -> Dictionary:
            var answer = MCPServer.get_input_response(args, "capital_question")
            if answer == null:
                return MCPServer.input_required({ "capital_question": _sample("What is the capital of France?", 100) })
            return _text("The model said: " + _sampled_text(answer)))
    
    MCPServer.register_function("test_input_required_result_list_roots", "Asks for the client's roots.", {},
        func(args: Dictionary) -> Dictionary:
            var answer = MCPServer.get_input_response(args, "client_roots")
            if not (answer is Dictionary) or not (answer.get("roots") is Array):
                return MCPServer.input_required({ "client_roots": ROOTS_REQUEST })
            var uris: Array = []
            for root in answer["roots"]:
                if root is Dictionary:
                    uris.append(str(root.get("uri", "")))
            return _text("Roots: " + ", ".join(uris)))
    
    MCPServer.register_function("test_input_required_result_request_state", "Round-trips requestState.", {},
        func(args: Dictionary) -> Dictionary:
            var state := MCPServer.get_request_state(args)
            var answer = MCPServer.get_input_response(args, "confirm")
            if state.get("step") != "confirm" or answer == null:
                return MCPServer.input_required(
                    { "confirm": _elicit("Please confirm", { "ok": { "type": "boolean" } }) },
                    { "step": "confirm" })
            return _text("state-ok: confirmed=%s" % str(_accepted(answer, "ok"))))
    
    MCPServer.register_function("test_input_required_result_multiple_inputs", "Asks for three things at once.", {},
        func(args: Dictionary) -> Dictionary:
            var all_requests := {
                "user_name": _elicit("What is your name?", { "name": { "type": "string" } }),
                "greeting": _sample("Generate a greeting", 50),
                "client_roots": ROOTS_REQUEST
            }
            var responses := MCPServer.get_input_responses(args)
            var missing := {}
            for key in all_requests:
                if not responses.has(key):
                    missing[key] = all_requests[key]
            if not missing.is_empty():
                return MCPServer.input_required(missing, { "round": 1 })
            return _text("%s / %s / %d roots" % [str(_accepted(responses["user_name"], "name")),
                _sampled_text(responses["greeting"]), responses["client_roots"].get("roots", []).size()]))
    
    MCPServer.register_function("test_input_required_result_multi_round", "Asks twice, carrying state.", {},
        func(args: Dictionary) -> Dictionary:
            var state := MCPServer.get_request_state(args)
            var stage := int(state.get("stage", 0))
            if stage == 1:
                var name = _accepted(MCPServer.get_input_response(args, "step1"), "name")
                if name is String:
                    return MCPServer.input_required(
                        { "step2": _elicit("Step 2: What is your favorite color?", { "color": { "type": "string" } }) },
                        { "stage": 2, "name": name })
            elif stage == 2:
                var color = _accepted(MCPServer.get_input_response(args, "step2"), "color")
                if color is String:
                    return _text("%s likes %s." % [state.get("name", "?"), color])
                return MCPServer.input_required(
                    { "step2": _elicit("Step 2: What is your favorite color?", { "color": { "type": "string" } }) }, state)
            return MCPServer.input_required(
                { "step1": _elicit("Step 1: What is your name?", { "name": { "type": "string" } }) }, { "stage": 1 }))
    
    MCPServer.register_function("test_input_required_result_tampered_state", "Signs its requestState.", {},
        func(args: Dictionary) -> Dictionary:
            var state := MCPServer.get_request_state(args)
            if state.get("issued") != true or MCPServer.get_input_response(args, "confirm") == null:
                return MCPServer.input_required(
                    { "confirm": _elicit("Please confirm", { "ok": { "type": "boolean" } }) }, { "issued": true })
            return _text("state verified"))
    
    MCPServer.register_function("test_input_required_result_capabilities", "Only asks for what the client supports.", {},
        func(args: Dictionary) -> Dictionary:
            if not MCPServer.get_input_responses(args).is_empty():
                return _text("got %d answers" % MCPServer.get_input_responses(args).size())
            var requests := {}
            if MCPServer.client_supports(args, "elicitation"):
                requests["user_name"] = _elicit("What is your name?", { "name": { "type": "string" } })
            if MCPServer.client_supports(args, "sampling"):
                requests["greeting"] = _sample("Generate a greeting", 50)
            if MCPServer.client_supports(args, "roots"):
                requests["client_roots"] = ROOTS_REQUEST
            if requests.is_empty():
                return _text("The client supports no input requests.")
            return MCPServer.input_required(requests))

func _register_task_extension_fixtures() -> void:
    MCPServer.register_function("greet", "Says hello.",
        { "type": "object", "properties": { "name": { "type": "string" } }, "required": ["name"] },
        func(args: Dictionary) -> Dictionary:
            return _text("Hello, %s!" % str(args.get("name", ""))),
        {}, { "annotations": { "readOnlyHint": true } })
    
    MCPServer.register_function("slow_compute", "Works for `seconds` seconds. Task-capable; stops when cancelled.",
        { "type": "object", "properties": { "seconds": { "type": "number", "default": 1 } } },
        func(args: Dictionary) -> Dictionary:
            var deadline := Time.get_ticks_msec() + int(float(args.get("seconds", 1)) * 1000.0)
            while Time.get_ticks_msec() < deadline:
                if not MCPServer.is_request_active(args):
                    _task_cleanups += 1 # visible through test_task_cleanups
                    return _text("stopped")
                await get_tree().process_frame
            return _text("Computed in %s s" % str(args.get("seconds", 1))),
        {}, { "taskSupport": "optional", "annotations": { "readOnlyHint": true } })
    
    MCPServer.register_function("failing_job", "Fails with a tool error after about a second. Task only.", {},
        func(_args: Dictionary) -> Dictionary:
            await get_tree().create_timer(1.0).timeout
            return { "isError": true, "content": [{ "type": "text", "text": "The job failed." }] },
        {}, { "taskSupport": "required" })
    
    MCPServer.register_function("protocol_error_job", "Ends with a protocol error (the task fails).", {},
        func(_args: Dictionary) -> Dictionary:
            await get_tree().process_frame
            return MCPServer.protocol_error(MCPServer.ErrorCode.INTERNAL_ERROR, "Simulated server failure"),
        {}, { "taskSupport": "optional" })
    
    var confirm := { "confirm": _elicit("Delete the item?", { "confirm": { "type": "boolean" } }) }
    MCPServer.register_function("confirm_delete", "Asks before deleting. Waits inside a task.", {},
        func(args: Dictionary) -> Dictionary:
            var answers: Dictionary
            if MCPServer.get_task_id(args) != "":
                answers = await MCPServer.request_input(args, confirm)
            else:
                answers = MCPServer.get_input_responses(args)
                if not answers.has("confirm"):
                    return MCPServer.input_required(confirm)
            return _text("Deleted." if _accepted(answers.get("confirm"), "confirm") == true else "Kept."),
        {}, { "taskSupport": "optional", "annotations": { "destructiveHint": true } })
    
    MCPServer.register_function("multi_input", "Asks two questions at once inside a task.", {},
        func(args: Dictionary) -> Dictionary:
            var answers = await MCPServer.request_input(args, {
                "first": _elicit("First value?", { "value": { "type": "string" } }),
                "second": _elicit("Second value?", { "value": { "type": "string" } })
            })
            return _text("first=%s second=%s" % [str(_accepted(answers.get("first"), "value")), str(_accepted(answers.get("second"), "value"))]),
        {}, { "taskSupport": "optional" })
    
    MCPServer.register_function("test_tool_with_task", "Asks for a name (MRTR), then finishes as a task.", {},
        func(args: Dictionary) -> Dictionary:
            var name = _accepted(MCPServer.get_input_response(args, "user_name"), "name")
            if not (name is String):
                return MCPServer.input_required({ "user_name": _elicit("What is your name?", { "name": { "type": "string" } }) })
            await get_tree().create_timer(0.2).timeout
            return _text("Hello, %s! (finished as a task)" % name),
        {}, { "taskSupport": "required" })

# --- Game-wide tools ---

var _jump_presses := 0
var _last_key := ""

func _input(event: InputEvent) -> void:
    if event.is_action_pressed("mcp_test_jump"):
        _jump_presses += 1
    if event is InputEventKey and event.pressed:
        _last_key = OS.get_keycode_string(event.keycode)

## A node whose members are exposed to AI through MCPServer.expose_*.
class ExposedTarget extends Node:
    var speed: float = 1.0
    var label: String = "start"
    var tint: Color = Color.WHITE
    var spot: Vector2 = Vector2.ZERO
    var hidden_secret: int = 42
    func add(a: int, b: int) -> int:
        return a + b
    func move_by(offset: Vector2, times: int = 1) -> Vector2:
        spot += offset * times
        return spot
    func wait_and_echo(text: String) -> String:
        await get_tree().process_frame
        return "echo:" + text

func _register_game_tool_fixtures() -> void:
    # Define input actions before registering simulate_input: its schema lists them.
    if not InputMap.has_action("mcp_test_jump"):
        InputMap.add_action("mcp_test_jump")
    for script_path in ["tool_screenshot.gd", "tool_simulate_input.gd", "tool_time_control.gd", "tool_get_logs.gd"]:
        var tool = load("res://addons/mcp_server/tools/" + script_path).new()
        add_child(tool)
        MCPServer.register_tool(tool)
    
    MCPServer.register_function("test_input_stats", "How often mcp_test_jump was pressed and the last key.", {},
        func(_args: Dictionary) -> Dictionary:
            return { "jump_presses": _jump_presses, "last_key": _last_key },
        {}, { "outputSchema": { "type": "object", "properties": {
            "jump_presses": { "type": "integer" }, "last_key": { "type": "string" } }, "required": ["jump_presses", "last_key"] } })
    
    var target := ExposedTarget.new()
    target.name = "ExposedTarget"
    add_child(target)
    MCPServer.expose_property(target, "speed")
    MCPServer.expose_property(target, "label", false)
    MCPServer.expose_property(target, "tint")
    MCPServer.expose_property(target, "spot")
    MCPServer.expose_method(target, "add", "Adds two integers.")
    MCPServer.expose_method(target, "move_by", "Moves spot by offset, times times.")
    MCPServer.expose_method(target, "wait_and_echo", "Echoes after a frame (coroutine).")
    
    MCPServer.register_event("fixture.ping", "Emitted by test_emit_event.",
        { "type": "object", "properties": { "n": { "type": "integer" }, "team": { "type": "string" } } },
        { "type": "object", "properties": { "team": { "type": "string", "description": "Only this team." } } })
    MCPServer.register_event_poll_tool()
    MCPServer.register_function("test_emit_event", "Emits `count` fixture.ping events for `team`.",
        { "type": "object", "properties": { "count": { "type": "integer", "default": 1 }, "team": { "type": "string", "default": "red" } } },
        func(args: Dictionary) -> Dictionary:
            for i in int(args.get("count", 1)):
                MCPServer.emit_event("fixture.ping", { "n": i, "team": str(args.get("team", "red")) })
            return _text("emitted"))
    
    MCPServer.register_function("test_toggle_event_type", "Registers or removes the fixture.temp event type.", {},
        func(_args: Dictionary) -> Dictionary:
            if MCPServer.event_hub.types.has("fixture.temp"):
                MCPServer.unregister_event("fixture.temp")
                return _text("removed")
            MCPServer.register_event("fixture.temp", "Exists between two toggles.", {})
            return _text("added"))
    
    MCPServer.register_function("test_make_error", "push_error and push_warning with a marker text.",
        { "type": "object", "properties": { "marker": { "type": "string" } }, "required": ["marker"] },
        func(args: Dictionary) -> Dictionary:
            push_warning("fixture warning " + str(args["marker"]))
            push_error("fixture error " + str(args["marker"]))
            return _text("logged"))

# --- Skills ---

func _register_skill_fixtures() -> void:
    # First, so skill scenarios that pick the first skill get one with a subfolder.
    MCPServer.register_skill_directory("res://addons/mcp_server/skills/godot-playtest")
    MCPServer.register_skill("fixtures", {
        "SKILL.md": "---\nname: memory-skill\ndescription: \"Built in memory: no folder needed.\"\nmetadata:\n  origin: fixture\n---\n# Memory skill\nSee notes/a.txt.\n",
        "notes/a.txt": "alpha\n",
        "notes/deeper/b.json": "{\"b\": 1}\n",
    })
    MCPServer.register_dynamic_skill("fixtures", func() -> Dictionary:
        return { "SKILL.md": "---\nname: live-counter\ndescription: Shows fixture://counter, built on every read.\n---\nCounter: %d\n" % _counter })
    # Refused: the name breaks the Agent Skills naming rules.
    MCPServer.register_skill("fixtures", { "SKILL.md": "---\nname: Bad_Name\ndescription: never served\n---\n" })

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
    
    # H. Tool with Progress: 0/100, 50/100, 100/100 about 50 ms apart
    MCPServer.register_function(
        "test_tool_with_progress",
        "Sends progress updates during execution.",
        {},
        func(args: Dictionary) -> Dictionary:
            var meta = args.get("_meta", {})
            var token = meta.get("progressToken")
            for i in range(3):
                if token != null:
                    MCPServer.send_progress(token, float(i * 50), 100.0)
                if i < 2:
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
