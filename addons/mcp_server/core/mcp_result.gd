extends RefCounted
class_name MCPResult

## Helpers that build tool results (CallToolResult dictionaries), so tools do not repeat
## { "content": [{ "type": "text", "text": ... }] } by hand.
##
##     return MCPResult.text("Healed 10 HP.")
##     return MCPResult.error("No such item.")      # the model reads it and can retry
##     return MCPResult.json({ "hp": hp })           # pretty JSON text
##     return MCPResult.structured({ "hp": hp })     # for tools with an outputSchema
##     return MCPResult.image(get_viewport().get_texture().get_image())

const MCPVariant = preload("res://addons/mcp_server/core/mcp_variant.gd")

## Keys that mark a Dictionary as a finished result (or a marker the server handles).
const RESULT_KEYS: PackedStringArray = ["content", "structuredContent", "isError", "resultType", "__mcp_protocol_error"]

static func text(message: String) -> Dictionary:
    return { "content": [{ "type": "text", "text": message }] }

## A tool error. The call itself succeeds; the model sees the message and can react.
static func error(message: String) -> Dictionary:
    return { "isError": true, "content": [{ "type": "text", "text": message }] }

## Any value as pretty-printed JSON text (Vector2, Color, nodes... are converted first).
static func json(value: Variant) -> Dictionary:
    return text(JSON.stringify(MCPVariant.to_json(value), "  "))

## structuredContent for tools with an outputSchema; the server mirrors it as JSON text
## for older clients unless you pass your own `summary`.
static func structured(data: Dictionary, summary: String = "") -> Dictionary:
    var result := { "structuredContent": MCPVariant.to_json(data) }
    if summary != "":
        result["content"] = [{ "type": "text", "text": summary }]
    return result

## An image (PNG). Accepts an Image or a Texture2D. `caption` adds a text block after it.
static func image(source: Variant, caption: String = "") -> Dictionary:
    var img: Image = source.get_image() if source is Texture2D else source
    if not (img is Image) or img.is_empty():
        return error("No image to return.")
    var content: Array = [{ "type": "image", "data": Marshalls.raw_to_base64(img.save_png_to_buffer()), "mimeType": "image/png" }]
    if caption != "":
        content.append({ "type": "text", "text": caption })
    return { "content": content }

## True when `value` already is a result (or an input-required / protocol-error marker).
static func is_result(value: Variant) -> bool:
    if not (value is Dictionary):
        return false
    for key in RESULT_KEYS:
        if value.has(key):
            return true
    return false

## Turns whatever a method returned into a result:
## results pass through; null -> "Done."; String -> text; Image/Texture2D -> image;
## anything else -> JSON text, or structuredContent when `structured_output` is true.
static func from_value(value: Variant, structured_output: bool = false) -> Dictionary:
    if is_result(value):
        return value
    if value == null:
        return text("Done.")
    if value is String or value is StringName:
        return text(String(value))
    if value is Image or value is Texture2D:
        return image(value)
    if structured_output:
        var data = MCPVariant.to_json(value)
        return { "structuredContent": data if data is Dictionary else { "value": data } }
    return json(value)
