extends SceneTree

## Unit checks for the Step 1 QoL helpers: MCPResult, MCPSchemaValidator and MCPCallContext.
## No server is started.
## Run: MCP_AUTO_START=false ./bin/godot --headless --path . -s res://tests/godot/qol_unit_test.gd

const Result = preload("res://addons/mcp_server/core/mcp_result.gd")
const Validator = preload("res://addons/mcp_server/core/mcp_schema_validator.gd")
const CallContext = preload("res://addons/mcp_server/core/mcp_call_context.gd")
const ToolRegistry = preload("res://addons/mcp_server/core/mcp_tool_registry.gd")
const ResourceRegistry = preload("res://addons/mcp_server/core/mcp_resource_registry.gd")
const ProtocolHandler = preload("res://addons/mcp_server/core/mcp_protocol_handler.gd")

var failures := 0

func check(test_name: String, ok: bool, detail: Variant = "") -> void:
    if ok:
        print("  ✓ ", test_name)
    else:
        failures += 1
        print("  ✗ ", test_name, " — ", detail)

## Minimal stand-in for MCPServer so MCPCallContext can be tested without starting a server.
class FakeServer extends Node:
    var calls: Array = []
    var fake_task_id: String = ""
    var fake_active: bool = true
    var fake_inputs: Dictionary = {}
    var fake_state: Dictionary = {}
    var fake_caps: Dictionary = {}

    func get_task_id(_args: Dictionary) -> String:
        return fake_task_id

    func is_request_active(_args: Dictionary) -> bool:
        return fake_active

    func send_log_message(level: String, data: Variant, logger: String, args: Dictionary) -> void:
        calls.append(["log", level, data, logger, args])

    func send_progress(token: Variant, value: float, total: float, message: String) -> void:
        calls.append(["progress", token, value, total, message])

    func set_task_status_message(tid: String, message: String) -> void:
        calls.append(["status", tid, message])

    func input_required(input_requests: Dictionary, state: Dictionary) -> Dictionary:
        calls.append(["input_required", input_requests, state])
        return { "resultType": "inputRequired", "inputRequests": input_requests, "state": state }

    func get_input_response(_args: Dictionary, key: String) -> Variant:
        return fake_inputs.get(key, null)

    func get_request_state(_args: Dictionary) -> Dictionary:
        return fake_state

    func client_supports(_args: Dictionary, capability: String) -> bool:
        return bool(fake_caps.get(capability, false))

    signal _input_done

    func request_input(_args: Dictionary, input_requests: Dictionary) -> Dictionary:
        _input_done.emit.call_deferred()
        await _input_done
        calls.append(["request_input", input_requests])
        return { "answer": "yes" }

class MethodTarget extends RefCounted:
    signal _tick
    var last_log_tool: String = ""

    func heal(amount: int, pos: Vector2, tint: Color = Color(1, 0, 0), ctx: MCPCallContext = null) -> Dictionary:
        if ctx != null:
            last_log_tool = ctx.tool_name
            ctx.log("info", "healed %d" % amount)
        return { "amount": amount, "x": pos.x, "y": pos.y, "r": tint.r }

    func async_greet(who: String, ctx: MCPCallContext) -> String:
        _tick.emit.call_deferred()
        await _tick
        return "hello %s (%s)" % [who, ctx.era]

    func ping() -> void:
        pass

    func echo_any(v) -> Variant:
        return v

func _initialize() -> void:
    _run()

func _run() -> void:
    _test_result()
    _test_validator()
    await _test_call_context()
    await _test_register_method()
    await _test_middleware_timeout_history()
    await _test_visibility_and_owners()
    await _test_apps_and_dir_registration()

    print("\nAll QoL unit checks passed." if failures == 0 else "\n%d check(s) failed." % failures)
    quit(1 if failures > 0 else 0)

