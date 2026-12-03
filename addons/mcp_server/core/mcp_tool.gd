extends Node
class_name MCPTool

func get_tool_name() -> String:
    return "unnamed_tool"

func get_description() -> String:
    return "No description."

func get_input_schema() -> Dictionary:
    return { "type": "object", "properties": {}, "required": [] }

func execute(_args: Dictionary) -> Dictionary:
    return { "isError": true, "content": [{"type": "text", "text": "Not Implemented"}] }

func get_tool_metadata() -> Dictionary:
    return {}

## Optional human-readable display name. Empty means clients show the tool name.
func get_title() -> String:
    return ""

## Optional behaviour hints: title, readOnlyHint, destructiveHint,
## idempotentHint, openWorldHint. Clients treat them as untrusted hints.
func get_annotations() -> Dictionary:
    return {}

## Optional JSON Schema (type "object") for the tool's structured result.
## When set, execute() should return "structuredContent" matching it,
## or a plain data Dictionary that the registry wraps for you.
func get_output_schema() -> Dictionary:
    return {}

func to_manifest() -> Dictionary:
    var manifest = {
        "name": get_tool_name(),
        "description": get_description(),
        "inputSchema": get_input_schema()
    }
    var title = get_title()
    if title != "":
        manifest["title"] = title
    var annotations = get_annotations()
    if not annotations.is_empty():
        manifest["annotations"] = annotations
    var output_schema = get_output_schema()
    if not output_schema.is_empty():
        manifest["outputSchema"] = output_schema
    var meta = get_tool_metadata()
    if not meta.is_empty():
        manifest["_meta"] = meta
    return manifest
