extends RefCounted

# Mold visuals for card_battle_demo. Loaded only through mold_skins.gd when
# MoldGodot is installed; see that file for the rules.
#
# Static pieces (enemy figure, card faces) are redrawn from state through
# update_enemy() and decorate_card(). Effects follow the demo's game-event
# signals and play in order on a short timeline, so an enemy turn reads as
# burn, then attack, then a new hand, although the rules resolve at once.

const CARD_SIZE = Vector2(112, 140)
const FIGURE_SIZE = Vector2(220, 170)
const FIGURE_CENTER = FIGURE_SIZE * Vector2(0.42, 0.5)
const MAX_BACKLOG = 2.0 # Seconds. A fast agent must not leave a long replay behind.

const GOLD = Color(0.96, 0.77, 0.42)
const SHIELD_BLUE = Color(0.55, 0.75, 0.95)
const HURT_RED = Color(0.95, 0.42, 0.38)
const HEAL_GREEN = Color(0.56, 0.82, 0.62)
const BURN_ORANGE = Color(1.0, 0.6, 0.25)
const INK = Color(0.05, 0.04, 0.08)

# Characters rise into place one after another: [rise]text[/rise].
class RiseFx extends RichTextEffect:
    var bbcode = "rise"

    func _process_custom_fx(fx: CharFXTransform) -> bool:
        var t = clampf((fx.elapsed_time - fx.relative_index * 0.035) / 0.3, 0.0, 1.0)
        fx.offset = Vector2(0, (1.0 - ease(t, 0.3)) * 18.0)
        fx.color.a *= t
        return true

var demo: Control
var figure: ColorRect
var figure_layer: MoldUiLayer
var status_layer: MoldUiLayer # Burn embers and shield aura, kept across figure rebuilds.
var burn_fx: Array = []
var shield_fx: Array = []
var overlay: Control # Above everything: flying cards, numbers, flashes and titles.
var bar_fill: Control
var bar_ghost: Control
var bar_tweens: Array = []
var shown_key: String = ""
var shown_fight: Dictionary = {}
var busy_until: float = 0.0
var deal_pending: bool = false
var flip_pending: bool = false
var entrance_pending: bool = false
var float_count: int = 0
var rng := RandomNumberGenerator.new() # Visual randomness only; the game keeps its own.

func setup(game: Control) -> void:
    demo = game
    # Draw the enemy inside the existing figure rect; the plain block and letter step aside.
    figure = demo.enemy_figure
    figure.color = Color(0, 0, 0, 0)
    figure.custom_minimum_size = FIGURE_SIZE
    demo.enemy_letter.visible = false
    status_layer = MoldUiLayer.new()
    status_layer.set_anchors_preset(Control.PRESET_FULL_RECT)
    figure.add_child(status_layer)
    _skin_hp_bar(demo.enemy_hp_bar)
    overlay = Control.new()
    overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
    overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
    demo.add_child(overlay)
    demo.card_played.connect(_on_card_played)
    demo.damage_dealt.connect(_on_damage_dealt)
    demo.shield_gained.connect(_on_shield_gained)
    demo.healed.connect(_on_healed)
    demo.enemy_acted.connect(_on_enemy_acted)
    demo.fight_started.connect(_on_fight_started)
    demo.turn_started.connect(_on_turn_started)
    demo.fight_ended.connect(_on_fight_ended)

func _make_layer(parent: Control) -> MoldUiLayer:
    var layer = MoldUiLayer.new()
    layer.set_anchors_preset(Control.PRESET_FULL_RECT)
    layer.show_behind_parent = true
    parent.add_child(layer)
    return layer

# A Mold shape stretched over its own full-rect control inside `parent`.
func _fit_part(parent: Control, shape: MoldShape, style: MoldStyle) -> MoldPrimitiveControl:
    var part = MoldPrimitiveControl.new()
    part.set_shape(shape)
    part.sizing = MoldPrimitiveControl.Sizing.RECT # After set_shape, which picks AUTHORED.
    part.set_style(style)
    part.set_anchors_preset(Control.PRESET_FULL_RECT)
    parent.add_child(part)
    return part

# --- Motion ---
# Calls `step(t)` every frame, with t going from 0 to 1 once per `period`
# seconds, forever. The tween belongs to `owner`, so it stops when owner is freed.
func _loop(owner: Node, period: float, step: Callable) -> void:
    owner.create_tween().set_loops().tween_method(step, 0.0, 1.0, period)