func _test_result() -> void:
    print("MCPResult")
    var t := Result.text("hello")
    check("text builds a text content block", t == { "content": [{ "type": "text", "text": "hello" }] }, t)

    var e := Result.error("bad input")
    check("error sets isError and text", e == { "isError": true, "content": [{ "type": "text", "text": "bad input" }] }, e)

    var j := Result.json({ "pos": Vector2(1, 2), "ok": true })
    var parsed = JSON.parse_string(j["content"][0]["text"])
    check("json converts Variants and formats JSON text",
        parsed is Dictionary and parsed.get("pos") == [1.0, 2.0] and parsed.get("ok") == true, j)

    var s1 := Result.structured({ "hp": 10 })
    check("structured without summary omits content",
        s1.get("structuredContent") == { "hp": 10 } and not s1.has("content"), s1)
    var s2 := Result.structured({ "hp": 10 }, "10 HP")
    check("structured with summary includes text content",
        s2.get("structuredContent") == { "hp": 10 } and s2["content"][0]["text"] == "10 HP", s2)

    var img := Image.create(2, 2, false, Image.FORMAT_RGBA8)
    img.fill(Color.RED)
    var r_img := Result.image(img, "red square")
    check("image encodes PNG base64 and optional caption",
        r_img["content"].size() == 2
        and r_img["content"][0]["type"] == "image"
        and r_img["content"][0]["mimeType"] == "image/png"
        and Marshalls.base64_to_raw(r_img["content"][0]["data"]).size() > 8
        and r_img["content"][1] == { "type": "text", "text": "red square" }, r_img)

    var tex := ImageTexture.create_from_image(img)
    var r_tex := Result.image(tex)
    check("image accepts Texture2D without caption",
        r_tex["content"].size() == 1 and r_tex["content"][0]["type"] == "image", r_tex)

    var r_bad_img := Result.image(Image.new())
    check("empty image returns a tool error", r_bad_img.get("isError") == true, r_bad_img)

    check("is_result detects result and marker dictionaries",
        Result.is_result(t)
        and Result.is_result(e)
        and Result.is_result(s1)
        and Result.is_result({ "resultType": "inputRequired" })
        and Result.is_result({ "__mcp_protocol_error": true })
        and not Result.is_result({ "hp": 10 })
        and not Result.is_result("plain"))

    check("from_value passes through finished results", Result.from_value(e) == e)
    check("from_value turns null into Done.", Result.from_value(null) == Result.text("Done."))
    check("from_value turns String and StringName into text",
        Result.from_value("hi") == Result.text("hi") and Result.from_value(&"yo") == Result.text("yo"))
    check("from_value turns Image into image result",
        Result.from_value(img)["content"][0]["type"] == "image")
    check("from_value turns plain data into JSON text by default",
        JSON.parse_string(Result.from_value({ "a": 1 })["content"][0]["text"]) == { "a": 1.0 })
    check("from_value uses structuredContent when structured_output is true",
        Result.from_value({ "a": 1 }, true) == { "structuredContent": { "a": 1 } })
    check("from_value wraps non-Dictionary values when structured_output is true",
        Result.from_value(42, true) == { "structuredContent": { "value": 42 } })

