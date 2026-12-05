extends CanvasLayer

## In-game overlay showing recent MCP tool calls with status colours.
## Enabled via MCPServer.show_activity_overlay, MCP_ACTIVITY_OVERLAY=1 or --mcp-activity-overlay.
## Ignores mouse input and is not created in headless runs.

const MAX_ROWS := 12

const STATUS_COLORS := {
    "ok": Color(0.43, 0.91, 0.72),
    "error": Color(0.99, 0.65, 0.65),
    "timeout": Color(0.99, 0.83, 0.30),
    "input_required": Color(0.49, 0.83, 0.99),
    "protocol_error": Color(0.98, 0.44, 0.52),
}

var _rows: VBoxContainer
var _header: Label
var _server: Node

func _ready() -> void:
    layer = 100
    process_mode = Node.PROCESS_MODE_ALWAYS
    _build_ui()

func attach(server: Node) -> void:
    _server = server
    if _rows == null:
        _build_ui()
    if server.has_signal("tool_call_finished") and not server.tool_call_finished.is_connected(_on_call_finished):
        server.tool_call_finished.connect(_on_call_finished)
    if server.has_method("get_call_history"):
        var history: Array = server.get_call_history()
        var start := maxi(0, history.size() - MAX_ROWS)
        for i in range(start, history.size()):
            _add_entry(history[i])
    _refresh_header()

func _build_ui() -> void:
    if _rows != null:
        return
    var anchor := Control.new()
    anchor.set_anchors_preset(Control.PRESET_FULL_RECT)
    anchor.mouse_filter = Control.MOUSE_FILTER_IGNORE
    add_child(anchor)

    var panel := PanelContainer.new()
    panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
    panel.anchor_left = 1.0
    panel.anchor_right = 1.0
    panel.anchor_top = 0.0
    panel.anchor_bottom = 0.0
    panel.offset_left = -380.0
    panel.offset_right = -12.0
    panel.offset_top = 12.0
    panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN

    var style := StyleBoxFlat.new()
    style.bg_color = Color(0.08, 0.09, 0.12, 0.82)
    style.border_color = Color(0.28, 0.32, 0.40, 0.7)
    style.set_border_width_all(1)
    style.set_corner_radius_all(6)
    style.content_margin_left = 10
    style.content_margin_right = 10
    style.content_margin_top = 8
    style.content_margin_bottom = 8
    panel.add_theme_stylebox_override("panel", style)
    anchor.add_child(panel)

    var root_box := VBoxContainer.new()
    root_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
    root_box.add_theme_constant_override("separation", 4)
    panel.add_child(root_box)

    _header = Label.new()
    _header.text = "MCP Activity"
    _header.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _header.add_theme_font_size_override("font_size", 13)
    _header.add_theme_color_override("font_color", Color(0.85, 0.89, 0.96))
    root_box.add_child(_header)

    _rows = VBoxContainer.new()
    _rows.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _rows.add_theme_constant_override("separation", 2)
    root_box.add_child(_rows)

func _refresh_header() -> void:
    if _header == null:
        return
    var ro: bool = _server != null and "read_only_mode" in _server and _server.read_only_mode
    _header.text = "MCP Activity [READ-ONLY]" if ro else "MCP Activity"

func _on_call_finished(entry: Dictionary) -> void:
    _refresh_header()
    _add_entry(entry)

func _add_entry(entry: Dictionary) -> void:
    if _rows == null:
        return
    var status := str(entry.get("status", "ok"))
    var label := Label.new()
    label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    label.add_theme_font_size_override("font_size", 11)
    label.add_theme_color_override("font_color", STATUS_COLORS.get(status, Color.WHITE))
    label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
    var tool_name := str(entry.get("tool", "?"))
    var ms := int(entry.get("duration_ms", 0))
    var preview := str(entry.get("result", ""))
    label.text = "[%s] %s (%dms) %s" % [status, tool_name, ms, preview]
    _rows.add_child(label)
    _rows.move_child(label, 0)
    while _rows.get_child_count() > MAX_ROWS:
        var oldest := _rows.get_child(_rows.get_child_count() - 1)
        _rows.remove_child(oldest)
        oldest.queue_free()