func _wave(t: float, phase := 0.0) -> float:
    return sin((t + phase) * TAU)

# Sets `flag` now and clears it after the demo's deferred redraw has run.
# Events fire before the redraw is queued, so the clear waits one more step.
func _flag_next_redraw(flag: String) -> void:
    set(flag, true)
    (func(): (func(): set(flag, false)).call_deferred()).call_deferred()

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
    var fighting = phase == "player_turn"
    _set_burning(fighting and enemy.get("burn", 0) > 0)
    _set_shielded(fighting and enemy.get("shield", 0) > 0)
    # A new fight fills its bar once the enemy has entered; after that, hits move it.
    if not is_same(enemy, shown_fight):
        shown_fight = enemy
        var full = float(enemy["hp"]) / enemy["max_hp"]
        _set_bar(0.0, false)
        _queue(0.0, func(): _set_bar(full))

func _rebuild_enemy(enemy: Dictionary, phase: String, intent: Dictionary) -> void:
    # A new layer per figure: freeing the old one also stops its looping tweens.
    if figure_layer:
        figure_layer.queue_free()
    figure_layer = _make_layer(figure)
    figure_layer.pivot_offset = FIGURE_CENTER
    if entrance_pending:
        figure_layer.modulate.a = 0.0
    var dim = phase != "player_turn"
    var base = Color(enemy.get("color", "#888888"))
    if dim:
        base = base.darkened(0.55)
    match enemy.get("name", ""):
        "Moth Swarm":
            _draw_moths(FIGURE_CENTER, base)
        "Ash Golem":
            _draw_golem(FIGURE_CENTER, base)
        _:
            _draw_warden(FIGURE_CENTER, base)
    if not dim and not intent.is_empty():
        _draw_intent(Vector2(FIGURE_SIZE.x - 26, 30), intent["type"])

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
    _add(MoldShape.disc_rim(20, 2), MoldStyle.opaque(GOLD), Vector2.ZERO, 5, badge)
    match intent_type:
        "attack":
            var steel = MoldStyle.opaque(Color(0.9, 0.9, 0.95))
            _add(MoldShape.line_2d(Vector3(-9, 9, 0), Vector3(7, -7, 0), 4), steel, Vector2.ZERO, 6, badge)
            _add(MoldShape.line_2d(Vector3(-10, 2, 0), Vector3(-2, 10, 0), 3), MoldStyle.opaque(GOLD), Vector2.ZERO, 6, badge)
        "defend":
            _add(MoldShape.regular_polygon(5, 11, 0.2), MoldStyle.opaque(SHIELD_BLUE), Vector2.ZERO, 6, badge)
        _:
            # Mold's triangles point down by default; turn this one into an up arrow.
            _add(MoldShape.regular_polygon(3, 10, 0.1), MoldStyle.opaque(Color(0.88, 0.48, 0.48)), Vector2(0, -2), 6, badge).set_rotation(PI)
            _add(MoldShape.rectangle(Vector2(5, 9)), MoldStyle.opaque(Color(0.88, 0.48, 0.48)), Vector2(0, 7), 6, badge)

# --- Enemy status auras ---
func _set_burning(on: bool) -> void:
    if on != burn_fx.is_empty():
        return
    for handle in burn_fx:
        handle.release()
    burn_fx.clear()
    if not on:
        return
    # Embers drift up through the figure while burn lasts.
    for i in 9:
        var ember = status_layer.create(MoldShape.disc(rng.randf_range(1.5, 3.2)), MoldStyle.opaque(BURN_ORANGE.lightened(rng.randf() * 0.35)))
        var spark = ember.control
        var x = rng.randf_range(-60.0, 60.0)
        var sway = rng.randf_range(4.0, 10.0)
        var offset = rng.randf()
        var rise = func(t: float):
            var s = fposmod(t + offset, 1.0)
            spark.position = FIGURE_CENTER + Vector2(x + sway * sin(s * TAU * 2.0), 55.0 - s * 120.0)
            spark.modulate.a = sin(s * PI)
        _loop(spark, rng.randf_range(1.3, 2.1), rise)
        burn_fx.append(ember)