func _test_validator() -> void:
    print("MCPSchemaValidator")
    var schema := {
        "type": "object",
        "required": ["name", "count"],
        "additionalProperties": false,
        "properties": {
            "name": { "type": "string", "minLength": 2, "maxLength": 10, "pattern": "^[a-z]+$" },
            "count": { "type": "integer", "minimum": 1, "maximum": 5 },
            "ratio": { "type": "number", "exclusiveMinimum": 0.0, "exclusiveMaximum": 1.0 },
            "mode": { "type": "string", "enum": ["fast", "safe"] },
            "version": { "const": 2 },
            "tags": { "type": "array", "minItems": 1, "maxItems": 3, "items": { "type": "string" } },
            "opt": { "type": ["string", "null"] },
        }
    }

    var valid_args := {
        "name": "hero",
        "count": 3.0, # JSON numbers arrive as floats
        "ratio": 0.5,
        "mode": "fast",
        "version": 2.0,
        "tags": ["a", "b"],
        "opt": null,
        "_meta": { "session_id": "s1" }, # root _meta must be ignored even with additionalProperties: false
    }
    var errs := Validator.validate(valid_args, schema)
    check("accepts valid arguments (including whole-float integer and root _meta)", errs.is_empty(), errs)

    errs = Validator.validate({ "name": "hero", "count": 1.5 }, schema)
    check("rejects fractional float for integer", errs.size() == 1 and errs[0].contains("/count"), errs)

    errs = Validator.validate({ "name": "A", "count": 9, "ratio": 1.0, "mode": "turbo", "version": 3, "extra": true }, schema)
    check("reports multiple problems in one pass",
        errs.size() >= 6
        and _has_error(errs, "/name")
        and _has_error(errs, "/count")
        and _has_error(errs, "/ratio")
        and _has_error(errs, "/mode")
        and _has_error(errs, "/version")
        and _has_error(errs, "/extra"), errs)

    errs = Validator.validate({}, schema)
    check("reports missing required properties",
        _has_error(errs, "/name") and _has_error(errs, "/count"), errs)

    errs = Validator.validate({ "name": "hero", "count": 2, "tags": [] }, schema)
    check("checks minItems on arrays", _has_error(errs, "/tags"), errs)

    errs = Validator.validate({ "name": "hero", "count": 2, "tags": ["ok", 99] }, schema)
    check("checks array item schema with index path", _has_error(errs, "/tags/1"), errs)

    errs = Validator.validate({ "name": "hero", "count": 2, "opt": 123 }, schema)
    check("checks union type arrays", _has_error(errs, "/opt"), errs)

    var any_one_schema := {
        "type": "object",
        "properties": {
            "a": { "anyOf": [{ "type": "string" }, { "type": "integer" }] },
            "b": { "oneOf": [{ "type": "integer", "minimum": 0 }, { "type": "integer", "maximum": 10 }] },
        }
    }
    check("anyOf accepts matching branch and rejects non-matching",
        Validator.validate({ "a": "x" }, any_one_schema).is_empty()
        and not Validator.validate({ "a": true }, any_one_schema).is_empty())
    check("oneOf requires exactly one matching branch",
        Validator.validate({ "b": 20 }, any_one_schema).is_empty()
        and not Validator.validate({ "b": 5 }, any_one_schema).is_empty())

    var extra_schema := {
        "type": "object",
        "additionalProperties": { "type": "integer" },
    }
    check("additionalProperties schema validates unknown keys",
        Validator.validate({ "k": 1 }, extra_schema).is_empty()
        and _has_error(Validator.validate({ "k": "no" }, extra_schema), "/k"))

    var err_res := Validator.error_result("heal", PackedStringArray(["/amount: is required"]))
    check("error_result builds an isError tool result",
        err_res.get("isError") == true
        and err_res["content"][0]["text"].contains("heal")
        and err_res["content"][0]["text"].contains("/amount: is required"), err_res)

