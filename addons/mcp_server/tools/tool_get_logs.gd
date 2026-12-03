extends MCPTool

## Returns recent engine errors, warnings and prints captured by MCPServer (needs Godot 4.5+
## for the Logger class). Clients page with after_seq: pass next_seq from the last call.

func get_tool_name() -> String:
    return "get_game_logs"

func get_title() -> String:
    return "Get Game Logs"

func get_description() -> String:
    return "Recent engine errors and warnings (and prints with min_level 'info'), oldest first. " + \
        "Pass after_seq = next_seq of the previous call to get only new entries."

func get_annotations() -> Dictionary:
    return { "readOnlyHint": true, "idempotentHint": true, "openWorldHint": false }

func get_input_schema() -> Dictionary:
    return {
        "type": "object",
        "properties": {
            "min_level": { "type": "string", "enum": ["info", "warning", "error"], "default": "warning" },
            "after_seq": { "type": "integer", "minimum": 0, "default": 0, "description": "Only entries after this sequence number." },
            "limit": { "type": "integer", "minimum": 1, "maximum": 200, "default": 50 }
        }
    }

func get_output_schema() -> Dictionary:
    return {
        "type": "object",
        "properties": {
            "entries": { "type": "array", "items": { "type": "object" } },
            "next_seq": { "type": "integer" },
            "missed": { "type": "boolean", "description": "Older entries after after_seq were dropped from the buffer." }
        },
        "required": ["entries", "next_seq", "missed"]
    }

func execute(args: Dictionary) -> Dictionary:
    if MCPServer.log_capture == null:
        return { "isError": true, "content": [{ "type": "text", "text": "Log capture needs Godot 4.5 or newer (Logger class)." }] }
    var level := str(args.get("min_level", "warning"))
    if not ["info", "warning", "error"].has(level):
        level = "warning"
    return MCPServer.log_capture.read(maxi(int(args.get("after_seq", 0)), 0), level, clampi(int(args.get("limit", 50)), 1, 200))