func _set_shielded(on: bool) -> void:
    if on != shield_fx.is_empty():
        return
    for handle in shield_fx:
        handle.release()
    shield_fx.clear()
    if not on:
        return
    # A slow-turning hex ward around the enemy.
    for ring in [[86.0, 2.5, 0.55], [92.0, 1.0, 0.3]]:
        var ward = status_layer.create(MoldShape.regular_polygon_rim(6, ring[0], ring[1], 0.12), MoldStyle.transparent(Color(SHIELD_BLUE, ring[2])))
        ward.set_position(FIGURE_CENTER)
        var aura = ward.control
        var turn = 1.0 if ring[0] < 90.0 else -1.0
        _loop(aura, 9.0, func(t): aura.rotation = turn * t * TAU / 6.0)
        shield_fx.append(ward)

# --- Card faces ---
func decorate_card(btn: Button, card: Dictionary, playable: bool) -> void:
    # The Mold face replaces the button's panel; the button keeps text and input.
    for state in ["normal", "hover", "pressed", "disabled", "focus"]:
        btn.add_theme_stylebox_override(state, StyleBoxEmpty.new())
    var layer = _make_layer(btn)
    var center = CARD_SIZE * 0.5
    layer.pivot_offset = center
    var rim_color = GOLD if playable else Color(0.35, 0.32, 0.4)
    var rim = _draw_card_face(layer, card, playable)
    # A new hand is dealt in, and reward cards flip over, one after another.
    if deal_pending or flip_pending:
        btn.modulate.a = 0.0
        btn.mouse_filter = Control.MOUSE_FILTER_IGNORE
        # Weak: the hand may be rebuilt (and this button freed) before its turn comes.
        _queue(0.08 if deal_pending else 0.16, _deal_card.bind(weakref(btn), weakref(layer), flip_pending))
    if playable:
        # Playable cards shimmer; hovering brightens the rim and lifts the face.
        var glint = rim.control
        _loop(glint, 2.0, func(t): glint.modulate.a = 0.7 + 0.3 * _wave(t))
        btn.mouse_entered.connect(func():
            rim.set_style(MoldStyle.opaque(Color(1.0, 0.95, 0.75)))
            _ease_card(layer, -3.0, 1.04))
        btn.mouse_exited.connect(func():
            rim.set_style(MoldStyle.opaque(rim_color))
            _ease_card(layer, 0.0, 1.0))

func _deal_card(btn_ref: WeakRef, layer_ref: WeakRef, flip: bool) -> void:
    var btn = btn_ref.get_ref()
    var layer = layer_ref.get_ref()
    if btn == null or layer == null:
        return
    btn.mouse_filter = Control.MOUSE_FILTER_STOP
    var tween = btn.create_tween().set_parallel().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(btn, "modulate:a", 1.0, 0.2)
    if flip:
        tween.tween_property(layer, "scale:x", 1.0, 0.35).from(0.0)
        _sparks(_point_of(btn), GOLD, 8, 120.0, 60.0, 0.5, 2.0)
    else:
        tween.tween_property(layer, "position:y", 0.0, 0.3).from(28.0)

# Draws a card face at the layer's origin and returns the rim handle.
func _draw_card_face(layer: MoldUiLayer, card: Dictionary, playable: bool) -> MoldUiHandle:
    var center = CARD_SIZE * 0.5
    var tint = _card_tint(card)
    if not playable:
        tint = tint.darkened(0.5)
    var face = layer.create(MoldShape.rectangle(CARD_SIZE - Vector2(4, 4), 0.18), MoldStyle.dual_directional(tint.lightened(0.15), tint.darkened(0.45), Vector3.UP, MoldStyle.GradientSpace.OBJECT), 0)
    face.set_position(center)
    var rim = layer.create(MoldShape.rectangle_rim(CARD_SIZE - Vector2(4, 4), 2, 0.18), MoldStyle.opaque(GOLD if playable else Color(0.35, 0.32, 0.4)), 1)
    rim.set_position(center)
    # One pip per energy point in the top-left corner.
    for i in card.get("cost", 0):
        var pip = layer.create(MoldShape.regular_polygon(4, 6, 0.2), MoldStyle.opaque(GOLD), 2)
        pip.set_position(Vector2(14 + i * 13, 14))
    return rim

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