func _test_call_context() -> void:
    print("MCPCallContext")
    var server := FakeServer.new()
    root.add_child(server)

    var legacy_args := {
        "amount": 5,
        "_meta": {
            "tool_name": "heal",
            "session_id": "sess-1",
            "progressToken": "tok-1",
        }
    }
    var ctx := CallContext.new(server, legacy_args)
    check("extracts tool_name, strips _meta from arguments, defaults era to legacy",
        ctx.tool_name == "heal"
        and ctx.arguments == { "amount": 5 }
        and not ctx.arguments.has("_meta")
        and ctx.args.has("_meta")
        and ctx.era == "legacy", [ctx.tool_name, ctx.arguments, ctx.era])

    var modern_args := {
        "_meta": {
            "tool_name": "ping",
            CallContext.MODERN_VERSION_META: "2026-07-28",
        }
    }
    var mctx := CallContext.new(server, modern_args)
    check("detects 2026-07-28 era from protocolVersion meta", mctx.era == "2026-07-28", mctx.era)

    ctx.log("info", "healing", "combat")
    ctx.progress(1.0, 2.0, "halfway")
    ctx.set_status("ignored outside task")
    check("log and progress forward to server; set_status is a no-op outside tasks",
        server.calls.size() == 2
        and server.calls[0][0] == "log" and server.calls[0][1] == "info" and server.calls[0][3] == "combat"
        and server.calls[1] == ["progress", "tok-1", 1.0, 2.0, "halfway"], server.calls)

    # Progress without a token is a no-op
    mctx.progress(1.0, 1.0, "done")
    check("progress is a no-op without progressToken", server.calls.size() == 2, server.calls)

    server.fake_task_id = "task-42"
    ctx.set_status("working")
    check("task_id, is_task and set_status work inside a task",
        ctx.is_task() and ctx.task_id == "task-42"
        and server.calls.back() == ["status", "task-42", "working"], server.calls)

    server.fake_active = false
    check("is_active delegates to server", not ctx.is_active())

    server.fake_inputs = { "choice": "north" }
    server.fake_state = { "step": 2 }
    server.fake_caps = { "elicitation": true }
    var req_res := ctx.input_required({ "choice": { "type": "elicitation" } }, { "step": 1 })
    check("input_required, get_input, get_state and supports delegate to server",
        req_res.get("resultType") == "inputRequired"
        and ctx.get_input("choice") == "north"
        and ctx.get_input("missing") == null
        and ctx.get_state() == { "step": 2 }
        and ctx.supports("elicitation")
        and not ctx.supports("sampling"))

    var waited := await ctx.request_input({ "confirm": { "type": "elicitation" } })
    check("request_input awaits server.request_input", waited == { "answer": "yes" }, waited)

    ctx.metadata["caller"] = "test"
    check("metadata dictionary is writable", ctx.metadata.get("caller") == "test")

    server.queue_free()

func _test_register_method() -> void:
    print("register_method & validation")
    var server := FakeServer.new()
    var reg = ToolRegistry.new()
    var target := MethodTarget.new()

    reg.register_method(target, "heal", {
        "prefix": "rpg_",
        "description": "Heals at a position.",
        "params": { "amount": { "minimum": 1, "description": "HP to restore." } },
        "annotations": { "destructiveHint": false },
        "outputSchema": { "type": "object", "properties": { "amount": { "type": "integer" } } },
    }, server)

    check("registers with prefix + method name", reg.available_tools.has("rpg_heal"), reg.available_tools.keys())
    var manifest: Dictionary = reg.cached_manifests[0]
    var schema: Dictionary = manifest["inputSchema"]
    var props: Dictionary = schema["properties"]
    check("infers types, defaults, params override, and hides ctx",
        props.has("amount") and props["amount"].get("type") == "integer" and props["amount"].get("minimum") == 1
        and props.has("pos") and props["pos"].get("type") == "array" and props["pos"].get("minItems") == 2
        and props.has("tint") and props["tint"].get("type") == "string" and props["tint"].get("default") == "#ff0000"
        and not props.has("ctx")
        and schema["required"] == ["amount", "pos"], schema)
    check("validation is always on for register_method tools", reg.should_validate_tool(reg.available_tools["rpg_heal"]))

    var bad_val: Dictionary = reg.validate_tool_arguments(reg.available_tools["rpg_heal"], { "amount": 0, "pos": [1, 2] })
    check("validation rejects values violating param constraints",
        bad_val.get("isError") == true and bad_val["content"][0]["text"].contains("/amount"), bad_val)

    var ok_res: Dictionary = await reg.execute_duck_tool(reg.available_tools["rpg_heal"], {
        "amount": 5.0,
        "pos": [3, 4],
        "_meta": { "tool_name": "rpg_heal" },
    })
    check("converts JSON args, injects ctx, and returns structuredContent for outputSchema",
        ok_res.get("structuredContent") == { "amount": 5, "x": 3.0, "y": 4.0, "r": 1.0 }
        and target.last_log_tool == "rpg_heal"
        and server.calls.size() == 1 and server.calls[0][0] == "log", [ok_res, target.last_log_tool, server.calls])

    reg.register_methods(target, [
        { "method": "async_greet", "name": "greet_me", "description": "Greets." },
        "ping",
        "echo_any",
    ], { "prefix": "m_" }, server)
    check("register_methods handles strings and per-method option dicts",
        reg.available_tools.has("greet_me") and reg.available_tools.has("m_ping") and reg.available_tools.has("m_echo_any"),
        reg.available_tools.keys())

    var greet_res: Dictionary = await reg.execute_duck_tool(reg.available_tools["greet_me"], {
        "who": "Ada",
        "_meta": { CallContext.MODERN_VERSION_META: "2026-07-28" },
    })
    check("awaits coroutine methods and converts String to text result",
        greet_res == Result.text("hello Ada (2026-07-28)"), greet_res)

    var ping_res: Dictionary = await reg.execute_duck_tool(reg.available_tools["m_ping"], {})
    check("void method returns Done.", ping_res == Result.text("Done."), ping_res)

    var echo_res: Dictionary = await reg.execute_duck_tool(reg.available_tools["m_echo_any"], { "v": [1, 2] })
    check("untyped parameter accepts any JSON value",
        JSON.parse_string(echo_res["content"][0]["text"]) == [1.0, 2.0], echo_res)

    reg.register_function("plain_fn", "No validation by default.", {
        "type": "object", "properties": { "n": { "type": "integer" } }, "required": ["n"]
    }, func(_a): return Result.text("ok"))
    check("register_function does not validate by default", not reg.should_validate_tool(reg.available_tools["plain_fn"]))
    reg.validate_arguments = true
    check("global validate_arguments enables validation for all tools", reg.should_validate_tool(reg.available_tools["plain_fn"]))
    reg.validate_arguments = false
    reg.register_function("val_fn", "Opt-in validation.", {
        "type": "object", "properties": { "n": { "type": "integer" } }, "required": ["n"]
    }, func(_a): return Result.text("ok"), {}, { "validate": true })
    check("options.validate enables validation per tool", reg.should_validate_tool(reg.available_tools["val_fn"]))

    for t in reg.available_tools.values():
        if t is Node:
            t.free()
    server.free()

