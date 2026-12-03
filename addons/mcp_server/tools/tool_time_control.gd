extends MCPTool

## Pauses the game, changes its speed, or steps a paused game frame by frame.
## MCPServer keeps running while the tree is paused (its process_mode is ALWAYS), so the
## client can always unpause. Nodes that must keep running while paused need
## process_mode = PROCESS_MODE_ALWAYS themselves.

## Slowest and fastest Engine.time_scale a client may set.
@export var min_time_scale: float = 0.1
@export var max_time_scale: float = 4.0
## Most physics frames one call may step.
@export var max_step_frames: int = 600

func get_tool_name() -> String:
    return "control_time"

func get_title() -> String:
    return "Control Game Time"

func get_description() -> String:
    return "Pauses or resumes the game, sets its speed (time_scale), or advances a paused game by step_frames physics frames. " + \
        "With no arguments it only reports the current state."

func get_annotations() -> Dictionary:
    return { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false }

func get_input_schema() -> Dictionary:
    return {
        "type": "object",
        "properties": {
            "paused": { "type": "boolean", "description": "true pauses the scene tree, false resumes it." },
            "time_scale": { "type": "number", "minimum": min_time_scale, "maximum": max_time_scale,
                "description": "Game speed: 1 is normal, 0.5 half speed, 2 double speed." },
            "step_frames": { "type": "integer", "minimum": 1, "maximum": max_step_frames,
                "description": "Run this many physics frames, then pause again. Pauses first if needed." }
        }
    }

func get_output_schema() -> Dictionary:
    return {
        "type": "object",
        "properties": {
            "paused": { "type": "boolean" },
            "time_scale": { "type": "number" },
            "physics_frames": { "type": "integer", "description": "Engine.get_physics_frames() after the call." },
            "stepped": { "type": "integer" }
        },
        "required": ["paused", "time_scale", "physics_frames", "stepped"]
    }

func execute(args: Dictionary) -> Dictionary:
    var tree := Engine.get_main_loop() as SceneTree
    if args.has("time_scale") and not (args["time_scale"] is float or args["time_scale"] is int):
        return _error("time_scale must be a number.")
    if args.has("paused") and not (args["paused"] is bool):
        return _error("paused must be a boolean.")
    await tree.process_frame   # Execution Rule
    if args.has("time_scale"):
        Engine.time_scale = clampf(float(args["time_scale"]), min_time_scale, max_time_scale)
    if args.has("paused"):
        tree.paused = args["paused"]
    var stepped := 0
    if args.has("step_frames"):
        var frames := clampi(int(args["step_frames"]), 1, max_step_frames)
        tree.paused = false
        while stepped < frames and MCPServer.is_request_active(args):
            await tree.physics_frame
            stepped += 1
        tree.paused = true
    return {
        "paused": tree.paused,
        "time_scale": Engine.time_scale,
        "physics_frames": Engine.get_physics_frames(),
        "stepped": stepped
    }

static func _error(text: String) -> Dictionary:
    return { "isError": true, "content": [{ "type": "text", "text": text }] }
