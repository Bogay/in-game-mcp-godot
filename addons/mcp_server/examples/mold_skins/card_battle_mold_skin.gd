extends RefCounted

# Mold visuals for card_battle_demo. Loaded only through mold_skins.gd when
# MoldGodot is installed; see that file for the rules.

const CARD_SIZE = Vector2(112, 140)
const FIGURE_SIZE = Vector2(220, 170)

var figure_layer: MoldUiLayer
var figure_handles: Array = []
var shown_key: String = ""

func setup(demo: Node) -> void:
    # Draw the enemy inside the existing figure rect; the plain block and letter step aside.
    var figure: ColorRect = demo.enemy_figure
    figure.color = Color(0, 0, 0, 0)
    figure.custom_minimum_size = FIGURE_SIZE
    demo.enemy_letter.visible = false
    figure_layer = _make_layer(figure)

func _make_layer(parent: Control) -> MoldUiLayer:
    var layer = MoldUiLayer.new()
    layer.set_anchors_preset(Control.PRESET_FULL_RECT)
    layer.show_behind_parent = true
    parent.add_child(layer)
    return layer

# --- Enemy figure ---
func update_enemy(enemy: Dictionary, phase: String, intent: Dictionary) -> void:
    # Rebuild only when the enemy or phase changes; HP and intent text stay in labels.
    var key = "%s|%s|%s" % [enemy.get("name", ""), phase, intent.get("type", "")]
    if key == shown_key:
        return
    shown_key = key
    for handle in figure_handles:
        handle.release()
    figure_handles.clear()
    var dim = phase != "player_turn"
    var base = Color(enemy.get("color", "#888888"))
    if dim:
        base = base.darkened(0.55)
    var center = FIGURE_SIZE * Vector2(0.42, 0.5)
    match enemy.get("name", ""):
        "Moth Swarm":
            _draw_moths(center, base)
        "Ash Golem":
            _draw_golem(center, base)
        _:
            _draw_warden(center, base)
    if not dim and not intent.is_empty():
        _draw_intent(Vector2(FIGURE_SIZE.x - 26, 30), intent["type"])

func _add(shape: MoldShape, style: MoldStyle, position: Vector2, order := 0) -> MoldUiHandle:
    var handle = figure_layer.create(shape, style, order)
    handle.set_position(position)
    figure_handles.append(handle)
    return handle

func _draw_moths(center: Vector2, base: Color) -> void:
    # A lantern glow with three moths circling it.
    _add(MoldShape.disc(46), MoldStyle.dual_radial(Color(1.0, 0.85, 0.5, 0.35), Color(1.0, 0.85, 0.5, 0.0), MoldStyle.BlendMode.TRANSPARENT), center, -1)
    for spot in [Vector2(-48, -26), Vector2(44, -34), Vector2(6, 40)]:
        var at = center + spot
        for side in [-1, 1]:
            _add(MoldShape.ellipse(Vector2(30, 20)), MoldStyle.dual_directional(base.lightened(0.3), base.darkened(0.2), Vector3.UP, MoldStyle.GradientSpace.OBJECT), at + Vector2(13 * side, -5))
            _add(MoldShape.ellipse(Vector2(20, 14)), MoldStyle.opaque(base.darkened(0.15)), at + Vector2(10 * side, 9))
        _add(MoldShape.rectangle(Vector2(7, 24), 1.0), MoldStyle.opaque(base.darkened(0.6)), at, 1)

func _draw_golem(center: Vector2, base: Color) -> void:
    # Stacked rounded blocks with ember cracks.
    _add(MoldShape.rectangle(Vector2(110, 84), 0.3), MoldStyle.dual_directional(base.lightened(0.15), base.darkened(0.35), Vector3.UP, MoldStyle.GradientSpace.OBJECT), center + Vector2(0, 22))
    _add(MoldShape.rectangle(Vector2(64, 46), 0.35), MoldStyle.dual_directional(base.lightened(0.2), base.darkened(0.25), Vector3.UP, MoldStyle.GradientSpace.OBJECT), center + Vector2(0, -44))
    for side in [-1, 1]:
        _add(MoldShape.rectangle(Vector2(26, 64), 0.5), MoldStyle.opaque(base.darkened(0.3)), center + Vector2(70 * side, 26))
        _add(MoldShape.disc(5), MoldStyle.opaque(Color(1.0, 0.55, 0.2)), center + Vector2(13 * side, -46), 1)
    var ember = MoldStyle.opaque(Color(1.0, 0.45, 0.15))
    _add(MoldShape.line_2d(Vector3(-24, 6, 0), Vector3(-6, 30, 0), 3), ember, center, 1)
    _add(MoldShape.line_2d(Vector3(-6, 30, 0), Vector3(14, 22, 0), 3), ember, center, 1)

