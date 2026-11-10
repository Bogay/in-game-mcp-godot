extends RefCounted

# Mold visuals for card_battle_demo. Loaded only through mold_skins.gd when
# MoldGodot is installed; see that file for the rules.

const CARD_SIZE = Vector2(112, 140)
const FIGURE_SIZE = Vector2(220, 170)

var figure: ColorRect
var figure_layer: MoldUiLayer
var shown_key: String = ""
var shown_enemy: String = ""
var shown_hp: int = 0

func setup(demo: Node) -> void:
    # Draw the enemy inside the existing figure rect; the plain block and letter step aside.
    figure = demo.enemy_figure
    figure.color = Color(0, 0, 0, 0)
    figure.custom_minimum_size = FIGURE_SIZE
    demo.enemy_letter.visible = false

func _make_layer(parent: Control) -> MoldUiLayer:
    var layer = MoldUiLayer.new()
    layer.set_anchors_preset(Control.PRESET_FULL_RECT)
    layer.show_behind_parent = true
    parent.add_child(layer)
    return layer

# --- Motion ---
# Calls `step(t)` every frame, with t going from 0 to 1 once per `period`
# seconds, forever. The tween belongs to `owner`, so it stops when owner is freed.
func _loop(owner: Node, period: float, step: Callable) -> void:
    owner.create_tween().set_loops().tween_method(step, 0.0, 1.0, period)

func _wave(t: float, phase := 0.0) -> float:
    return sin((t + phase) * TAU)

# A sub-layer that moves its shapes as one piece.
func _group(at: Vector2) -> MoldUiLayer:
    var group = MoldUiLayer.new()
    group.position = at
    figure_layer.add_child(group)
    return group

# --- Enemy figure ---
func update_enemy(enemy: Dictionary, phase: String, intent: Dictionary) -> void:
    # Rebuild only when the enemy or phase changes; HP and intent text stay in labels.
    var key = "%s|%s|%s" % [enemy.get("name", ""), phase, intent.get("type", "")]
    if key != shown_key:
        shown_key = key
        _rebuild_enemy(enemy, phase, intent)
    # Recoil when the same enemy loses HP.
    var hp = int(enemy.get("hp", 0))
    if enemy.get("name", "") == shown_enemy and hp < shown_hp:
        _play_hit()
    shown_enemy = enemy.get("name", "")
    shown_hp = hp

func _rebuild_enemy(enemy: Dictionary, phase: String, intent: Dictionary) -> void:
    # A new layer per figure: freeing the old one also stops its looping tweens.
    if figure_layer:
        figure_layer.queue_free()
    figure_layer = _make_layer(figure)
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

func _play_hit() -> void:
    figure_layer.create_tween().tween_property(figure_layer, "modulate", Color.WHITE, 0.35).from(Color(1.8, 0.7, 0.7))
    var shake = figure_layer.create_tween()
    for offset in [-9.0, 7.0, -4.0, 0.0]:
        shake.tween_property(figure_layer, "position:x", offset, 0.06)

func _add(shape: MoldShape, style: MoldStyle, position: Vector2, order := 0, layer: MoldUiLayer = null) -> MoldUiHandle:
    var handle = (layer if layer else figure_layer).create(shape, style, order)
    handle.set_position(position)
    return handle

