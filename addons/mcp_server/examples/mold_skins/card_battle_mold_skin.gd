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
var hand_positions: Dictionary = {} # Slot -> global position before the hand re-sorts.
var entrance_pending: bool = false
var float_count: int = 0
var end_turn_face: Control
var end_turn_nudge: Tween # Pulses End Turn while no card in hand can be played.
var energy_layer: MoldUiLayer
var energy_orbs: Array = [] # [fill control, glow control] per orb
var shown_energy: int = -1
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
    end_turn_face = _skin_button(demo.end_turn_button, GOLD, INK)
    _skin_button(demo.new_run_button, GOLD, INK)
    _skin_button(demo.skip_button, Color(0.4, 0.37, 0.48), Color(0.95, 0.93, 0.98))
    _skin_reward_panel(demo.reward_panel, demo.reward_title)
    _skin_energy(demo.energy_label)
    demo.hand_box.pre_sort_children.connect(_on_hand_presort)
    demo.hand_box.sort_children.connect(_on_hand_sorted)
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
# `view` is the demo's CardView button (see _make_card_slot() in the demo). It
# sits alone in a slot, so the whole card, text included, can move freely.
# Hand views persist while the card stays in hand: update_card() repaints them
# and release_card() is called when the card leaves.
func decorate_card(view: Button, card: Dictionary, playable: bool, where: String) -> void:
    # The Mold face replaces the button's panel; the button keeps input.
    for state in ["normal", "hover", "pressed", "disabled", "focus"]:
        view.add_theme_stylebox_override(state, StyleBoxEmpty.new())
    _paint_card(view, card, playable)
    # Grow up from the bottom edge only: the hovered card then still covers its
    # resting rect, so the mouse cannot slip off it and make the hover flicker.
    view.pivot_offset = Vector2(CARD_SIZE.x * 0.5, CARD_SIZE.y)
    view.mouse_entered.connect(func():
        if view.has_meta("flying") or not view.get_meta("playable"):
            return
        view.get_meta("rim").set_style(MoldStyle.opaque(Color(1.0, 0.95, 0.75)))
        view.z_index = 1
        _ease_card(view, 1.1))
    view.mouse_exited.connect(func():
        if view.has_meta("flying"):
            return
        view.get_meta("rim").set_style(MoldStyle.opaque(_rim_color(view.get_meta("playable"))))
        view.z_index = 0
        _ease_card(view, 1.0))
    # Every new card in hand is dealt in (a new turn, or Kindle); reward cards flip over.
    view.modulate.a = 0.0
    view.mouse_filter = Control.MOUSE_FILTER_IGNORE
    # Weak: the card may leave (and this view be freed) before its turn comes.
    _queue(0.16 if where == "reward" else 0.08, _deal_card.bind(weakref(view), where == "reward"))

func update_card(view: Button, card: Dictionary, playable: bool) -> void:
    _paint_card(view, card, playable)
    if not playable:
        view.z_index = 0
        _ease_card(view, 1.0)

# The card left the hand without being played (end of turn, or the fight ended):
# it drops and fades out of the overlay while the demo frees its slot.
func release_card(view: Button) -> void:
    if view.has_meta("flight"):
        # Played, and its flight has not started yet: start it now, before the slot goes.
        var flight: Array = view.get_meta("flight")
        _fly_card(weakref(view), flight[0], flight[1])
        return
    if view.has_meta("flying"):
        return
    var from = _lift_out(view)
    var tween = view.create_tween().set_parallel().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
    tween.tween_property(view, "position:y", from.y + 60, 0.3)
    tween.tween_property(view, "rotation", rng.randf_range(-0.25, 0.25), 0.3)
    tween.tween_property(view, "modulate:a", 0.0, 0.3)
    tween.chain().tween_callback(view.queue_free)

# When cards leave or arrive, the container moves the other slots at once.
# Each card that stays is put back where it was, then slides into its new place.
func _on_hand_presort() -> void:
    hand_positions.clear()
    for slot in demo.hand_box.get_children():
        # A new slot has no size until its first sort; it has nowhere to slide from.
        if slot.size.x > 0:
            hand_positions[slot] = slot.global_position

func _on_hand_sorted() -> void:
    for slot in demo.hand_box.get_children():
        var view = slot.get_node_or_null("CardView")
        if view == null or not hand_positions.has(slot):
            continue
        var shift: Vector2 = hand_positions[slot] - slot.global_position
        if shift.length() < 0.5:
            continue
        view.position += shift
        view.create_tween().tween_property(view, "position", Vector2.ZERO, 0.25).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)

