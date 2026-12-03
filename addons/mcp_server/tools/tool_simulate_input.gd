extends MCPTool

## Presses an input action, a key or a mouse button for a while, then releases it,
## through Input.parse_input_event() so the game sees normal input events.
## Restrict what the AI may press with allowed_actions / allow_keys / allow_mouse.

## Input map actions the AI may press. Empty means every action of the game's InputMap
## except Godot's built-in "ui_*" actions (list those here to allow them).
@export var allowed_actions: PackedStringArray = []
@export var allow_keys: bool = true
@export var allow_mouse: bool = true
## Longest press, in milliseconds.
@export var max_duration_ms: int = 5000

const MOUSE_BUTTONS := { "left": MOUSE_BUTTON_LEFT, "right": MOUSE_BUTTON_RIGHT, "middle": MOUSE_BUTTON_MIDDLE }

func get_tool_name() -> String:
    return "simulate_input"

func get_title() -> String:
    return "Simulate Input"

func get_description() -> String:
    var actions := _actions()
    var shown := ", ".join(actions.slice(0, 30)) + (" ..." if actions.size() > 30 else "")
    return "Presses one input for duration_ms, then releases it. Give exactly one of action, key or mouse_button " + \
        "(position alone moves the mouse). Actions: %s." % (shown if shown != "" else "none")

func get_annotations() -> Dictionary:
    return { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": false, "openWorldHint": false }

func get_input_schema() -> Dictionary:
    var action_schema := { "type": "string", "description": "Input map action, e.g. 'jump'." }
    if not _actions().is_empty():
        action_schema["enum"] = _actions()
    return {
        "type": "object",
        "properties": {
            "action": action_schema,
            "key": { "type": "string", "description": "Key name as in Godot, e.g. 'Space', 'W', 'Enter', 'Up'." },
            "mouse_button": { "type": "string", "enum": MOUSE_BUTTONS.keys() },
            "position": {
                "type": "object",
                "description": "Mouse position in viewport pixels (for mouse_button, or alone to move the mouse).",
                "properties": { "x": { "type": "number" }, "y": { "type": "number" } },
                "required": ["x", "y"]
            },
            "duration_ms": { "type": "integer", "minimum": 0, "maximum": max_duration_ms, "default": 100,
                "description": "How long to hold before releasing." }
        }
    }

func execute(args: Dictionary) -> Dictionary:
    var chosen := ["action", "key", "mouse_button"].filter(func(k): return args.has(k))
    if chosen.size() > 1:
        return _error("Give only one of action, key or mouse_button.")
    var position = null
    if args.has("position"):
        var pos = args["position"]
        if not (pos is Dictionary) or not (pos.get("x") is float or pos.get("x") is int) or not (pos.get("y") is float or pos.get("y") is int):
            return _error("position must be { \"x\": number, \"y\": number }.")
        position = Vector2(pos["x"], pos["y"])
    if chosen.is_empty() and position == null:
        return _error("Give action, key, mouse_button or position.")
    
    var press: InputEvent
    var release: InputEvent
    var label := ""
    if args.has("action"):
        var action := str(args["action"])
        if not _actions().has(action):
            return _error("Unknown or not allowed action '%s'." % action)
        press = InputEventAction.new()
        press.action = action
        press.pressed = true
        press.strength = 1.0
        release = InputEventAction.new()
        release.action = action
        release.pressed = false
        label = "action '%s'" % action
    elif args.has("key"):
        if not allow_keys:
            return _error("Key input is not allowed in this game; use an action.")
        var keycode := OS.find_keycode_from_string(str(args["key"]))
        if keycode == KEY_NONE:
            return _error("Unknown key '%s'." % args["key"])
        press = _key_event(keycode, true)
        release = _key_event(keycode, false)
        label = "key '%s'" % OS.get_keycode_string(keycode)
    elif args.has("mouse_button") or position != null:
        if not allow_mouse:
            return _error("Mouse input is not allowed in this game.")
        if not is_inside_tree():
            return _error("The input tool must be in the scene tree.")
        if position == null:
            position = get_viewport().get_mouse_position()
        if args.has("mouse_button"):
            var button = MOUSE_BUTTONS.get(str(args["mouse_button"]))
            if button == null:
                return _error("mouse_button must be one of %s." % ", ".join(MOUSE_BUTTONS.keys()))
            press = _mouse_event(button, true, position)
            release = _mouse_event(button, false, position)
            label = "%s mouse button at (%d, %d)" % [args["mouse_button"], position.x, position.y]
    
    var tree := Engine.get_main_loop() as SceneTree
    await tree.process_frame   # Execution Rule: inject input between frames
    if position != null:
        var motion := InputEventMouseMotion.new()
        motion.position = position
        motion.global_position = position
        Input.parse_input_event(motion)
        if press == null:
            return _text("Moved the mouse to (%d, %d)." % [position.x, position.y])
    Input.parse_input_event(press)
    var duration := clampi(int(args.get("duration_ms", 100)), 0, max_duration_ms)
    var end := Time.get_ticks_msec() + duration
    while Time.get_ticks_msec() < end and MCPServer.is_request_active(args):
        await tree.process_frame
    Input.parse_input_event(release)
    return _text("Pressed %s for %d ms." % [label, duration])

func _actions() -> Array:
    var out: Array = []
    for action in InputMap.get_actions():
        var action_name := str(action)
        if allowed_actions.has(action_name) or (allowed_actions.is_empty() and not action_name.begins_with("ui_")):
            out.append(action_name)
    return out

static func _key_event(keycode: Key, pressed: bool) -> InputEventKey:
    var event := InputEventKey.new()
    event.keycode = keycode
    event.physical_keycode = keycode
    event.pressed = pressed
    return event

static func _mouse_event(button: MouseButton, pressed: bool, position: Vector2) -> InputEventMouseButton:
    var event := InputEventMouseButton.new()
    event.button_index = button
    event.pressed = pressed
    event.position = position
    event.global_position = position
    return event

static func _text(text: String) -> Dictionary:
    return { "content": [{ "type": "text", "text": text }] }

static func _error(text: String) -> Dictionary:
    return { "isError": true, "content": [{ "type": "text", "text": text }] }