func _draw_moths(center: Vector2, base: Color) -> void:
    # A pulsing lantern glow with three moths circling it.
    var glow = _add(MoldShape.disc(46), MoldStyle.dual_radial(Color(1.0, 0.85, 0.5, 0.35), Color(1.0, 0.85, 0.5, 0.0), MoldStyle.BlendMode.TRANSPARENT), center, -1).control
    _loop(glow, 2.2, func(t): glow.scale = Vector2.ONE * (1.0 + 0.12 * _wave(t)))
    var spots = [Vector2(-48, -26), Vector2(44, -34), Vector2(6, 40)]
    for m in spots.size():
        var moth = _group(center + spots[m])
        var wings = [] # [control, resting position]
        for side in [-1, 1]:
            for part in [[MoldShape.ellipse(Vector2(30, 20)), MoldStyle.dual_directional(base.lightened(0.3), base.darkened(0.2), Vector3.UP, MoldStyle.GradientSpace.OBJECT), Vector2(13 * side, -5)],
                    [MoldShape.ellipse(Vector2(20, 14)), MoldStyle.opaque(base.darkened(0.15)), Vector2(10 * side, 9)]]:
                wings.append([_add(part[0], part[1], part[2], 0, moth).control, part[2]])
        _add(MoldShape.rectangle(Vector2(7, 24), 1.0), MoldStyle.opaque(base.darkened(0.6)), Vector2.ZERO, 1, moth)
        # Flap: squeeze each wing in toward the body.
        var flap = func(t: float):
            var open = 0.6 + 0.4 * absf(_wave(t))
            for wing in wings:
                wing[0].scale.x = open
                wing[0].position.x = wing[1].x * open
        _loop(moth, 0.32 + m * 0.04, flap)
        # Circle the lantern, drifting in and out.
        var start: Vector2 = spots[m]
        var circle = func(t: float):
            var reach = 1.0 + 0.15 * _wave(t * 2.0, m * 0.3)
            moth.position = center + start.rotated(t * TAU) * reach + Vector2(0, 5 * _wave(t * 3.0))
        _loop(moth, 9.0, circle)

func _draw_golem(center: Vector2, base: Color) -> void:
    # Stacked rounded blocks with ember cracks. It breathes slowly and the embers smoulder.
    var body = _group(center)
    var head = _group(center)
    _add(MoldShape.rectangle(Vector2(110, 84), 0.3), MoldStyle.dual_directional(base.lightened(0.15), base.darkened(0.35), Vector3.UP, MoldStyle.GradientSpace.OBJECT), Vector2(0, 22), 0, body)
    _add(MoldShape.rectangle(Vector2(64, 46), 0.35), MoldStyle.dual_directional(base.lightened(0.2), base.darkened(0.25), Vector3.UP, MoldStyle.GradientSpace.OBJECT), Vector2(0, -44), 0, head)
    var embers = []
    for side in [-1, 1]:
        var arm = _add(MoldShape.rectangle(Vector2(26, 64), 0.5), MoldStyle.opaque(base.darkened(0.3)), Vector2(70 * side, 26), 0, body).control
        _loop(arm, 2.8, func(t): arm.rotation = 0.06 * side * _wave(t))
        embers.append(_add(MoldShape.disc(5), MoldStyle.opaque(Color(1.0, 0.55, 0.2)), Vector2(13 * side, -46), 1, head).control)
    var ember = MoldStyle.opaque(Color(1.0, 0.45, 0.15))
    embers.append(_add(MoldShape.line_2d(Vector3(-24, 6, 0), Vector3(-6, 30, 0), 3), ember, Vector2.ZERO, 1, body).control)
    embers.append(_add(MoldShape.line_2d(Vector3(-6, 30, 0), Vector3(14, 22, 0), 3), ember, Vector2.ZERO, 1, body).control)
    var breathe = func(t: float):
        body.position.y = center.y + 2.0 * _wave(t)
        head.position.y = center.y + 3.5 * _wave(t, -0.08)
        for glow in embers:
            glow.modulate = Color.WHITE.lerp(Color(1.6, 1.3, 1.0), 0.5 + 0.5 * _wave(t * 2.0))
    _loop(body, 2.8, breathe)