# Moves a card view out of its slot into the overlay, at the same place on
# screen, and returns that place. The view stops taking input.
func _lift_out(view: Button) -> Vector2:
    view.set_meta("flying", true)
    view.scale = Vector2.ONE
    view.pivot_offset = CARD_SIZE * 0.5
    view.z_index = 1
    var from = _point_of(view, Vector2.ZERO)
    view.disabled = true
    view.mouse_filter = Control.MOUSE_FILTER_IGNORE
    view.reparent(overlay)
    view.set_anchors_preset(Control.PRESET_TOP_LEFT)
    view.size = CARD_SIZE
    view.position = from
    return from

# Draws (or redraws) the face, gem and art for the card's current playability.
func _paint_card(view: Button, card: Dictionary, playable: bool) -> void:
    if view.has_meta("playable") and view.get_meta("playable") == playable:
        return
    view.set_meta("playable", playable)
    for part in ["face_layer", "gem_layer", "art_layer"]:
        if view.has_meta(part):
            view.get_meta(part).queue_free()
    var layer = _make_layer(view)
    view.set_meta("face_layer", layer)
    var rim = _draw_card_face(layer, card, playable)
    view.set_meta("rim", rim)
    if playable:
        # Playable cards shimmer.
        var glint = rim.control
        _loop(glint, 2.0, func(t): glint.modulate.a = 0.7 + 0.3 * _wave(t))
    _style_card_text(view, card, playable)

func _deal_card(view_ref: WeakRef, flip: bool) -> void:
    var view = view_ref.get_ref()
    if view == null or view.has_meta("flying"):
        return
    view.mouse_filter = Control.MOUSE_FILTER_STOP
    var tween = view.create_tween().set_parallel().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(view, "modulate:a", 1.0, 0.2)
    if flip:
        tween.tween_property(view, "scale:x", 1.0, 0.35).from(0.0)
        _sparks(_point_of(view), GOLD, 8, 120.0, 60.0, 0.5, 2.0)
    else:
        tween.tween_property(view, "position:y", 0.0, 0.3).from(28.0)

# Draws the card's face and frame at the layer's origin and returns the rim handle.
func _draw_card_face(layer: MoldUiLayer, card: Dictionary, playable: bool) -> MoldUiHandle:
    var center = CARD_SIZE * 0.5
    var tint = _card_tint(card)
    if not playable:
        tint = tint.darkened(0.5)
    var face = layer.create(MoldShape.rectangle(CARD_SIZE - Vector2(4, 4), 0.18), MoldStyle.dual_directional(tint.lightened(0.15), tint.darkened(0.45), Vector3.UP, MoldStyle.GradientSpace.OBJECT), 0)
    face.set_position(center)
    # A darker window behind the art, and a band behind the rules text.
    var window = layer.create(MoldShape.rectangle(Vector2(CARD_SIZE.x - 20, 46), 0.3), MoldStyle.dual_radial(tint.lightened(0.3), tint.darkened(0.6)), 1)
    window.set_position(Vector2(center.x, 56))
    var band = layer.create(MoldShape.rectangle(Vector2(CARD_SIZE.x - 14, 40), 0.25), MoldStyle.transparent(Color(INK, 0.45)), 1)
    band.set_position(Vector2(center.x, CARD_SIZE.y - 28))
    var rim = layer.create(MoldShape.rectangle_rim(CARD_SIZE - Vector2(4, 4), 2, 0.18), MoldStyle.opaque(_rim_color(playable)), 2)
    rim.set_position(center)
    return rim

func _rim_color(playable: bool) -> Color:
    return GOLD if playable else Color(0.35, 0.32, 0.4)