func _draw_warden(center: Vector2, base: Color) -> void:
    # A hexagonal sentinel with a dashed orbit and a single eye.
    _add(MoldShape.disc_rim(74, 3, 0.0, TAU, MoldDash.fixed_count(18, 0.45)), MoldStyle.opaque(base.lightened(0.25)), center, -1)
    _add(MoldShape.regular_polygon(6, 58, 0.15), MoldStyle.dual_radial(base.lightened(0.25), base.darkened(0.5)), center)
    _add(MoldShape.regular_polygon_rim(6, 44, 3, 0.15), MoldStyle.opaque(base.lightened(0.45)), center, 1)
    _add(MoldShape.ellipse(Vector2(46, 26)), MoldStyle.opaque(Color(0.95, 0.93, 0.85)), center, 2)
    _add(MoldShape.disc(9), MoldStyle.opaque(Color(0.12, 0.08, 0.2)), center, 3)

func _draw_intent(at: Vector2, intent_type: String) -> void:
    _add(MoldShape.disc(20), MoldStyle.opaque(Color(0.12, 0.1, 0.17)), at, 4)
    _add(MoldShape.disc_rim(20, 2), MoldStyle.opaque(Color(0.96, 0.77, 0.42)), at, 5)
    match intent_type:
        "attack":
            var steel = MoldStyle.opaque(Color(0.9, 0.9, 0.95))
            _add(MoldShape.line_2d(Vector3(-9, 9, 0), Vector3(7, -7, 0), 4), steel, at, 6)
            _add(MoldShape.line_2d(Vector3(-10, 2, 0), Vector3(-2, 10, 0), 3), MoldStyle.opaque(Color(0.96, 0.77, 0.42)), at, 6)
        "defend":
            _add(MoldShape.regular_polygon(5, 11, 0.2), MoldStyle.opaque(Color(0.55, 0.75, 0.95)), at, 6)
        _:
            # Mold's triangles point down by default; turn this one into an up arrow.
            _add(MoldShape.regular_polygon(3, 10, 0.1), MoldStyle.opaque(Color(0.88, 0.48, 0.48)), at + Vector2(0, -2), 6).set_rotation(PI)
            _add(MoldShape.rectangle(Vector2(5, 9)), MoldStyle.opaque(Color(0.88, 0.48, 0.48)), at + Vector2(0, 7), 6)

# --- Card faces ---
func decorate_card(btn: Button, card: Dictionary, playable: bool) -> void:
    # The Mold face replaces the button's panel; the button keeps text and input.
    for state in ["normal", "hover", "pressed", "disabled", "focus"]:
        btn.add_theme_stylebox_override(state, StyleBoxEmpty.new())
    var layer = _make_layer(btn)
    var center = CARD_SIZE * 0.5
    var tint = _card_tint(card)
    if not playable:
        tint = tint.darkened(0.5)
    var face = layer.create(MoldShape.rectangle(CARD_SIZE - Vector2(4, 4), 0.18), MoldStyle.dual_directional(tint.lightened(0.15), tint.darkened(0.45), Vector3.UP, MoldStyle.GradientSpace.OBJECT), 0)
    face.set_position(center)
    var rim_color = Color(0.96, 0.77, 0.42) if playable else Color(0.35, 0.32, 0.4)
    var rim = layer.create(MoldShape.rectangle_rim(CARD_SIZE - Vector2(4, 4), 2, 0.18), MoldStyle.opaque(rim_color), 1)
    rim.set_position(center)
    # One pip per energy point in the top-left corner.
    for i in card.get("cost", 0):
        var pip = layer.create(MoldShape.regular_polygon(4, 6, 0.2), MoldStyle.opaque(Color(0.96, 0.77, 0.42)), 2)
        pip.set_position(Vector2(14 + i * 13, 14))
    if playable:
        btn.mouse_entered.connect(func(): rim.set_style(MoldStyle.opaque(Color(1.0, 0.95, 0.75))))
        btn.mouse_exited.connect(func(): rim.set_style(MoldStyle.opaque(rim_color)))

func _card_tint(card: Dictionary) -> Color:
    if card.has("damage") or card.has("burn"):
        return Color(0.62, 0.27, 0.22)
    if card.has("shield"):
        return Color(0.25, 0.36, 0.58)
    return Color(0.26, 0.48, 0.34)