func _draw_warden(center: Vector2, base: Color) -> void:
    # A hovering hexagonal sentinel with a turning dashed orbit and a roving eye.
    var orbit = _add(MoldShape.disc_rim(74, 3, 0.0, TAU, MoldDash.fixed_count(18, 0.45)), MoldStyle.opaque(base.lightened(0.25)), center, -1).control
    _loop(orbit, 14.0, func(t): orbit.rotation = t * TAU)
    var body = _group(center)
    _add(MoldShape.regular_polygon(6, 58, 0.15), MoldStyle.dual_radial(base.lightened(0.25), base.darkened(0.5)), Vector2.ZERO, 0, body)
    var rim = _add(MoldShape.regular_polygon_rim(6, 44, 3, 0.15), MoldStyle.opaque(base.lightened(0.45)), Vector2.ZERO, 1, body).control
    _add(MoldShape.ellipse(Vector2(46, 26)), MoldStyle.opaque(Color(0.95, 0.93, 0.85)), Vector2.ZERO, 2, body)
    var pupil = _add(MoldShape.disc(9), MoldStyle.opaque(Color(0.12, 0.08, 0.2)), Vector2.ZERO, 3, body).control
    var hover = func(t: float):
        body.position.y = center.y + 4.0 * _wave(t)
        rim.modulate.a = 0.7 + 0.3 * _wave(t, 0.25)
    _loop(body, 3.4, hover)
    # Look left, hold, look right, hold.
    _loop(pupil, 5.0, func(t): pupil.position.x = 10.0 * clampf(_wave(t) * 2.0, -1.0, 1.0))

func _draw_intent(at: Vector2, intent_type: String) -> void:
    # The badge pulses so the next move catches the eye.
    var badge = _group(at)
    _loop(badge, 1.4, func(t): badge.scale = Vector2.ONE * (1.0 + 0.08 * _wave(t)))
    _add(MoldShape.disc(20), MoldStyle.opaque(Color(0.12, 0.1, 0.17)), Vector2.ZERO, 4, badge)
    _add(MoldShape.disc_rim(20, 2), MoldStyle.opaque(Color(0.96, 0.77, 0.42)), Vector2.ZERO, 5, badge)
    match intent_type:
        "attack":
            var steel = MoldStyle.opaque(Color(0.9, 0.9, 0.95))
            _add(MoldShape.line_2d(Vector3(-9, 9, 0), Vector3(7, -7, 0), 4), steel, Vector2.ZERO, 6, badge)
            _add(MoldShape.line_2d(Vector3(-10, 2, 0), Vector3(-2, 10, 0), 3), MoldStyle.opaque(Color(0.96, 0.77, 0.42)), Vector2.ZERO, 6, badge)
        "defend":
            _add(MoldShape.regular_polygon(5, 11, 0.2), MoldStyle.opaque(Color(0.55, 0.75, 0.95)), Vector2.ZERO, 6, badge)
        _:
            # Mold's triangles point down by default; turn this one into an up arrow.
            _add(MoldShape.regular_polygon(3, 10, 0.1), MoldStyle.opaque(Color(0.88, 0.48, 0.48)), Vector2(0, -2), 6, badge).set_rotation(PI)
            _add(MoldShape.rectangle(Vector2(5, 9)), MoldStyle.opaque(Color(0.88, 0.48, 0.48)), Vector2(0, 7), 6, badge)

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
        # Playable cards shimmer; hovering brightens the rim and lifts the face.
        var glint = rim.control
        _loop(glint, 2.0, func(t): glint.modulate.a = 0.7 + 0.3 * _wave(t))
        layer.pivot_offset = center
        btn.mouse_entered.connect(func():
            rim.set_style(MoldStyle.opaque(Color(1.0, 0.95, 0.75)))
            _ease_card(layer, -3.0, 1.04))
        btn.mouse_exited.connect(func():
            rim.set_style(MoldStyle.opaque(rim_color))
            _ease_card(layer, 0.0, 1.0))

func _ease_card(layer: Control, lift: float, size: float) -> void:
    var tween = layer.create_tween().set_parallel().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(layer, "position:y", lift, 0.15)
    tween.tween_property(layer, "scale", Vector2.ONE * size, 0.15)

func _card_tint(card: Dictionary) -> Color:
    if card.has("damage") or card.has("burn"):
        return Color(0.62, 0.27, 0.22)
    if card.has("shield"):
        return Color(0.25, 0.36, 0.58)
    return Color(0.26, 0.48, 0.34)
