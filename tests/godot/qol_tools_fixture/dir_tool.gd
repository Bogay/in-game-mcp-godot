extends MCPTool

func get_tool_name() -> String:
    return "fixture_dir_tool"

func get_description() -> String:
    return "Loaded from a folder."

func get_input_schema() -> Dictionary:
    return { "type": "object", "properties": {} }

func get_annotations() -> Dictionary:
    return { "readOnlyHint": true }

func execute(_args: Dictionary) -> Dictionary:
    return MCPResult.text("from_dir")