# --- Enemy HP bar ---
func _skin_hp_bar(bar: ProgressBar) -> void:
    # The bar keeps its value for layout and tests; Mold pills draw it instead.
    for part in ["background", "fill"]:
        bar.add_theme_stylebox_override(part, StyleBoxEmpty.new())
    bar.custom_minimum_size.y = 16
    _fit_part(bar, MoldShape.rectangle(Vector2(100, 100), 1.0), MoldStyle.opaque(Color(0.16, 0.12, 0.2)))
    # The ghost trails behind the fill, so each hit leaves a short pale wake.
    bar_ghost = _fit_part(bar, MoldShape.rectangle(Vector2(100, 100), 1.0), MoldStyle.opaque(Color(1.0, 0.88, 0.7)))
    bar_fill = _fit_part(bar, MoldShape.rectangle(Vector2(100, 100), 1.0), MoldStyle.dual_directional(Color(0.97, 0.56, 0.5), Color(0.7, 0.24, 0.26), Vector3.UP, MoldStyle.GradientSpace.OBJECT))
    _fit_part(bar, MoldShape.rectangle_rim(Vector2(100, 100), 1.5, 1.0), MoldStyle.opaque(INK))

func _set_bar(ratio: float, animate := true) -> void:
    for tween in bar_tweens:
        tween.kill()
    bar_tweens.clear()
    if not animate:
        bar_fill.anchor_right = ratio
        bar_ghost.anchor_right = ratio
        return
    # Filling up (a new fight) sweeps both together; damage leaves the ghost behind.
    var dropping = ratio < bar_fill.anchor_right
    var fill = bar_fill.create_tween().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
    fill.tween_property(bar_fill, "anchor_right", ratio, 0.15 if dropping else 0.5)
    var ghost = bar_ghost.create_tween().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN_OUT)
    if dropping:
        ghost.tween_interval(0.35)
    ghost.tween_property(bar_ghost, "anchor_right", ratio, 0.45 if dropping else 0.5)
    bar_tweens = [fill, ghost]

# --- Effect timeline ---
# Runs `action` once the effects queued before it have started, then holds
# the timeline for `duration` seconds.
func _queue(duration: float, action: Callable) -> void:
    var now = Time.get_ticks_msec() / 1000.0
    var start = clampf(busy_until, now, now + MAX_BACKLOG)
    busy_until = start + duration
    if start <= now:
        # Wait for the redraw and layout the event triggered, so positions are current.
        action.call_deferred()
    else:
        overlay.create_tween().tween_callback(action).set_delay(start - now)

# Converts a control's point (anchor 0..1 inside its rect) to overlay space.
func _point_of(control: Control, anchor := Vector2(0.5, 0.5)) -> Vector2:
    var rect = control.get_global_rect()
    return overlay.get_global_transform().affine_inverse() * (rect.position + rect.size * anchor)

func _enemy_point() -> Vector2:
    return _point_of(figure)

func _player_point() -> Vector2:
    # Near the "You" heading at the start of the player line.
    return _point_of(demo.player_label, Vector2(0, 0)) + Vector2(48, 16)

# A throwaway layer at `at` in the overlay.
func _fx_layer(at: Vector2) -> MoldUiLayer:
    var layer = MoldUiLayer.new()
    layer.position = at
    overlay.add_child(layer)
    return layer

func _fade_out(node: CanvasItem, duration: float, grow: float) -> void:
    var tween = node.create_tween().set_parallel().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
    tween.tween_property(node, "scale", node.scale * grow, duration)
    tween.tween_property(node, "modulate:a", 0.0, duration)
    tween.chain().tween_callback(node.queue_free)

# --- Effects ---
func _burst(at: Vector2, color: Color) -> void:
    var layer = _fx_layer(at)
    layer.create(MoldShape.disc(16), MoldStyle.dual_radial(Color(color, 0.9), Color(color, 0.0), MoldStyle.BlendMode.TRANSPARENT))
    for i in 8:
        var ray = layer.create(MoldShape.line_2d(Vector3(12, 0, 0), Vector3(26, 0, 0), 3), MoldStyle.opaque(color), 1)
        ray.set_rotation(i * TAU / 8 + 0.2)
    layer.scale = Vector2.ONE * 0.6
    _fade_out(layer, 0.3, 2.4)

# An outline that grows and fades: a circle by default, or any rim shape.
func _ring(at: Vector2, color: Color, size := 3.0, shape: MoldShape = null) -> void:
    var layer = _fx_layer(at)
    layer.create(shape if shape else MoldShape.disc_rim(18, 3), MoldStyle.transparent(color))
    _fade_out(layer, 0.45, size)