# Styles the demo's card labels and draws art into the empty Art slot.
func _style_card_text(view: Button, card: Dictionary, playable: bool) -> void:
    var header: HBoxContainer = view.get_node("Content/Header")
    var name_label: Label = header.get_node("Name")
    var cost: Label = header.get_node("Cost")
    var rules: Label = view.get_node("Content/Rules")
    var dim = 1.0 if playable else 0.55
    view.get_node("Content").modulate.a = 1.0 # The skin dims by colour instead.
    name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    name_label.add_theme_font_size_override("font_size", 14)
    name_label.add_theme_color_override("font_color", Color(1.0, 0.95, 0.85) * dim)
    name_label.add_theme_color_override("font_outline_color", INK)
    name_label.add_theme_constant_override("outline_size", 4)
    rules.add_theme_font_size_override("font_size", 11)
    rules.add_theme_color_override("font_color", Color(0.88, 0.85, 0.92) * dim)
    # The cost becomes a gem in the top-left corner, before the name.
    header.move_child(cost, 0)
    cost.text = str(card["cost"])
    cost.custom_minimum_size = Vector2(20, 20)
    cost.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    cost.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
    cost.add_theme_font_size_override("font_size", 13)
    cost.add_theme_color_override("font_color", INK)
    var gem = MoldUiLayer.new()
    gem.set_anchors_preset(Control.PRESET_CENTER)
    gem.show_behind_parent = true
    cost.add_child(gem)
    view.set_meta("gem_layer", gem)
    gem.create(MoldShape.regular_polygon(4, 12, 0.25), MoldStyle.dual_radial(GOLD.lightened(0.3) * dim, GOLD.darkened(0.3) * dim))
    gem.create(MoldShape.regular_polygon_rim(4, 12, 1.5, 0.25), MoldStyle.opaque(INK), 1)
    # Art: centred in the slot the demo left between the name and the rules.
    var art = MoldUiLayer.new()
    art.set_anchors_preset(Control.PRESET_CENTER)
    view.get_node("Content/Art").add_child(art)
    view.set_meta("art_layer", art)
    _draw_card_art(art, card, dim)

func _art(art: MoldUiLayer, shape: MoldShape, style: MoldStyle, at: Vector2, rotation := 0.0, order := 0) -> void:
    var handle = art.create(shape, style, order)
    handle.set_position(at)
    if rotation != 0.0:
        handle.set_rotation(rotation)

func _draw_card_art(art: MoldUiLayer, card: Dictionary, dim: float) -> void:
    var steel = MoldStyle.dual_directional(Color(0.95, 0.95, 1.0) * dim, Color(0.6, 0.62, 0.7) * dim, Vector3.UP, MoldStyle.GradientSpace.OBJECT)
    if card.has("burn"):
        # A flame: three tongues and a hot core.
        _art(art, MoldShape.ellipse(Vector2(26, 30)), MoldStyle.dual_radial(Color(1.0, 0.85, 0.4) * dim, Color(0.9, 0.3, 0.1) * dim), Vector2(0, 4))
        _art(art, MoldShape.regular_polygon(3, 12, 0.3), MoldStyle.opaque(Color(1.0, 0.55, 0.2) * dim), Vector2(0, -12), PI, 1)
        _art(art, MoldShape.regular_polygon(3, 7, 0.3), MoldStyle.opaque(Color(1.0, 0.55, 0.2) * dim), Vector2(-9, -4), PI - 0.4, 1)
        _art(art, MoldShape.regular_polygon(3, 7, 0.3), MoldStyle.opaque(Color(1.0, 0.55, 0.2) * dim), Vector2(9, -4), PI + 0.4, 1)
        _art(art, MoldShape.ellipse(Vector2(10, 14)), MoldStyle.opaque(Color(1.0, 0.95, 0.7) * dim), Vector2(0, 8), 0.0, 2)
    elif card.has("hits"):
        # Three falling embers.
        for i in 3:
            var at = Vector2(-14 + i * 14, -8 + (i % 2) * 10)
            _art(art, MoldShape.line_2d(Vector3(4, -8, 0), Vector3(-4, 8, 0), 3), MoldStyle.opaque(Color(1.0, 0.6, 0.3, 0.6) * dim), at - Vector2(-4, 8))
            _art(art, MoldShape.disc(4), MoldStyle.dual_radial(Color(1.0, 0.95, 0.7) * dim, Color(1.0, 0.45, 0.15) * dim), at, 0.0, 1)
    elif card.has("damage") and card.has("shield"):
        # A mirror shard with a glint.
        _art(art, MoldShape.regular_polygon(4, 18, 0.1), MoldStyle.dual_directional(Color(0.85, 0.95, 1.0) * dim, Color(0.4, 0.55, 0.8) * dim, Vector3.UP, MoldStyle.GradientSpace.OBJECT), Vector2.ZERO)
        _art(art, MoldShape.regular_polygon_rim(4, 18, 1.5, 0.1), MoldStyle.opaque(Color(1, 1, 1) * dim), Vector2.ZERO, 0.0, 1)
        _art(art, MoldShape.line_2d(Vector3(-6, -2, 0), Vector3(2, -10, 0), 2), MoldStyle.opaque(Color.WHITE * dim), Vector2.ZERO, 0.0, 2)
    elif card.has("damage"):
        # A blade with a gold crossguard.
        _art(art, MoldShape.line_2d(Vector3(-12, 12, 0), Vector3(12, -12, 0), 5), steel, Vector2.ZERO)
        _art(art, MoldShape.line_2d(Vector3(-14, 4, 0), Vector3(-4, 14, 0), 4), MoldStyle.opaque(GOLD * dim), Vector2.ZERO, 0.0, 1)
        _art(art, MoldShape.disc(3), MoldStyle.opaque(GOLD * dim), Vector2(-14, 14), 0.0, 1)
    elif card.has("shield"):
        # A hex ward.
        _art(art, MoldShape.regular_polygon(6, 18, 0.15), MoldStyle.dual_radial(Color(0.75, 0.88, 1.0) * dim, Color(0.3, 0.45, 0.75) * dim), Vector2.ZERO)
        _art(art, MoldShape.regular_polygon_rim(6, 12, 2, 0.15), MoldStyle.opaque(Color(0.9, 0.96, 1.0) * dim), Vector2.ZERO, 0.0, 1)
    elif card.has("draw"):
        # Two cards fanned apart.
        for side in [-1, 1]:
            _art(art, MoldShape.rectangle(Vector2(18, 26), 0.25), MoldStyle.dual_directional(Color(0.75, 0.95, 0.8) * dim, Color(0.3, 0.55, 0.4) * dim, Vector3.UP, MoldStyle.GradientSpace.OBJECT), Vector2(7 * side, 0), 0.25 * side, 1 if side > 0 else 0)
    else:
        # A healing cross.
        _art(art, MoldShape.rectangle(Vector2(8, 26), 0.4), MoldStyle.opaque(HEAL_GREEN * dim), Vector2.ZERO)
        _art(art, MoldShape.rectangle(Vector2(26, 8), 0.4), MoldStyle.opaque(HEAL_GREEN * dim), Vector2.ZERO)
        _art(art, MoldShape.disc(16), MoldStyle.dual_radial(Color(HEAL_GREEN, 0.4), Color(HEAL_GREEN, 0.0), MoldStyle.BlendMode.TRANSPARENT), Vector2.ZERO, 0.0, -1)

