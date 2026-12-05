extends MCPTool
class_name DynamicMCPTool

## Keys accepted in the `options` Dictionary of register_function().
const OPTION_KEYS: PackedStringArray = ["title", "annotations", "outputSchema", "taskSupport", "icons", "validate", "timeout_sec", "tags", "owner", "app"]

var _tool_name: String
var _description: String
var _schema: Dictionary
var _target: Callable
var _metadata: Dictionary
var _options: Dictionary

func _init(p_tool_name: String, p_description: String, p_schema: Dictionary, p_target: Callable, p_metadata: Dictionary = {}, p_options: Dictionary = {}) -> void:
    _tool_name = p_tool_name
    _description = p_description
    _schema = p_schema
    _target = p_target
    _metadata = p_metadata.duplicate(true)
    _options = p_options
    var app_uri = p_options.get("app", "")
    if app_uri is String and app_uri != "":
        var ui: Dictionary = _metadata.get("ui", {}) if _metadata.get("ui") is Dictionary else {}
        ui["resourceUri"] = app_uri
        _metadata["ui"] = ui
    for key in p_options:
        if not OPTION_KEYS.has(key):
            push_warning("[MCP] Tool '%s': unknown option '%s' (expected one of %s)." % [p_tool_name, key, OPTION_KEYS])

func get_tool_name() -> String:
    return _tool_name

func get_description() -> String:
    return _description

func get_tool_metadata() -> Dictionary:
    return _metadata

func get_title() -> String:
    return str(_options.get("title", ""))

func get_annotations() -> Dictionary:
    var annotations = _options.get("annotations", {})
    return annotations if annotations is Dictionary else {}

func get_output_schema() -> Dictionary:
    var schema = _options.get("outputSchema", {})
    return schema if schema is Dictionary else {}

func get_icons() -> Array:
    var icons = _options.get("icons", [])
    return icons if icons is Array else []

func get_task_support() -> String:
    return str(_options.get("taskSupport", "forbidden"))

func should_validate() -> bool:
    return bool(_options.get("validate", false))

func get_timeout_sec() -> float:
    var v = _options.get("timeout_sec", 0.0)
    return float(v) if (v is float or v is int) else 0.0

func get_input_schema() -> Dictionary:
    if _schema.is_empty() or not _schema.has("type"):
        var full_schema = { "type": "object", "properties": {}, "required": [] }
        full_schema.merge(_schema, true)
        return full_schema
    return _schema

func execute(args: Dictionary) -> Dictionary:
    if not _target.is_valid():
        return {
            "isError": true,
            "content": [{"type": "text", "text": "Target Callable is no longer valid or has been freed."}]
        }
    
    @warning_ignore("redundant_await")
    var result = await _target.call(args)
    
    if result is Dictionary:
        return result
        
    return {
        "isError": false,
        "content": [{"type": "text", "text": str(result)}]
    }