# Throws `count` sparks out of `at`. Each flies at up to `speed` px/s, is pulled
# down by `gravity` (negative floats up) and fades out over `life` seconds.
func _sparks(at: Vector2, color: Color, count: int, speed: float, gravity: float, life: float, radius := 2.5) -> void:
    var layer = _fx_layer(at)
    var flights = [] # [control, velocity]
    for i in count:
        var spark = layer.create(MoldShape.disc(radius * rng.randf_range(0.6, 1.3)), MoldStyle.opaque(color.lightened(rng.randf() * 0.4))).control
        flights.append([spark, Vector2.RIGHT.rotated(rng.randf() * TAU) * speed * rng.randf_range(0.4, 1.0)])
    var fly = func(t: float):
        var s = t * life
        for flight in flights:
            flight[0].position = flight[1] * s + Vector2(0, gravity * s * s)
            flight[0].modulate.a = 1.0 - t * t
    var tween = layer.create_tween()
    tween.tween_method(fly, 0.0, 1.0, life)
    tween.tween_callback(layer.queue_free)

func _slash(at: Vector2) -> void:
    var layer = _fx_layer(at)
    layer.create(MoldShape.line_2d(Vector3(-110, -30, 0), Vector3(110, 30, 0), 7), MoldStyle.transparent(Color(HURT_RED, 0.8)))
    layer.create(MoldShape.line_2d(Vector3(-100, -27, 0), Vector3(100, 27, 0), 2), MoldStyle.opaque(Color.WHITE), 1)
    layer.scale = Vector2(0.1, 1.0)
    var tween = layer.create_tween().set_trans(Tween.TRANS_EXPO).set_ease(Tween.EASE_OUT)
    tween.tween_property(layer, "scale:x", 1.0, 0.12)
    tween.tween_property(layer, "modulate:a", 0.0, 0.2)
    tween.tween_callback(layer.queue_free)

# A glow from the screen edges.
func _vignette(color: Color, duration := 0.4) -> void:
    var glow = _fit_part(overlay, MoldShape.rectangle(Vector2(100, 100)), MoldStyle.dual_radial(Color(color, 0.0), Color(color, 0.5), MoldStyle.BlendMode.TRANSPARENT))
    var tween = glow.create_tween()
    tween.tween_property(glow, "modulate:a", 0.0, duration).from(1.0)
    tween.tween_callback(glow.queue_free)

func _screen_shake(strength: float) -> void:
    var tween = demo.create_tween()
    for offset in [Vector2(-strength, 2), Vector2(strength * 0.8, -2), Vector2(-strength * 0.4, 1), Vector2.ZERO]:
        tween.tween_property(demo, "position", offset, 0.05)

func _play_hit() -> void:
    figure_layer.create_tween().tween_property(figure_layer, "modulate", Color.WHITE, 0.35).from(Color(1.8, 0.7, 0.7))
    var shake = figure_layer.create_tween()
    for offset in [-9.0, 7.0, -4.0, 0.0]:
        shake.tween_property(figure_layer, "position:x", offset, 0.06)

# --- Text animation ---
# Tints a UI label and lets it fade back, so a changed stat catches the eye.
func _flash_label(label: CanvasItem, color: Color) -> void:
    label.create_tween().tween_property(label, "modulate", Color.WHITE, 0.5).from(Color.WHITE.lerp(color, 0.8) * 1.3)

# Hides a label's text now and types it out when the timeline reaches it.
func _typewrite(label: RichTextLabel, duration := 0.5) -> void:
    label.visible_ratio = 0.0
    _queue(0.0, func(): label.create_tween().tween_property(label, "visible_ratio", 1.0, duration))

func _rise_label(bbcode: String) -> RichTextLabel:
    var label = RichTextLabel.new()
    label.bbcode_enabled = true
    label.fit_content = true
    label.scroll_active = false
    label.autowrap_mode = TextServer.AUTOWRAP_OFF
    label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    label.add_theme_color_override("font_outline_color", INK)
    label.add_theme_constant_override("outline_size", 8)
    label.install_effect(RiseFx.new())
    label.text = "[center][rise]%s[/rise][/center]" % bbcode
    return label