func _ease_card(view: Control, size: float) -> void:
    var tween = view.create_tween().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(view, "scale", Vector2.ONE * size, 0.15)

func _card_tint(card: Dictionary) -> Color:
    if card.has("damage") or card.has("burn"):
        return Color(0.62, 0.27, 0.22)
    if card.has("shield"):
        return Color(0.25, 0.36, 0.58)
    return Color(0.26, 0.48, 0.34)

# --- Buttons ---
# A Mold pill behind the button text. Returns the face, for effects.
func _skin_button(btn: Button, color: Color, text_color: Color) -> Control:
    for state in ["normal", "hover", "pressed", "disabled", "focus"]:
        var empty = StyleBoxEmpty.new()
        empty.content_margin_left = 22
        empty.content_margin_right = 22
        empty.content_margin_top = 8
        empty.content_margin_bottom = 8
        btn.add_theme_stylebox_override(state, empty)
    for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
        btn.add_theme_color_override(state, text_color)
    var face = _fit_part(btn, MoldShape.rectangle(Vector2(100, 100), 1.0), MoldStyle.dual_directional(color.lightened(0.2), color.darkened(0.35), Vector3.UP, MoldStyle.GradientSpace.OBJECT))
    var rim = _fit_part(btn, MoldShape.rectangle_rim(Vector2(100, 100), 1.5, 1.0), MoldStyle.opaque(color.lightened(0.45)))
    for part in [face, rim]:
        part.show_behind_parent = true
    btn.mouse_entered.connect(func(): btn.create_tween().tween_property(face, "self_modulate", Color(1.25, 1.25, 1.25), 0.12))
    btn.mouse_exited.connect(func(): btn.create_tween().tween_property(face, "self_modulate", Color.WHITE, 0.12))
    btn.button_down.connect(func(): face.self_modulate = Color(0.8, 0.8, 0.8))
    btn.button_up.connect(func(): face.self_modulate = Color(1.25, 1.25, 1.25))
    return face