func _test_middleware_timeout_history() -> void:
    print("Middleware, timeouts & call history")
    var reg = ToolRegistry.new()
    var res_reg = ResourceRegistry.new()
    var proto = ProtocolHandler.new(reg, res_reg)
    var server := FakeServer.new()
    proto.server = server
    proto.call_history_size = 3

    var seen_events: Array = []
    proto.tool_call_finished.connect(func(entry): seen_events.append(entry))

    var order: Array = []
    var seen_meta_in_tool: Array = []
    reg.register_function("echo", "Echoes.", { "type": "object", "properties": {} }, func(a):
        order.append("tool")
        var c := CallContext.new(server, a)
        seen_meta_in_tool.append(c.metadata.get("tag", ""))
        return Result.text("base")
    )

    var mw1 := func(ctx: MCPCallContext, next: Callable) -> Dictionary:
        order.append("mw1_before")
        ctx.metadata["tag"] = "from_mw1"
        var r: Dictionary = await next.call()
        order.append("mw1_after")
        return r
    var mw2 := func(ctx: MCPCallContext, next: Callable) -> Dictionary:
        order.append("mw2_before:" + str(ctx.metadata.get("tag", "")))
        var r: Dictionary = await next.call()
        order.append("mw2_after")
        r["content"][0]["text"] += "!"
        return r

    proto.add_middleware(mw1)
    proto.add_middleware(mw2)
    var r1: Dictionary = await proto._execute_tool(reg.available_tools["echo"], { "_meta": { "tool_name": "echo" } })
    check("middleware runs outermost-first, shares metadata with tool, and can modify result",
        order == ["mw1_before", "mw2_before:from_mw1", "tool", "mw2_after", "mw1_after"]
        and seen_meta_in_tool == ["from_mw1"]
        and r1["content"][0]["text"] == "base!", [order, seen_meta_in_tool, r1])

    # Short-circuit middleware
    var blocker := func(_ctx: MCPCallContext, _next: Callable) -> Dictionary:
        return Result.error("blocked")
    proto.add_middleware(blocker)
    order.clear()
    var r2: Dictionary = await proto._execute_tool(reg.available_tools["echo"], { "_meta": { "tool_name": "echo" } })
    check("middleware can short-circuit before the tool runs",
        r2.get("isError") == true and r2["content"][0]["text"] == "blocked!" and not order.has("tool"), [r2, order])
    proto.remove_middleware(blocker)
    proto.remove_middleware(mw1)
    proto.remove_middleware(mw2)

    # Timeout
    var saw_inactive := [false]
    reg.register_function("slow", "Sleeps.", { "type": "object", "properties": {} }, func(a):
        var t := create_timer(0.35)
        await t.timeout
        saw_inactive[0] = not proto.is_request_active(a.get("_meta", {}))
        return Result.text("late")
    , {}, { "timeout_sec": 0.05 })
    var r_to: Dictionary = await proto._execute_tool(reg.available_tools["slow"], { "_meta": { "tool_name": "slow" } })
    check("per-tool timeout returns a tool error",
        r_to.get("isError") == true and r_to["content"][0]["text"].contains("timed out"), r_to)
    # Wait for the background coroutine to observe inactive state
    await create_timer(0.35).timeout
    check("is_request_active turns false after timeout", saw_inactive[0], saw_inactive)

    # Ring buffer size = 3; we made 3 calls (echo, blocked echo, slow timeout); add one more to test eviction
    await proto._execute_tool(reg.available_tools["echo"], { "_meta": { "tool_name": "echo", CallContext.MODERN_VERSION_META: "2026-07-28" } })
    var hist: Array = proto.get_call_history()
    check("call history keeps last N calls with statuses and emits signal",
        hist.size() == 3
        and seen_events.size() == 4
        and hist[0]["status"] == "error"
        and hist[1]["status"] == "timeout"
        and hist[2]["status"] == "ok" and hist[2]["era"] == "2026-07-28", hist)

    for t in reg.available_tools.values():
        if t is Node:
            t.free()
    server.free()