# A short line of text that rises in over `at`, holds, then fades.
func _banner(at: Vector2, text: String, color: Color, font_size := 26, hold := 0.6) -> void:
    var label = _rise_label("[font_size=%d][color=#%s]%s[/color][/font_size]" % [font_size, color.to_html(false), text])
    label.size = Vector2(400, 0)
    overlay.add_child(label)
    label.position = at - Vector2(200, font_size * 0.7)
    var tween = label.create_tween()
    tween.tween_interval(hold)
    tween.tween_property(label, "modulate:a", 0.0, 0.3)
    tween.tween_callback(label.queue_free)

# A full-width title over a dark veil, with gold rules that open from the middle.
func _title_card(kicker: String, title: String, color: Color, hold := 0.6) -> void:
    var card = Control.new()
    card.set_anchors_preset(Control.PRESET_FULL_RECT)
    card.mouse_filter = Control.MOUSE_FILTER_IGNORE
    overlay.add_child(card)
    _fit_part(card, MoldShape.rectangle(Vector2(100, 100)), MoldStyle.transparent(Color(INK, 0.55)))
    var band = _fit_part(card, MoldShape.rectangle(Vector2(100, 100)), MoldStyle.dual_radial(Color(INK, 0.95), Color(INK, 0.0), MoldStyle.BlendMode.TRANSPARENT))
    _set_band(band, 0.0, 1.0, 64.0)
    var rules = []
    for edge in [-1, 1]:
        var rule = _fit_part(card, MoldShape.rectangle(Vector2(100, 100), 1.0), MoldStyle.opaque(color))
        _set_band(rule, 0.5, 0.5, 1.0)
        rule.offset_top += edge * 52.0
        rule.offset_bottom += edge * 52.0
        rules.append(rule)
    var label = _rise_label("[font_size=15][color=#%s]%s[/color][/font_size]\n[font_size=42]%s[/font_size]" % [color.to_html(false), kicker.to_upper(), title])
    _set_band(label, 0.0, 1.0, 46.0)
    card.add_child(label)
    var tween = card.create_tween()
    tween.tween_property(card, "modulate:a", 1.0, 0.15).from(0.0)
    for rule in rules:
        tween.parallel().tween_property(rule, "anchor_left", 0.18, 0.4).set_trans(Tween.TRANS_EXPO).set_ease(Tween.EASE_OUT)
        tween.parallel().tween_property(rule, "anchor_right", 0.82, 0.4).set_trans(Tween.TRANS_EXPO).set_ease(Tween.EASE_OUT)
    tween.tween_interval(hold)
    tween.tween_property(card, "modulate:a", 0.0, 0.3)
    tween.tween_callback(card.queue_free)

# Spans a control from anchor `left` to `right`, `half_height` px above and below the middle.
func _set_band(control: Control, left: float, right: float, half_height: float) -> void:
    control.anchor_left = left
    control.anchor_right = right
    control.anchor_top = 0.5
    control.anchor_bottom = 0.5
    control.offset_left = 0
    control.offset_right = 0
    control.offset_top = -half_height
    control.offset_bottom = half_height

# A number or word that pops, rises and fades.
func _float_text(at: Vector2, text: String, color: Color, font_size := 24) -> void:
    var label = Label.new()
    label.text = text
    label.add_theme_font_size_override("font_size", font_size)
    label.add_theme_color_override("font_color", color)
    label.add_theme_color_override("font_outline_color", INK)
    label.add_theme_constant_override("outline_size", 6)
    label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    overlay.add_child(label)
    # Step sideways so quick multi-hits do not stack on one spot.
    float_count += 1
    var label_size = label.get_minimum_size()
    var start = at - label_size * 0.5 + Vector2((float_count % 3 - 1) * 18, 0)
    label.position = start
    label.pivot_offset = label_size * 0.5
    var tween = label.create_tween().set_parallel()
    tween.tween_property(label, "scale", Vector2.ONE, 0.2).from(Vector2.ONE * 1.8).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(label, "position:y", start.y - 46, 0.7).set_delay(0.08).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
    tween.tween_property(label, "modulate:a", 0.0, 0.3).set_delay(0.45)
    tween.chain().tween_callback(label.queue_free)

