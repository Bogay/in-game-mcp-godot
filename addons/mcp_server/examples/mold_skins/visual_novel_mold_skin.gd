extends RefCounted

# Mold visuals for visual_novel_demo. Loaded only through mold_skins.gd when
# MoldGodot is installed; see that file for the rules.

const PORTRAIT_SIZE = Vector2(160, 200)
const LAMP_AT = Vector2(118, 176) # Lamp room sits on the top tower stripe.

var backdrop: MoldUiLayer
var lamp_glow: MoldUiHandle
var lamp_core: MoldUiHandle
var bust_layer: MoldUiLayer
var bust_handles: Array = []
var shown_speaker: String = ""

func setup(demo: Control, box: PanelContainer) -> void:
    _build_backdrop(demo)
    # The portrait rect keeps its place in the layout; the bust is drawn inside it.
    demo.portrait.color = Color(0, 0, 0, 0)
    demo.portrait_letter.visible = false
    bust_layer = MoldUiLayer.new()
    bust_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
    demo.portrait.add_child(bust_layer)
    _skin_dialogue_box(box)

# --- Backdrop: night sea and the dark lighthouse ---
func _build_backdrop(demo: Control) -> void:
    backdrop = MoldUiLayer.new()
    backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
    demo.add_child(backdrop)
    demo.move_child(backdrop, 1) # Right above the flat background color.
    var sea_top = 330.0
    _add(MoldShape.rectangle(Vector2(764, 90)), MoldStyle.dual_directional(Color(0.05, 0.12, 0.2), Color(0.09, 0.2, 0.3), Vector3.UP, MoldStyle.GradientSpace.OBJECT), Vector2(406, sea_top + 45))
    for row in 4:
        for i in 7:
            var wave_at = Vector2(60 + i * 118 + (row % 2) * 59, sea_top + 12 + row * 20)
            _add(MoldShape.ellipse_rim(Vector2(44, 12), 2, PI * 0.5, PI), MoldStyle.opaque(Color(0.25, 0.42, 0.55, 0.9 - row * 0.15)), wave_at)
    # Cliff and tower.
    _add(MoldShape.ellipse(Vector2(220, 90)), MoldStyle.dual_directional(Color(0.16, 0.17, 0.2), Color(0.1, 0.11, 0.13), Vector3.UP, MoldStyle.GradientSpace.OBJECT), Vector2(118, sea_top + 30))
    var widths = [52.0, 46.0, 40.0, 34.0]
    for i in widths.size():
        var stripe = Color(0.85, 0.82, 0.76) if i % 2 == 0 else Color(0.62, 0.22, 0.2)
        _add(MoldShape.rectangle(Vector2(widths[i], 36), 0.05), MoldStyle.opaque(stripe), Vector2(118, sea_top - 4 - i * 36))
    _add(MoldShape.rectangle(Vector2(46, 8), 0.3), MoldStyle.opaque(Color(0.2, 0.2, 0.24)), Vector2(118, LAMP_AT.y + 20))
    _add(MoldShape.rectangle_rim(Vector2(30, 26), 3, 0.1), MoldStyle.opaque(Color(0.2, 0.2, 0.24)), LAMP_AT)
    # Mold's triangles point down by default; flip the roof.
    _add(MoldShape.regular_polygon(3, 22, 0.15), MoldStyle.opaque(Color(0.62, 0.22, 0.2)), Vector2(118, LAMP_AT.y - 22)).set_rotation(PI)
    lamp_glow = _add(MoldShape.disc(70), MoldStyle.dual_radial(Color(1.0, 0.85, 0.45, 0.5), Color(1.0, 0.85, 0.45, 0.0), MoldStyle.BlendMode.TRANSPARENT), LAMP_AT)
    lamp_core = _add(MoldShape.disc(9), MoldStyle.opaque(Color(0.25, 0.25, 0.3)), LAMP_AT)
    set_lamp_lit(false)

func _add(shape: MoldShape, style: MoldStyle, position: Vector2, order := 0) -> MoldUiHandle:
    var handle = backdrop.create(shape, style, order)
    handle.set_position(position)
    return handle

func set_lamp_lit(lit: bool) -> void:
    lamp_glow.set_visible(lit)
    lamp_core.set_style(MoldStyle.opaque(Color(1.0, 0.9, 0.6) if lit else Color(0.25, 0.25, 0.3)))

# --- Speaker bust ---
func show_speaker(speaker_id: String, speaker: Dictionary) -> void:
    if speaker_id == shown_speaker:
        return
    shown_speaker = speaker_id
    for handle in bust_handles:
        handle.release()
    bust_handles.clear()
    if speaker.get("name", "") == "":
        return
    var color = Color.html(speaker["color"])
    var mid = PORTRAIT_SIZE.x * 0.5
    _bust(MoldShape.disc(78), MoldStyle.dual_radial(Color(color, 0.28), Color(color, 0.0), MoldStyle.BlendMode.TRANSPARENT), Vector2(mid, 100))
    # Shoulders: the upper half of an ellipse resting on the portrait's bottom edge.
    _bust(MoldShape.ellipse(Vector2(150, 120), PI * 0.5, PI), MoldStyle.dual_directional(color, color.darkened(0.55), Vector3.UP, MoldStyle.GradientSpace.OBJECT), Vector2(mid, PORTRAIT_SIZE.y))
    _bust(MoldShape.disc(38), MoldStyle.dual_directional(color.lightened(0.35), color.darkened(0.1), Vector3.UP, MoldStyle.GradientSpace.OBJECT), Vector2(mid, 92))
    _bust(MoldShape.disc_rim(38, 3), MoldStyle.opaque(color.lightened(0.55)), Vector2(mid, 92))
    for side in [-1, 1]:
        _bust(MoldShape.disc(4), MoldStyle.opaque(Color(0.07, 0.1, 0.16)), Vector2(mid + 13 * side, 92))

func _bust(shape: MoldShape, style: MoldStyle, position: Vector2) -> void:
    var handle = bust_layer.create(shape, style, bust_handles.size())
    handle.set_position(position)
    bust_handles.append(handle)

# --- Dialogue box ---
func _skin_dialogue_box(box: PanelContainer) -> void:
    # Keep the content margins, drop the flat panel, and draw a Mold panel behind the text.
    const MARGIN = 16
    var empty = StyleBoxEmpty.new()
    empty.set_content_margin_all(MARGIN)
    box.add_theme_stylebox_override("panel", empty)
    # PanelContainer fits children to its content area, so a plain Control holds
    # the panel and pushes it back out over the margins.
    var frame = Control.new()
    frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
    box.add_child(frame)
    box.move_child(frame, 0)
    var panel = MoldPrimitiveControl.new()
    panel.set_shape(MoldShape.rectangle(Vector2(100, 100), 0.08))
    panel.sizing = MoldPrimitiveControl.Sizing.RECT
    panel.set_style(MoldStyle.dual_directional(Color(0.06, 0.09, 0.15, 0.94), Color(0.02, 0.03, 0.06, 0.94), Vector3.UP, MoldStyle.GradientSpace.OBJECT, MoldStyle.BlendMode.TRANSPARENT))
    var rim = MoldPrimitiveControl.new()
    rim.set_shape(MoldShape.rectangle_rim(Vector2(100, 100), 1.5, 0.08))
    rim.sizing = MoldPrimitiveControl.Sizing.RECT
    rim.set_style(MoldStyle.opaque(Color(0.95, 0.76, 0.31, 0.55)))
    for control in [panel, rim]:
        control.set_anchors_preset(Control.PRESET_FULL_RECT)
        control.set_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, -MARGIN)
        frame.add_child(control)