# --- Reward panel ---
func _skin_reward_panel(panel: PanelContainer, title: Label) -> void:
    # Keep the content margins, drop the flat panel, and draw a Mold frame behind it.
    const MARGIN = 22
    var empty = StyleBoxEmpty.new()
    empty.set_content_margin_all(MARGIN)
    panel.add_theme_stylebox_override("panel", empty)
    # PanelContainer fits children to its content area, so a plain Control holds
    # the frame and pushes it back out over the margins.
    var holder = Control.new()
    holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
    panel.add_child(holder)
    panel.move_child(holder, 0)
    var frame = Control.new()
    frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
    frame.set_anchors_preset(Control.PRESET_FULL_RECT)
    frame.set_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, -MARGIN)
    holder.add_child(frame)
    _fit_part(frame, MoldShape.rectangle(Vector2(100, 100), 0.06), MoldStyle.dual_directional(Color(0.13, 0.1, 0.2, 0.96), Color(0.05, 0.04, 0.09, 0.96), Vector3.UP, MoldStyle.GradientSpace.OBJECT, MoldStyle.BlendMode.TRANSPARENT))
    var rim = _fit_part(frame, MoldShape.rectangle_rim(Vector2(100, 100), 1.5, 0.06), MoldStyle.transparent(Color(GOLD, 0.7)))
    _loop(rim, 2.6, func(t): rim.modulate.a = 0.6 + 0.4 * _wave(t))
    # A gold diamond on each corner.
    for corner in [Control.PRESET_TOP_LEFT, Control.PRESET_TOP_RIGHT, Control.PRESET_BOTTOM_LEFT, Control.PRESET_BOTTOM_RIGHT]:
        var pin = MoldUiLayer.new()
        pin.set_anchors_preset(corner)
        frame.add_child(pin)
        pin.create(MoldShape.regular_polygon(4, 7, 0.2), MoldStyle.dual_radial(GOLD.lightened(0.3), GOLD.darkened(0.3)))
    title.add_theme_font_size_override("font_size", 20)
    title.add_theme_color_override("font_color", GOLD)
    title.add_theme_color_override("font_outline_color", INK)
    title.add_theme_constant_override("outline_size", 6)
    # Fade in after the victory effects, then type the title out.
    var arrive = func():
        if not panel.visible:
            return
        panel.modulate.a = 0.0
        title.visible_ratio = 0.0
        var reveal = func():
            var tween = panel.create_tween()
            tween.tween_property(panel, "modulate:a", 1.0, 0.25)
            tween.tween_property(title, "visible_ratio", 1.0, 0.4)
        _queue(0.0, reveal)
    panel.visibility_changed.connect(arrive)

# --- Energy orbs ---
func _skin_energy(label: Label) -> void:
    # The text stays for layout and tests; orbs are drawn in its place.
    label.self_modulate.a = 0.0
    label.custom_minimum_size = Vector2(demo.MAX_ENERGY * 26 + 8, 30)
    energy_layer = MoldUiLayer.new()
    energy_layer.set_anchors_preset(Control.PRESET_CENTER_LEFT)
    label.add_child(energy_layer)

func _orb_point(i: int) -> Vector2:
    return Vector2(14 + i * 26, 0)