func _fly_card(card: Dictionary, text: String, from: Vector2, to: Vector2) -> void:
    var ghost = MoldUiLayer.new()
    ghost.size = CARD_SIZE
    ghost.pivot_offset = CARD_SIZE * 0.5
    ghost.position = from
    overlay.add_child(ghost)
    _draw_card_face(ghost, card, true)
    var label = Label.new()
    label.text = text
    label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    label.position = Vector2(8, 8)
    label.size = CARD_SIZE - Vector2(16, 16)
    ghost.add_child(label)
    # Rise a little, then swoop to the target and shrink away.
    var tween = ghost.create_tween()
    tween.tween_property(ghost, "position:y", from.y - 18, 0.08).set_ease(Tween.EASE_OUT)
    tween.tween_property(ghost, "position", to - CARD_SIZE * 0.5, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
    tween.parallel().tween_property(ghost, "scale", Vector2.ONE * 0.4, 0.22)
    tween.parallel().tween_property(ghost, "rotation", 0.3 if to.x > from.x else -0.3, 0.22)
    tween.parallel().tween_property(ghost, "modulate:a", 0.0, 0.1).set_delay(0.12)
    tween.tween_callback(ghost.queue_free)
    # A trail of motes along the swoop.
    var trail = ghost.create_tween().set_parallel()
    var tint = _card_tint(card).lightened(0.5)
    for i in 6:
        trail.tween_callback(func(): _ring(ghost.position + CARD_SIZE * 0.5, tint, 0.3, MoldShape.disc(5))).set_delay(0.08 + i * 0.035)

# --- Game events ---
func _on_card_played(card_id: String, hand_index: int) -> void:
    var card: Dictionary = demo.CARDS[card_id]
    var from = _point_of(demo.hand_box) - CARD_SIZE * 0.5
    var text = card["name"]
    # The hand is not redrawn yet, so the button at hand_index is the card played.
    var buttons = demo.hand_box.get_children()
    if hand_index < buttons.size() and not buttons[hand_index].is_queued_for_deletion():
        var btn: Button = buttons[hand_index]
        from = _point_of(btn, Vector2.ZERO)
        text = btn.text
        btn.modulate.a = 0.0
    var to = _enemy_point() if card.has("damage") or card.has("burn") else _player_point()
    # The card leaves at once; what it does waits until it lands.
    _fly_card(card, text, from, to)
    busy_until = maxf(busy_until, Time.get_ticks_msec() / 1000.0 + 0.3)

func _on_damage_dealt(target: String, amount: int, blocked: int, hp: int, source: String) -> void:
    var fight: Dictionary = demo.enemy
    var ratio = float(hp) / fight["max_hp"] if target == "enemy" else 0.0
    var heavy = amount >= 10
    var hit = func():
        var at = _enemy_point() if target == "enemy" else _player_point()
        var color = BURN_ORANGE if source == "burn" else HURT_RED
        if target == "enemy":
            if source == "burn":
                _sparks(at + Vector2(0, 30), BURN_ORANGE, 14, 60.0, -160.0, 0.7)
            else:
                _burst(at, Color(1.0, 0.95, 0.8))
                _sparks(at, Color(1.0, 0.9, 0.7), 16 if heavy else 9, 300.0, 500.0, 0.45)
            if amount > 0:
                _play_hit()
                _flash_label(demo.enemy_label, color)
            if heavy:
                _screen_shake(6.0)
            # A late hit must not empty the bar of the next enemy.
            if is_same(fight, shown_fight):
                _set_bar(ratio)
        elif amount > 0:
            _screen_shake(14.0 if heavy else 9.0)
            _vignette(HURT_RED)
            _sparks(at + Vector2(60, 0), HURT_RED, 10, 260.0, 420.0, 0.45)
            _flash_label(demo.player_label, HURT_RED)
        if amount > 0:
            _float_text(at, "-%d" % amount, color, 32 if heavy else 24)
        if blocked > 0:
            _ring(at, SHIELD_BLUE, 2.5, _hex(3.0))
            _float_text(at + Vector2(0, 24), "%d blocked" % blocked, SHIELD_BLUE, 15)
    _queue(0.32 if heavy else 0.28, hit)

func _hex(width: float) -> MoldShape:
    return MoldShape.regular_polygon_rim(6, 20, width, 0.12)

func _on_shield_gained(target: String, amount: int) -> void:
    var guard = func():
        var at = _enemy_point() if target == "enemy" else _player_point()
        _ring(at, SHIELD_BLUE, 3.0, _hex(3.0))
        _ring(at, Color(SHIELD_BLUE, 0.5), 4.5, _hex(1.5))
        _float_text(at, "+%d shield" % amount, SHIELD_BLUE, 18)
        _flash_label(demo.enemy_label if target == "enemy" else demo.player_label, SHIELD_BLUE)
    _queue(0.25, guard)

func _on_healed(_target: String, amount: int) -> void:
    if amount <= 0:
        return
    var mend = func():
        var at = _player_point()
        _ring(at, HEAL_GREEN)
        _sparks(at + Vector2(0, 10), HEAL_GREEN, 12, 50.0, -140.0, 0.8, 2.0)
        _float_text(at, "+%d" % amount, HEAL_GREEN)
        _flash_label(demo.player_label, HEAL_GREEN)
    _queue(0.25, mend)

func _on_enemy_acted(intent: Dictionary) -> void:
    match intent["type"]:
        "attack":
            # Lunge toward the player while the slash lands; the damage follows.
            var lunge = func():
                var tween = figure_layer.create_tween().set_trans(Tween.TRANS_BACK)
                tween.tween_property(figure_layer, "position:y", 22.0, 0.12).set_ease(Tween.EASE_IN)
                tween.tween_callback(func(): _slash(_player_point() + Vector2(60, 0)))
                tween.tween_property(figure_layer, "position:y", 0.0, 0.2).set_ease(Tween.EASE_OUT)
            _queue(0.2, lunge)
        "buff":
            var roar = func():
                _ring(_enemy_point(), HURT_RED, 4.0)
                _ring(_enemy_point(), Color(HURT_RED, 0.5), 6.0)
                _sparks(_enemy_point() + Vector2(0, 40), HURT_RED, 16, 70.0, -220.0, 0.7)
                _float_text(_enemy_point(), "+%d strength" % intent["value"], HURT_RED, 18)
            _queue(0.45, roar)

func _on_fight_started(enemy_name: String, fight_number: int, fight_count: int) -> void:
    # Title card, then the enemy steps in, then its bar fills and the hand is dealt.
    entrance_pending = true
    _queue(1.0, func(): _title_card("Fight %d / %d" % [fight_number, fight_count], enemy_name, GOLD))
    var enter = func():
        entrance_pending = false
        figure_layer.scale = Vector2.ONE * 0.7
        var tween = figure_layer.create_tween().set_parallel().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
        tween.tween_property(figure_layer, "modulate:a", 1.0, 0.25)
        tween.tween_property(figure_layer, "scale", Vector2.ONE, 0.4)
        _ring(_enemy_point(), Color(demo.enemy["color"]), 7.0)
    _queue(0.35, enter)
    _typewrite(demo.enemy_label)

func _on_turn_started(turn: int) -> void:
    _flag_next_redraw("deal_pending")
    # The first turn of a fight already has its title card.
    if turn > 1:
        _queue(0.35, func(): _banner(_point_of(demo.hand_box), "Turn %d" % turn, GOLD, 28))

func _on_fight_ended(enemy_name: String, won: bool) -> void:
    var last_fight = demo.encounter_index + 1 >= demo.ENCOUNTERS.size()
    var fight: Dictionary = demo.enemy
    var color = Color(fight["color"])
    var finale = func():
        if won:
            # The enemy bursts into motes and fades away.
            _ring(_enemy_point(), GOLD, 6.0)
            _burst(_enemy_point(), GOLD)
            _sparks(_enemy_point(), color.lightened(0.3), 30, 260.0, 120.0, 0.9, 3.5)
            # If the next fight has already begun, leave its enemy alone.
            if is_same(fight, shown_fight):
                var tween = figure_layer.create_tween().set_parallel()
                tween.tween_property(figure_layer, "modulate:a", 0.0, 0.5)
                tween.tween_property(figure_layer, "scale", Vector2.ONE * 1.25, 0.5)
            _banner(_enemy_point() + Vector2(0, -100), "%s defeated!" % enemy_name, GOLD, 26, 0.8)
        else:
            _vignette(HURT_RED, 1.4)
            _screen_shake(16.0)
    _queue(0.7, finale)
    if won and not last_fight:
        _flag_next_redraw("flip_pending")
    elif won:
        _queue(1.6, func(): _title_card("Every fight cleared", "Victory", GOLD, 1.0))
    else:
        _queue(1.6, func(): _title_card("The lantern goes out", "Defeated", HURT_RED, 1.0))
    _typewrite(demo.enemy_label)
