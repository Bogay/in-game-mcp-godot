extends MCPTool

## Captures the game window as an image so a model can see the game.
## The picture is scaled down to max_size (longest side) to keep it small.
## Headless runs have no rendered frame; the tool then returns an error.

## Largest max_size a client may ask for.
@export var max_allowed_size: int = 1280

func get_tool_name() -> String:
    return "take_screenshot"

func get_title() -> String:
    return "Take Screenshot"

func get_description() -> String:
    return "Captures the current game frame as an image (scaled so its longest side is at most max_size pixels)."

func get_annotations() -> Dictionary:
    return { "readOnlyHint": true, "idempotentHint": false, "openWorldHint": false }

func get_input_schema() -> Dictionary:
    return {
        "type": "object",
        "properties": {
            "max_size": { "type": "integer", "minimum": 64, "maximum": max_allowed_size, "default": 512,
                "description": "Longest side of the returned image in pixels." },
            "format": { "type": "string", "enum": ["png", "jpeg"], "default": "jpeg",
                "description": "jpeg is smaller; png is lossless." }
        }
    }

func execute(args: Dictionary) -> Dictionary:
    if DisplayServer.get_name() == "headless":
        return _error("No rendered frame: the game runs headless.")
    if not is_inside_tree():
        return _error("The screenshot tool must be in the scene tree.")
    # The frame is complete only after drawing; reading earlier gives the previous one.
    await RenderingServer.frame_post_draw
    var image := get_viewport().get_texture().get_image()
    if image == null or image.is_empty():
        return _error("The viewport has no image yet.")
    var max_size := clampi(int(args.get("max_size", 512)), 64, max_allowed_size)
    var original := image.get_size()
    var longest := maxi(original.x, original.y)
    if longest > max_size:
        var factor := float(max_size) / longest
        image.resize(maxi(1, roundi(original.x * factor)), maxi(1, roundi(original.y * factor)), Image.INTERPOLATE_BILINEAR)
    var use_png := str(args.get("format", "jpeg")) == "png"
    var bytes := image.save_png_to_buffer() if use_png else image.save_jpg_to_buffer(0.8)
    return {
        "content": [
            { "type": "image", "data": Marshalls.raw_to_base64(bytes), "mimeType": "image/png" if use_png else "image/jpeg" },
            { "type": "text", "text": "Game frame, %dx%d (window %dx%d)." % [image.get_width(), image.get_height(), original.x, original.y] }
        ]
    }

static func _error(text: String) -> Dictionary:
    return { "isError": true, "content": [{ "type": "text", "text": text }] }