func update_energy(energy: int, max_energy: int) -> void:
    if energy_orbs.size() != max_energy:
        energy_layer.clear()
        energy_orbs.clear()
        for i in max_energy:
            var glow = energy_layer.create(MoldShape.disc(15), MoldStyle.dual_radial(Color(GOLD, 0.45), Color(GOLD, 0.0), MoldStyle.BlendMode.TRANSPARENT))
            glow.set_position(_orb_point(i))
            var socket = energy_layer.create(MoldShape.disc(10), MoldStyle.opaque(Color(0.1, 0.08, 0.14)), 1)
            socket.set_position(_orb_point(i))
            var ring = energy_layer.create(MoldShape.disc_rim(10, 2), MoldStyle.opaque(GOLD.darkened(0.3)), 2)
            ring.set_position(_orb_point(i))
            var fill = energy_layer.create(MoldShape.disc(7), MoldStyle.dual_radial(Color(1.0, 0.97, 0.8), GOLD.darkened(0.15)), 3)
            fill.set_position(_orb_point(i))
            var halo = glow.control
            _loop(halo, 1.8, func(t): halo.scale = Vector2.ONE * (1.0 + 0.15 * _wave(t, i * 0.2)))
            energy_orbs.append([fill.control, halo])
    _nudge_end_turn(demo.phase == "player_turn" and not demo.hand.any(func(id): return demo.CARDS[id]["cost"] <= energy))
    if energy == shown_energy:
        return
    var previous = shown_energy
    shown_energy = energy
    for i in energy_orbs.size():
        var fill: Control = energy_orbs[i][0]
        var halo: Control = energy_orbs[i][1]
        var lit = i < energy
        var was_lit = i < previous
        halo.visible = lit
        if lit and not was_lit:
            # Refilled: the orb pops back in.
            fill.visible = true
            fill.create_tween().tween_property(fill, "scale", Vector2.ONE, 0.3).from(Vector2.ZERO).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT).set_delay(i * 0.06)
        elif was_lit and not lit and previous >= 0:
            # Spent: the orb bursts and empties.
            _sparks(overlay.get_global_transform().affine_inverse() * (energy_layer.get_global_transform() * _orb_point(i)), GOLD, 8, 90.0, 120.0, 0.4, 2.0)
            var tween = fill.create_tween()
            tween.tween_property(fill, "scale", Vector2.ZERO, 0.2).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_IN)
            tween.tween_callback(func(): fill.visible = false)
        else:
            fill.visible = lit
            fill.scale = Vector2.ONE

func _nudge_end_turn(on: bool) -> void:
    if on == (end_turn_nudge != null):
        return
    if end_turn_nudge:
        end_turn_nudge.kill()
        end_turn_nudge = null
        end_turn_face.modulate = Color.WHITE
        return
    end_turn_nudge = end_turn_face.create_tween().set_loops()
    end_turn_nudge.tween_property(end_turn_face, "modulate", Color(1.35, 1.25, 1.0), 0.5).set_trans(Tween.TRANS_SINE)
    end_turn_nudge.tween_property(end_turn_face, "modulate", Color.WHITE, 0.5).set_trans(Tween.TRANS_SINE)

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

# Lifts the played card out of its slot into the overlay and flies it at the target.
# The demo frees the slot on its next redraw; the view lives on until it lands.
func _fly_card(view_ref: WeakRef, card: Dictionary, to: Vector2) -> void:
    var view = view_ref.get_ref()
    if view == null or view.has_meta("flying"):
        return
    var from = _lift_out(view)
    # Rise a little, then swoop to the target and shrink away.
    var tween = view.create_tween()
    tween.tween_property(view, "position:y", from.y - 18, 0.08).set_ease(Tween.EASE_OUT)
    tween.tween_property(view, "position", to - CARD_SIZE * 0.5, 0.22).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
    tween.parallel().tween_property(view, "scale", Vector2.ONE * 0.4, 0.22)
    tween.parallel().tween_property(view, "rotation", 0.3 if to.x > from.x else -0.3, 0.22)
    tween.parallel().tween_property(view, "modulate:a", 0.0, 0.1).set_delay(0.12)
    tween.tween_callback(view.queue_free)
    # A trail of motes along the swoop.
    var trail = view.create_tween().set_parallel()
    var tint = _card_tint(card).lightened(0.5)
    for i in 6:
        trail.tween_callback(func(): _ring(view.position + CARD_SIZE * 0.5, tint, 0.3, MoldShape.disc(5))).set_delay(0.08 + i * 0.035)

# --- Game events ---
func _on_card_played(card_id: String, _hand_index: int, card_uid: int) -> void:
    var card: Dictionary = demo.CARDS[card_id]
    var to = _enemy_point() if card.has("damage") or card.has("burn") else _player_point()
    for slot in demo.hand_box.get_children():
        var view = slot.get_node_or_null("CardView")
        if slot.get_meta("uid") == card_uid and view:
            # Deferred: this event can fire inside the view's own `pressed` signal.
            # If the demo releases the card first, release_card() starts the flight.
            view.set_meta("flight", [card, to])
            _fly_card.call_deferred(weakref(view), card, to)
    # What the card does waits until it lands.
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
    # A win mid-run goes straight to the reward panel; only the end of the run gets a title.
    if won and last_fight:
        _queue(1.6, func(): _title_card("Every fight cleared", "Victory", GOLD, 1.0))
    elif not won:
        _queue(1.6, func(): _title_card("The lantern goes out", "Defeated", HURT_RED, 1.0))
    _typewrite(demo.enemy_label)
