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

## Task-augmented execution (spec 2025-11-25): "forbidden" (default),
## "optional" or "required". When a client calls the tool as a task, execute()
## runs in the background and may await game events before returning.
## Use MCPServer.get_task_id(args) to tell whether this call is a task.
func get_task_support() -> String:
    return "forbidden"

## Optional icons for clients that show them (spec 2025-11-25):
## [{ "src": "https://... or data:image/png;base64,...", "mimeType": "image/png", "sizes": ["48x48"] }]
## MCPServer.make_icon(image) builds one from any Image.
func get_icons() -> Array:
    return []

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
    var icons = get_icons()
    if not icons.is_empty():
        manifest["icons"] = icons
    var task_support = get_task_support()
    if task_support != "forbidden":
        manifest["execution"] = { "taskSupport": task_support }
    var meta = get_tool_metadata()
    if not meta.is_empty():
        manifest["_meta"] = meta
    return manifest