func _test_visibility_and_owners() -> void:
    print("Visibility, read-only mode, owners & freed pruning")
    var reg = ToolRegistry.new()
    var res_reg = ResourceRegistry.new()
    var changes := [0]
    reg.tools_changed.connect(func(): changes[0] += 1)

    reg.register_function("look", "Looks.", { "type": "object", "properties": {} },
        func(_a): return Result.text("seen"), {},
        { "annotations": { "readOnlyHint": true }, "tags": ["inspect", "common"] })
    reg.register_function("attack", "Attacks.", { "type": "object", "properties": {} },
        func(_a): return Result.text("hit"), {},
        { "annotations": { "destructiveHint": true }, "tags": ["combat", "common"] })
    reg.register_function("unannotated", "Old tool.", { "type": "object", "properties": {} },
        func(_a): return Result.text("old"))

    check("all three tools start enabled and listed",
        reg.cached_manifests.size() == 3 and reg.is_tool_enabled("attack"), reg.cached_manifests.size())

    var before_changes: int = changes[0]
    reg.set_tool_enabled("attack", false)
    check("set_tool_enabled hides one tool and emits tools_changed",
        not reg.is_tool_enabled("attack")
        and reg.get_visible_tool("attack") == null
        and reg.cached_manifests.size() == 2
        and changes[0] > before_changes)

    reg.set_tool_enabled("attack", true)
    reg.set_tag_enabled("combat", false)
    check("set_tag_enabled hides tagged tools",
        not reg.is_tool_enabled("attack") and reg.is_tool_enabled("look") and reg.cached_manifests.size() == 2)
    reg.set_tag_enabled("combat", true)
    check("re-enabling tag restores tool", reg.is_tool_enabled("attack") and reg.cached_manifests.size() == 3)

    reg.set_read_only_mode(true)
    check("read_only_mode keeps only readOnlyHint == true tools",
        reg.is_tool_enabled("look")
        and not reg.is_tool_enabled("attack")
        and not reg.is_tool_enabled("unannotated")
        and reg.cached_manifests.size() == 1, reg.cached_manifests)
    reg.set_read_only_mode(false)
    check("disabling read_only_mode restores all tools", reg.cached_manifests.size() == 3)

    # Owner-bound tool and resource
    var owner := Node.new()
    root.add_child(owner)
    reg.register_function("owned_tool", "Owned.", { "type": "object", "properties": {} },
        func(_a): return Result.text("hi"), {}, { "owner": owner })
    res_reg.register_dynamic_resource("test://owned", "Owned", "text/plain", "", func(): return "ok", { "owner": owner })
    check("owner-bound tool and resource are registered",
        reg.available_tools.has("owned_tool") and res_reg.available_resources.has("test://owned"))

    root.remove_child(owner)
    check("removing owner from tree unregisters owned tool and resource",
        not reg.available_tools.has("owned_tool") and not res_reg.available_resources.has("test://owned"))
    owner.free()

    # Pruning freed Node tools
    var node_tool := DynamicMCPTool.new("ephemeral", "Freed soon.", { "type": "object", "properties": {} }, func(_a): return Result.text("x"))
    reg.register_tool(node_tool)
    check("node tool registered", reg.get_visible_tool("ephemeral") == node_tool)
    node_tool.free()
    check("freed node tool is pruned safely on lookup",
        reg.get_visible_tool("ephemeral") == null and not reg.available_tools.has("ephemeral"))

    for t in reg.available_tools.values():
        if t is Node and is_instance_valid(t):
            t.free()

