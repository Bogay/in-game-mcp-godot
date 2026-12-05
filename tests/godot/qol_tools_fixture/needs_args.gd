extends MCPTool

var _x: int
func _init(x: int) -> void:
    _x = x

func get_tool_name() -> String:
    return "should_be_skipped"

func execute(_args: Dictionary) -> Dictionary:
    return MCPResult.text(str(_x))