func _test_apps_and_dir_registration() -> void:
    print("register_app, options.app & register_tools_in")
    var mcp_server_script = load("res://addons/mcp_server/mcp_server.gd")
    var srv: Node = mcp_server_script.new()
    srv.auto_start = false
    root.add_child(srv)

    var meta: Dictionary = srv.register_app("ui://qol/panel", "QoL Panel", "<h1>Hi</h1>", "Demo app")
    check("register_app returns ui.resourceUri metadata",
        meta == { "ui": { "resourceUri": "ui://qol/panel" } }, meta)
    var res_obj = srv.resource_registry.available_resources.get("ui://qol/panel")
    check("register_app registers resource with mcp-app MIME type",
        res_obj != null and res_obj.get_mime_type() == "text/html;profile=mcp-app"
        and (await srv.resource_registry.read_duck_resource(res_obj)) == { "text": "<h1>Hi</h1>" })

    srv.register_function("app_tool", "Uses app.", { "type": "object", "properties": {} },
        func(_a): return Result.text("ok"), {}, { "app": "ui://qol/panel" })
    var manifest := {}
    for m in srv.cached_manifests:
        if m["name"] == "app_tool":
            manifest = m
            break
    check("options.app attaches _meta.ui.resourceUri to tool manifest",
        manifest.get("_meta", {}).get("ui", {}).get("resourceUri") == "ui://qol/panel", manifest)

    var loaded: int = srv.register_tools_in("res://tests/godot/qol_tools_fixture")
    check("register_tools_in loads tool and resource and skips script requiring _init args",
        loaded == 2
        and srv.available_tools.has("fixture_dir_tool")
        and not srv.available_tools.has("should_be_skipped")
        and srv.resource_registry.available_resources.has("fixture://dir_res"),
        [loaded, srv.available_tools.keys(), srv.resource_registry.available_resources.keys()])

    # Activity overlay is skipped in headless mode, but can be instantiated and attached directly
    srv.show_activity_overlay = true
    check("activity overlay is not auto-created in headless mode", srv._activity_overlay == null)
    var overlay_script = load("res://addons/mcp_server/debug/mcp_activity_overlay.gd")
    var overlay: CanvasLayer = overlay_script.new()
    srv.add_child(overlay)
    overlay.attach(srv)
    srv.tool_call_finished.emit({ "tool": "ping", "status": "ok", "duration_ms": 2, "result": "Done." })
    check("activity overlay renders rows on tool_call_finished", overlay._rows.get_child_count() == 1)
    overlay.free()

    root.remove_child(srv)
    srv.free()

func _has_error(errs: PackedStringArray, needle: String) -> bool:
    for e in errs:
        if e.contains(needle):
            return true
    return false
