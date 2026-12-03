extends RefCounted

# Mold visuals for visual_novel_demo. Loaded only through mold_skins.gd when
# MoldGodot is installed; see that file for the rules.
#
# The backdrop, speaker bust and choice faces are drawn from state through
# update_scene() and decorate_choice(). Effects follow the demo's story-event
# signals and play in order on a short timeline, so picking a choice reads as:
# the choice lifts away, the scene turns, the text types out, then the new
# choices deal in, although the story moves on at once.

const PORTRAIT_SIZE = Vector2(160, 200)
const STAGE_WIDTH = 812.0 # The play area left of the 340 px sidebar.
const SEA_TOP = 330.0
const LAMP_AT = Vector2(118, 176) # Lamp room sits on the top tower stripe.
const MAX_BACKLOG = 2.0 # Seconds. A fast agent must not leave a long replay behind.

const GOLD = Color(0.96, 0.77, 0.42)
const SHIELD_BLUE = Color(0.55, 0.75, 0.95)
const HEAL_GREEN = Color(0.56, 0.82, 0.62)
const INK = Color(0.05, 0.04, 0.08)
const AI_VIOLET = Color(0.72, 0.64, 0.95) # This demo only: marks the AI co-writer's work.
const LAMP_LIGHT = Color(1.0, 0.88, 0.55)
const NIGHT = Color(0.07, 0.1, 0.16)

# Characters rise into place one after another: [rise]text[/rise].
class RiseFx extends RichTextEffect:
    var bbcode = "rise"

    func _process_custom_fx(fx: CharFXTransform) -> bool:
        var t = clampf((fx.elapsed_time - fx.relative_index * 0.035) / 0.3, 0.0, 1.0)
        fx.offset = Vector2(0, (1.0 - ease(t, 0.3)) * 18.0)
        fx.color.a *= t
        return true

var demo: Control
var overlay: Control # Above everything: leaving choices, numbers, banners and titles.
var backdrop: MoldUiLayer
var lamp_glow: Control
var lamp_beam: Control
var lamp_core: MoldUiHandle
var lamp_lit: int = -1 # -1 until the first scene is shown.
var bust_layer: MoldUiLayer
var shown_speaker: String = "-"
var name_plate: MoldPrimitiveControl
var box_rim: MoldPrimitiveControl
var busy_until: float = 0.0
var float_count: int = 0
var write_row: int = 0 # Row of the latest "AI wrote" banner.
var write_rows_until: float = 0.0 # When the latest banner is gone.
var chosen: Array = [] # [scene, choice index] of the choice the reader just took.
var added: Array = [] # [scene, choice index] of a choice the AI just added.
var rng := RandomNumberGenerator.new() # Visual randomness only.

func setup(game: Control) -> void:
    demo = game
    _build_backdrop()
    # The portrait rect keeps its place in the layout; the bust is drawn inside it.
    demo.portrait.color = Color(0, 0, 0, 0)
    demo.portrait_letter.visible = false
    _skin_dialogue_box(demo.dialogue_box)
    _skin_header()
    _skin_button(demo.restart_button, GOLD, INK)
    demo.end_label.add_theme_color_override("font_outline_color", INK)
    demo.end_label.add_theme_constant_override("outline_size", 6)
    overlay = Control.new()
    overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
    overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
    demo.add_child(overlay)
    demo.scene_changed.connect(_on_scene_changed)
    demo.ending_reached.connect(_on_ending_reached)
    demo.flag_set.connect(_on_flag_set)
    demo.node_written.connect(_on_node_written)
    demo.choice_added.connect(_on_choice_added)
    demo.character_added.connect(_on_character_added)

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
    part.mouse_filter = Control.MOUSE_FILTER_IGNORE
    parent.add_child(part)
    return part

# Like _fit_part(), drawn behind the parent's own text.
func _backing(parent: Control, shape: MoldShape, style: MoldStyle) -> MoldPrimitiveControl:
    var part = _fit_part(parent, shape, style)
    part.show_behind_parent = true
    return part

func _shade(top: Color, bottom: Color, blend := MoldStyle.BlendMode.OPAQUE) -> MoldStyle:
    return MoldStyle.dual_directional(top, bottom, Vector3.UP, MoldStyle.GradientSpace.OBJECT, blend)

func _glow(color: Color, alpha: float) -> MoldStyle:
    return MoldStyle.dual_radial(Color(color, alpha), Color(color, 0.0), MoldStyle.BlendMode.TRANSPARENT)

# --- Motion ---
# Calls `step(t)` every frame, with t going from 0 to 1 once per `period`
# seconds, forever. The tween belongs to `owner`, so it stops when owner is freed.
func _loop(owner: Node, period: float, step: Callable) -> void:
    owner.create_tween().set_loops().tween_method(step, 0.0, 1.0, period)

func _wave(t: float, phase := 0.0) -> float:
    return sin((t + phase) * TAU)

# --- Backdrop: stormy night, the sea and the dark lighthouse ---
func _build_backdrop() -> void:
    backdrop = MoldUiLayer.new()
    backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
    demo.add_child(backdrop)
    demo.move_child(backdrop, 1) # Right above the flat background color.
    # Sky: darker overhead, a faint storm glow at the horizon.
    _add(MoldShape.rectangle(Vector2(STAGE_WIDTH, SEA_TOP)), _shade(Color(0.03, 0.05, 0.09), Color(0.12, 0.16, 0.25)), Vector2(STAGE_WIDTH * 0.5, SEA_TOP * 0.5), -3)
    for i in 14:
        var at = Vector2(rng.randf_range(250, STAGE_WIDTH - 20), rng.randf_range(20, 170))
        var star = _add(MoldShape.disc(rng.randf_range(0.8, 1.6)), MoldStyle.opaque(Color(0.85, 0.88, 1.0)), at, -2).control
        var phase = rng.randf()
        _loop(star, rng.randf_range(2.5, 4.5), func(t): star.modulate.a = 0.35 + 0.35 * _wave(t, phase))
    # Clouds drift slowly across, each wrapping around the stage.
    for i in 4:
        var cloud = MoldUiLayer.new()
        backdrop.add_child(cloud)
        var y = 40.0 + i * 22.0
        var tone = Color(0.16, 0.19, 0.27).lerp(NIGHT, i * 0.15)
        for puff in [[Vector2(-40, 6), Vector2(90, 26)], [Vector2(0, 0), Vector2(110, 36)], [Vector2(46, 8), Vector2(80, 22)]]:
            var handle = cloud.create(MoldShape.ellipse(puff[1]), MoldStyle.transparent(Color(tone, 0.75)))
            handle.set_position(puff[0])
        var offset = rng.randf()
        var span = STAGE_WIDTH + 240.0
        _loop(cloud, 70.0 + i * 18.0, func(t): cloud.position = Vector2(fposmod((t + offset) * span, span) - 120.0, y))
    # Rain: thin slanted streaks falling forever.
    for i in 36:
        var drop = _add(MoldShape.line_2d(Vector3(0, 0, 0), Vector3(-4, 14, 0), 1.2), MoldStyle.transparent(Color(0.6, 0.72, 0.9, 0.28)), Vector2.ZERO, 4).control
        var x = rng.randf_range(0, STAGE_WIDTH + 60)
        var offset = rng.randf()
        var fall = func(t: float):
            var s = fposmod(t + offset, 1.0)
            drop.position = Vector2(x - s * 60.0, -20.0 + s * (SEA_TOP + 110.0))
        _loop(drop, rng.randf_range(0.9, 1.3), fall)
    # Sea: full width, down behind the dialogue box; rows of crests roll in turn.
    var sea_depth = 648.0 - SEA_TOP
    _add(MoldShape.rectangle(Vector2(STAGE_WIDTH, sea_depth)), _shade(Color(0.05, 0.12, 0.2), Color(0.02, 0.04, 0.07)), Vector2(STAGE_WIDTH * 0.5, SEA_TOP + sea_depth * 0.5), -1)
    for row in 4:
        for i in 7:
            var wave_at = Vector2(80 + i * 118 + (row % 2) * 59, SEA_TOP + 12 + row * 20)
            if wave_at.x > STAGE_WIDTH - 30:
                wave_at.x -= 7 * 118
            var crest = _add(MoldShape.ellipse_rim(Vector2(44, 12), 2, PI * 0.5, PI), MoldStyle.transparent(Color(0.25, 0.42, 0.55, 0.9 - row * 0.15)), wave_at).control
            # Rows alternate direction; nearer rows swing wider.
            var swing = (6.0 + row * 2.0) * (1 if row % 2 == 0 else -1)
            var phase = i * 0.11 + row * 0.25
            var roll = func(t: float):
                crest.position = wave_at + Vector2(swing * _wave(t, phase), 1.5 * _wave(t, phase + 0.25))
            _loop(crest, 3.5 + row * 0.4, roll)
    _build_boat(Vector2(560, SEA_TOP + 26))
    # Cliff and tower.
    _add(MoldShape.ellipse(Vector2(240, 96)), _shade(Color(0.2, 0.21, 0.25), Color(0.08, 0.09, 0.11)), Vector2(118, SEA_TOP + 30), 1)
    var widths = [52.0, 46.0, 40.0, 34.0]
    for i in widths.size():
        var stripe = Color(0.85, 0.82, 0.76) if i % 2 == 0 else Color(0.62, 0.22, 0.2)
        _add(MoldShape.rectangle(Vector2(widths[i], 36), 0.05), _shade(stripe, stripe.darkened(0.3)), Vector2(118, SEA_TOP - 4 - i * 36), 2)
    _add(MoldShape.rectangle(Vector2(46, 8), 0.3), MoldStyle.opaque(Color(0.2, 0.2, 0.24)), Vector2(118, LAMP_AT.y + 20), 2)
    _add(MoldShape.rectangle_rim(Vector2(30, 26), 3, 0.1), MoldStyle.opaque(Color(0.2, 0.2, 0.24)), LAMP_AT, 3)
    # Mold's triangles point down by default; flip the roof.
    _add(MoldShape.regular_polygon(3, 22, 0.15), _shade(Color(0.72, 0.28, 0.24), Color(0.45, 0.15, 0.14)), Vector2(118, LAMP_AT.y - 22), 2).set_rotation(PI)
    lamp_glow = _add(MoldShape.disc(80), _glow(LAMP_LIGHT, 0.5), LAMP_AT, 3).control
    var glow = lamp_glow
    _loop(glow, 2.4, func(t): glow.scale = Vector2.ONE * (1.0 + 0.1 * _wave(t)))
    # The beam turns around the tower: squash it through zero width to fake the rotation.
    lamp_beam = _add(MoldShape.ellipse(Vector2(640, 28)), _glow(LAMP_LIGHT, 0.35), LAMP_AT, 3).control
    var beam = lamp_beam
    # Keep a sliver of width: a zero scale makes a singular transform.
    _loop(beam, 6.0, func(t): beam.scale.x = signf(cos(t * TAU)) * maxf(absf(cos(t * TAU)), 0.03))
    lamp_core = _add(MoldShape.disc(9), MoldStyle.opaque(Color(0.25, 0.25, 0.3)), LAMP_AT, 4)
    lamp_glow.modulate.a = 0.0
    lamp_beam.modulate.a = 0.0

func _add(shape: MoldShape, style: MoldStyle, position: Vector2, order := 0) -> MoldUiHandle:
    var handle = backdrop.create(shape, style, order)
    handle.set_position(position)
    return handle

# A small boat out on the water, rocking with the swell, its lantern glowing.
func _build_boat(at: Vector2) -> void:
    var boat = MoldUiLayer.new()
    boat.position = at
    backdrop.add_child(boat)
    var wood = _shade(Color(0.42, 0.3, 0.2), Color(0.22, 0.15, 0.1))
    boat.create(MoldShape.ellipse(Vector2(48, 14), PI * 1.5, PI), wood).set_position(Vector2(0, 0))
    boat.create(MoldShape.line_2d(Vector3(0, 0, 0), Vector3(0, -26, 0), 2), MoldStyle.opaque(Color(0.3, 0.24, 0.2))).set_position(Vector2(-4, 0))
    boat.create(MoldShape.regular_polygon(3, 10, 0.1), MoldStyle.opaque(Color(0.75, 0.72, 0.66)), 1).set_position(Vector2(3, -14))
    var lantern = boat.create(MoldShape.disc(9), _glow(LAMP_LIGHT, 0.6), 2).control
    lantern.position = Vector2(-4, -26)
    boat.create(MoldShape.disc(2), MoldStyle.opaque(LAMP_LIGHT), 3).set_position(Vector2(-4, -26))
    var rock = func(t: float):
        boat.position = at + Vector2(6.0 * _wave(t), 2.0 * _wave(t * 2.0))
        boat.rotation = 0.08 * _wave(t, 0.25)
        lantern.modulate.a = 0.7 + 0.3 * _wave(t * 3.0)
    _loop(boat, 5.0, rock)

func _set_lamp_lit(lit: bool) -> void:
    var state = 1 if lit else 0
    if state == lamp_lit:
        return
    var first = lamp_lit == -1
    lamp_lit = state
    if first:
        lamp_core.set_style(MoldStyle.opaque(LAMP_LIGHT if lit else Color(0.25, 0.25, 0.3)))
        lamp_glow.modulate.a = float(state)
        lamp_beam.modulate.a = float(state)
        return
    var light = func():
        lamp_core.set_style(MoldStyle.opaque(LAMP_LIGHT if lit else Color(0.25, 0.25, 0.3)))
        var tween = lamp_glow.create_tween().set_parallel().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
        tween.tween_property(lamp_glow, "modulate:a", float(state), 0.6 if lit else 0.4)
        tween.tween_property(lamp_beam, "modulate:a", float(state), 0.9 if lit else 0.4)
        if lit:
            # The lamp catches: a flash ring, then sparks drift off the lamp room.
            var at = _overlay_point(backdrop, LAMP_AT)
            _ring(at, LAMP_LIGHT, 5.0)
            _burst(at, LAMP_LIGHT)
            _sparks(at, LAMP_LIGHT, 14, 120.0, 60.0, 0.8, 2.0)
    _queue(0.5 if lit else 0.2, light)

# --- Speaker bust ---
func _show_speaker(speaker_id: String, speaker: Dictionary) -> void:
    if speaker_id == shown_speaker:
        return
    shown_speaker = speaker_id
    # The old bust sinks and fades while the new one rises in.
    if bust_layer:
        var old = bust_layer
        var out = old.create_tween().set_parallel().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
        out.tween_property(old, "position:y", 18.0, 0.25)
        out.tween_property(old, "modulate:a", 0.0, 0.25)
        out.chain().tween_callback(old.queue_free)
        bust_layer = null
    if speaker.get("name", "") == "":
        return
    bust_layer = _make_layer(demo.portrait)
    bust_layer.show_behind_parent = false
    # Breathe from the bottom edge, where the shoulders rest.
    bust_layer.pivot_offset = Vector2(PORTRAIT_SIZE.x * 0.5, PORTRAIT_SIZE.y)
    var layer = bust_layer
    _loop(layer, 4.0, func(t): layer.scale = Vector2(1.0, 1.0 + 0.015 * _wave(t)))
    _draw_bust(layer, speaker_id, Color.html(speaker["color"]))
    layer.modulate.a = 0.0
    # A WeakRef, because the speaker may change again before this runs and free the layer.
    var layer_ref = weakref(layer)
    var enter = func():
        var entering = layer_ref.get_ref()
        if entering == null:
            return
        var tween = entering.create_tween().set_parallel().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
        tween.tween_property(entering, "position:y", 0.0, 0.35).from(16.0)
        tween.tween_property(entering, "modulate:a", 1.0, 0.25)
    _queue(0.15, enter)

func _bust(layer: MoldUiLayer, shape: MoldShape, style: MoldStyle, at: Vector2, order: int) -> MoldUiHandle:
    var handle = layer.create(shape, style, order)
    handle.set_position(at)
    return handle

func _draw_bust(layer: MoldUiLayer, speaker_id: String, color: Color) -> void:
    var mid = PORTRAIT_SIZE.x * 0.5
    var head = Vector2(mid, 92)
    var hair = color.darkened(0.55)
    _bust(layer, MoldShape.disc(84), _glow(color, 0.3), Vector2(mid, 100), 0)
    # Shoulders: the upper half of an ellipse resting on the portrait's bottom edge.
    _bust(layer, MoldShape.ellipse(Vector2(150, 120), PI * 0.5, PI), _shade(color, color.darkened(0.6)), Vector2(mid, PORTRAIT_SIZE.y), 1)
    _bust(layer, MoldShape.rectangle(Vector2(24, 20), 0.4), MoldStyle.opaque(color.darkened(0.25)), Vector2(mid, 130), 1)
    match speaker_id:
        "mira":
            # A bun of hair behind the head and a scarf at the throat.
            _bust(layer, MoldShape.disc(20), _shade(hair.lightened(0.15), hair.darkened(0.2)), head + Vector2(24, -28), 2)
            _bust(layer, MoldShape.ellipse(Vector2(56, 16)), _shade(GOLD.lightened(0.2), GOLD.darkened(0.3)), Vector2(mid, 138), 3)
        "tobin":
            # A fisherman's rain hat with a wide brim.
            _bust(layer, MoldShape.disc(30, PI * 0.5, PI), _shade(Color(0.98, 0.85, 0.35), Color(0.8, 0.6, 0.15)), head + Vector2(0, -12), 5)
            _bust(layer, MoldShape.ellipse(Vector2(104, 14)), _shade(Color(0.98, 0.85, 0.35), Color(0.75, 0.55, 0.12)), head + Vector2(0, -14), 5)
    _bust(layer, MoldShape.disc(38), _shade(color.lightened(0.4), color.darkened(0.05)), head, 3)
    _bust(layer, MoldShape.disc_rim(38, 3), MoldStyle.opaque(color.lightened(0.6)), head, 4)
    if speaker_id != "tobin":
        # Hair: the top of the head.
        _bust(layer, MoldShape.disc(38, PI * 0.525, PI * 0.95), _shade(hair.lightened(0.1), hair), head + Vector2(0, -6), 4)
    for side in [-1, 1]:
        var eye = _bust(layer, MoldShape.disc(4), MoldStyle.opaque(INK), head + Vector2(13 * side, 4), 6).control
        # Blink once near the end of each cycle.
        _loop(eye, 3.7, func(t): eye.scale.y = 0.15 if t > 0.94 else 1.0)

# --- Dialogue box ---
func _skin_dialogue_box(box: PanelContainer) -> void:
    # Keep the content margins, drop the flat panel, and draw a Mold panel behind the text.
    const MARGIN = 16
    var empty = StyleBoxEmpty.new()
    empty.set_content_margin_all(MARGIN)
    box.add_theme_stylebox_override("panel", empty)
    # PanelContainer fits children to its content area, so a plain Control holds
    # the panel and pushes it back out over the margins.
    var holder = Control.new()
    holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
    box.add_child(holder)
    box.move_child(holder, 0)
    var frame = Control.new()
    frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
    frame.set_anchors_preset(Control.PRESET_FULL_RECT)
    frame.set_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, -MARGIN)
    holder.add_child(frame)
    _fit_part(frame, MoldShape.rectangle(Vector2(100, 100), 0.08), _shade(Color(0.07, 0.1, 0.17, 0.95), Color(0.02, 0.03, 0.06, 0.95), MoldStyle.BlendMode.TRANSPARENT))
    box_rim = _fit_part(frame, MoldShape.rectangle_rim(Vector2(100, 100), 1.5, 0.08), MoldStyle.transparent(Color(GOLD, 0.55)))
    # The gold rim glows softly while the story waits on the reader.
    var rim = box_rim
    _loop(rim, 3.0, func(t): rim.modulate.a = 0.75 + 0.25 * _wave(t))
    # A gold diamond on each top corner.
    for corner in [Control.PRESET_TOP_LEFT, Control.PRESET_TOP_RIGHT]:
        var pin = MoldUiLayer.new()
        pin.set_anchors_preset(corner)
        frame.add_child(pin)
        pin.create(MoldShape.regular_polygon(4, 7, 0.2), MoldStyle.dual_radial(GOLD.lightened(0.3), GOLD.darkened(0.3)))

# The speaker name sits on a pill in the speaker's colour; the AI tag gets a violet outline.
func _skin_header() -> void:
    var speaker: Label = demo.speaker_label
    speaker.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
    speaker.add_theme_font_size_override("font_size", 17)
    speaker.add_theme_stylebox_override("normal", _pill_margins(14, 2))
    name_plate = _backing(speaker, MoldShape.rectangle(Vector2(100, 100), 1.0), MoldStyle.opaque(GOLD))
    var tag: Label = demo.author_tag
    tag.add_theme_stylebox_override("normal", _pill_margins(10, 1))
    _backing(tag, MoldShape.rectangle(Vector2(100, 100), 1.0), MoldStyle.transparent(Color(AI_VIOLET, 0.15)))
    _backing(tag, MoldShape.rectangle_rim(Vector2(100, 100), 1.5, 1.0), MoldStyle.opaque(AI_VIOLET))

func _pill_margins(x: float, y: float) -> StyleBoxEmpty:
    var empty = StyleBoxEmpty.new()
    empty.content_margin_left = x
    empty.content_margin_right = x
    empty.content_margin_top = y
    empty.content_margin_bottom = y
    return empty

# --- Scene state ---
# Called from _refresh_ui(). Cheap and idempotent: only changes start motion.
func update_scene(_node_id: String, node: Dictionary, speaker: Dictionary) -> void:
    demo.portrait.color = Color(0, 0, 0, 0)
    _show_speaker(node["speaker"], speaker)
    if speaker.get("name", "") != "":
        var color = Color.html(speaker["color"])
        name_plate.set_style(_shade(color.lightened(0.15), color.darkened(0.25)))
        demo.speaker_label.add_theme_color_override("font_color", INK)
    _set_lamp_lit(node["choices"].is_empty())

# The demo hides new text and asks the skin to type it out, so the text waits
# for the transition before it.
func reveal_text(label: RichTextLabel, duration: float) -> void:
    label.visible_ratio = 0.0
    # The name plate fades in whole; typing it would show an empty pill first.
    var speaker = demo.speaker_label
    speaker.modulate.a = 0.0
    var type = func():
        label.create_tween().tween_property(label, "visible_ratio", 1.0, duration)
        speaker.create_tween().tween_property(speaker, "modulate:a", 1.0, 0.2)
    _queue(0.35, type)

# --- Choices ---
# `view` is the demo's ChoiceView button (see _make_choice_slot() in the demo).
# It sits alone in a slot, so the whole choice, text included, can move freely.
# Views persist while the scene is shown: update_choice() repaints them and
# release_choice() is called when the choice leaves.
func decorate_choice(view: Button, _choice: Dictionary, reason: String) -> void:
    for state in ["normal", "hover", "pressed", "disabled", "focus"]:
        view.add_theme_stylebox_override(state, StyleBoxEmpty.new())
    for state in ["font_color", "font_hover_color", "font_pressed_color", "font_disabled_color"]:
        view.add_theme_color_override(state, Color.WHITE)
    var face = _backing(view, MoldShape.rectangle(Vector2(100, 100), 0.35), MoldStyle.opaque(Color.BLACK))
    var rim = _backing(view, MoldShape.rectangle_rim(Vector2(100, 100), 1.5, 0.35), MoldStyle.opaque(Color.BLACK))
    view.set_meta("face", face)
    view.set_meta("rim", rim)
    # The number becomes a gem on the left.
    var number: Label = view.get_node("Content/Number")
    number.text = number.text.trim_suffix(".")
    number.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    number.add_theme_font_size_override("font_size", 13)
    var gem = MoldUiLayer.new()
    gem.set_anchors_preset(Control.PRESET_CENTER)
    gem.show_behind_parent = true
    number.add_child(gem)
    view.set_meta("gem", [gem.create(MoldShape.regular_polygon(4, 12, 0.25), MoldStyle.opaque(GOLD)), gem.create(MoldShape.regular_polygon_rim(4, 12, 1.5, 0.25), MoldStyle.opaque(INK), 1)])
    var text: Label = view.get_node("Content/Text")
    text.add_theme_font_size_override("font_size", 16)
    # The reason a choice is closed sits on a small pill at the right.
    var status: Label = view.get_node("Content/Status")
    status.add_theme_stylebox_override("normal", _pill_margins(10, 1))
    status.size_flags_vertical = Control.SIZE_SHRINK_CENTER
    view.set_meta("tag_fill", _backing(status, MoldShape.rectangle(Vector2(100, 100), 1.0), MoldStyle.transparent(Color(AI_VIOLET, 0.12))))
    view.set_meta("tag", _backing(status, MoldShape.rectangle_rim(Vector2(100, 100), 1.2, 1.0), MoldStyle.opaque(AI_VIOLET)))
    _paint_choice(view, reason)
    # Grow from the left edge only: the hovered choice still covers its resting
    # rect, so the mouse cannot slip off it and make the hover flicker.
    view.mouse_entered.connect(func():
        if view.has_meta("flying") or view.disabled:
            return
        rim.set_style(MoldStyle.opaque(Color(1.0, 0.95, 0.75)))
        face.self_modulate = Color(1.3, 1.25, 1.15)
        view.z_index = 1
        _ease(view, 1.02))
    view.mouse_exited.connect(func():
        if view.has_meta("flying"):
            return
        _paint_choice(view, view.get_meta("reason"))
        face.self_modulate = Color.WHITE
        view.z_index = 0
        _ease(view, 1.0))
    view.button_down.connect(func(): face.self_modulate = Color(0.85, 0.85, 0.85))
    view.resized.connect(func(): view.pivot_offset = Vector2(0, view.size.y * 0.5))
    # Each new choice deals in after the text starts; one the AI just added flips in.
    var slot = view.get_parent()
    var new_from_ai = added == [slot.get_meta("scene"), slot.get_meta("index")]
    view.modulate.a = 0.0
    view.mouse_filter = Control.MOUSE_FILTER_IGNORE
    # Weak: the reader may move on (and this view be freed) before its turn comes.
    _queue(0.16 if new_from_ai else 0.08, _deal_choice.bind(weakref(view), "new choice" if new_from_ai else ""))

func update_choice(view: Button, _choice: Dictionary, reason: String) -> void:
    var opened = view.get_meta("reason") != "" and reason == ""
    _paint_choice(view, reason)
    if opened:
        # The AI wrote the scene this choice leads to: it flips over, now open.
        _queue(0.3, _deal_choice.bind(weakref(view), "new scene"))

# The choice left the screen. The one the reader took lifts and fades up into
# the text box; the others drop away.
func release_choice(view: Button) -> void:
    var slot = view.get_parent()
    var picked = chosen == [slot.get_meta("scene"), slot.get_meta("index")]
    var from = _lift_out(view)
    var tween = view.create_tween().set_parallel()
    if picked:
        view.get_meta("rim").set_style(MoldStyle.opaque(Color(1.0, 0.95, 0.75)))
        view.get_meta("face").self_modulate = Color(1.5, 1.35, 1.1)
        _sparks(from + Vector2(28, view.size.y * 0.5), GOLD, 10, 140.0, 80.0, 0.5, 2.0)
        tween.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
        tween.tween_property(view, "position:y", from.y - 34, 0.4)
        tween.tween_property(view, "modulate:a", 0.0, 0.25).set_delay(0.15)
        # The next scene waits for this one to lift away.
        busy_until = maxf(busy_until, _now() + 0.3)
    else:
        tween.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
        tween.tween_property(view, "position:y", from.y + 24, 0.25)
        tween.tween_property(view, "modulate:a", 0.0, 0.2)
    tween.chain().tween_callback(view.queue_free)

func _paint_choice(view: Button, reason: String) -> void:
    view.set_meta("reason", reason)
    var open = reason == ""
    var tint = Color(0.16, 0.2, 0.3) if open else Color(0.1, 0.11, 0.15)
    view.get_meta("face").set_style(_shade(tint.lightened(0.12), tint.darkened(0.35)))
    view.get_meta("rim").set_style(MoldStyle.opaque(Color(GOLD, 0.85) if open else Color(0.3, 0.3, 0.36)))
    var gem: Array = view.get_meta("gem")
    var stone = GOLD if open else GOLD.darkened(0.6)
    gem[0].set_style(MoldStyle.dual_radial(stone.lightened(0.3), stone.darkened(0.3)))
    view.get_node("Content/Number").add_theme_color_override("font_color", INK)
    view.get_node("Content/Text").modulate.a = 1.0
    view.get_node("Content/Text").add_theme_color_override("font_color", Color(0.95, 0.93, 0.88) if open else Color(0.55, 0.56, 0.62))
    # Unwritten scenes are the AI's to write: violet. A missing flag is plain grey.
    var waiting_on_ai = reason == "not written yet"
    var status: Label = view.get_node("Content/Status")
    status.add_theme_color_override("font_color", AI_VIOLET if waiting_on_ai else Color(0.6, 0.62, 0.68))
    var tag_color = AI_VIOLET if waiting_on_ai else Color(0.45, 0.47, 0.55)
    view.get_meta("tag").set_style(MoldStyle.opaque(tag_color))
    view.get_meta("tag_fill").set_style(MoldStyle.transparent(Color(tag_color, 0.12)))

# Deals a choice in: it rises into place, or, with a `note` (the AI's work), it
# flips over with sparks and the note floats up.
func _deal_choice(view_ref: WeakRef, note: String) -> void:
    var view = view_ref.get_ref()
    if view == null or view.has_meta("flying"):
        return
    view.mouse_filter = Control.MOUSE_FILTER_STOP
    var tween = view.create_tween().set_parallel().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(view, "modulate:a", 1.0, 0.2)
    if note != "":
        view.pivot_offset = view.size * 0.5
        tween.tween_property(view, "scale:y", 1.0, 0.35).from(0.03)
        var at = _point_of(view)
        _sparks(at, AI_VIOLET, 10, 160.0, 60.0, 0.5, 2.0)
        _sparks(at, GOLD, 8, 220.0, 80.0, 0.5, 2.0)
        _float_text(at + Vector2(view.size.x * 0.3, -10), note, AI_VIOLET, 16)
        tween.chain().tween_callback(func(): view.pivot_offset = Vector2(0, view.size.y * 0.5))
    else:
        tween.tween_property(view, "position:y", 0.0, 0.3).from(16.0)

func _ease(view: Control, size: float) -> void:
    view.create_tween().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT).tween_property(view, "scale", Vector2.ONE * size, 0.12)

# Moves a control out of its parent into the overlay, at the same place on
# screen, and returns that place. It stops taking input.
func _lift_out(control: Control) -> Vector2:
    control.set_meta("flying", true)
    var from = _point_of(control, Vector2.ZERO)
    var size = control.size
    control.scale = Vector2.ONE
    if control is BaseButton:
        control.disabled = true
    control.mouse_filter = Control.MOUSE_FILTER_IGNORE
    control.reparent(overlay)
    control.set_anchors_preset(Control.PRESET_TOP_LEFT)
    control.size = size
    control.position = from
    return from

# --- Sidebar chips ---
# `chip` is a Label in the demo's Flags or Not written row (see _sync_chips()).
func decorate_chip(chip: Label, kind: String) -> void:
    chip.add_theme_stylebox_override("normal", _pill_margins(9, 1))
    if kind == "flag":
        chip.add_theme_color_override("font_color", INK)
        _backing(chip, MoldShape.rectangle(Vector2(100, 100), 1.0), _shade(GOLD.lightened(0.15), GOLD.darkened(0.2)))
    else:
        # A scene nobody has written yet: a hollow violet pill, waiting for the AI.
        chip.add_theme_color_override("font_color", AI_VIOLET)
        _backing(chip, MoldShape.rectangle(Vector2(100, 100), 1.0), MoldStyle.transparent(Color(AI_VIOLET, 0.12)))
        _backing(chip, MoldShape.rectangle_rim(Vector2(100, 100), 1.2, 1.0), MoldStyle.opaque(AI_VIOLET))
    # Containers reset a chip's scale and position, so it arrives by fading and glowing in.
    chip.modulate = Color(1.6, 1.5, 1.2, 0.0)
    chip.create_tween().tween_property(chip, "modulate", Color.WHITE, 0.45).set_delay(0.1)

# The chip left its row: the skin owns it now and frees it when done.
func release_chip(chip: Label, kind: String) -> void:
    var from = _lift_out(chip)
    var center = from + chip.size * 0.5
    chip.pivot_offset = chip.size * 0.5
    var tween = chip.create_tween().set_parallel().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
    if kind == "missing":
        # Written: the outline fills with light and pops.
        _ring(center, AI_VIOLET, 3.0)
        _sparks(center, GOLD, 10, 120.0, 40.0, 0.5, 2.0)
        tween.tween_property(chip, "scale", Vector2.ONE * 1.5, 0.35)
        tween.tween_property(chip, "modulate", Color(1.6, 1.5, 1.2, 0.0), 0.35)
    else:
        tween.tween_property(chip, "position:y", from.y + 14, 0.25)
        tween.tween_property(chip, "modulate:a", 0.0, 0.25)
    tween.chain().tween_callback(chip.queue_free)

func _find_chip(flow: Control, chip_name: String) -> Control:
    for chip in flow.get_children():
        if chip.get_meta("chip", "") == chip_name:
            return chip
    return null

# --- Buttons ---
# A Mold pill behind the button text. Returns the face, for effects.
func _skin_button(btn: Button, color: Color, text_color: Color) -> Control:
    for state in ["normal", "hover", "pressed", "disabled", "focus"]:
        var empty = _pill_margins(22, 8)
        btn.add_theme_stylebox_override(state, empty)
    for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
        btn.add_theme_color_override(state, text_color)
    var face = _backing(btn, MoldShape.rectangle(Vector2(100, 100), 1.0), _shade(color.lightened(0.2), color.darkened(0.35)))
    _backing(btn, MoldShape.rectangle_rim(Vector2(100, 100), 1.5, 1.0), MoldStyle.opaque(color.lightened(0.45)))
    btn.mouse_entered.connect(func(): btn.create_tween().tween_property(face, "self_modulate", Color(1.25, 1.25, 1.25), 0.12))
    btn.mouse_exited.connect(func(): btn.create_tween().tween_property(face, "self_modulate", Color.WHITE, 0.12))
    btn.button_down.connect(func(): face.self_modulate = Color(0.8, 0.8, 0.8))
    btn.button_up.connect(func(): face.self_modulate = Color(1.25, 1.25, 1.25))
    return face

# --- Effect timeline ---
# Runs `action` once the effects queued before it have started, then holds
# the timeline for `duration` seconds.
func _queue(duration: float, action: Callable) -> void:
    var now = _now()
    var start = clampf(busy_until, now, now + MAX_BACKLOG)
    busy_until = start + duration
    if start <= now:
        # Wait for the redraw and layout the event triggered, so positions are current.
        action.call_deferred()
    else:
        overlay.create_tween().tween_callback(action).set_delay(start - now)

func _now() -> float:
    return Time.get_ticks_msec() / 1000.0

# Converts a control's point (anchor 0..1 inside its rect) to overlay space.
func _point_of(control: Control, anchor := Vector2(0.5, 0.5)) -> Vector2:
    var rect = control.get_global_rect()
    return overlay.get_global_transform().affine_inverse() * (rect.position + rect.size * anchor)

# Converts a point in `control`'s own space to overlay space.
func _overlay_point(control: Control, local: Vector2) -> Vector2:
    return overlay.get_global_transform().affine_inverse() * (control.get_global_transform() * local)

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
    layer.create(MoldShape.disc(16), _glow(color, 0.9))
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

# A dark veil that flashes over the stage and lifts: a cut to another scene.
func _veil(duration := 0.45) -> void:
    var veil = _fit_part(overlay, MoldShape.rectangle(Vector2(100, 100)), MoldStyle.transparent(Color(INK, 0.85)))
    var tween = veil.create_tween()
    tween.tween_property(veil, "modulate:a", 0.0, duration).from(1.0).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
    tween.tween_callback(veil.queue_free)

# --- Text animation ---
# Tints a UI control and lets it fade back, so a changed stat catches the eye.
func _flash_label(label: CanvasItem, color: Color) -> void:
    label.create_tween().tween_property(label, "modulate", Color.WHITE, 0.5).from(Color.WHITE.lerp(color, 0.8) * 1.3)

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
func _banner(at: Vector2, text: String, color: Color, font_size := 22, hold := 0.9) -> void:
    var label = _rise_label("[font_size=%d][color=#%s]%s[/color][/font_size]" % [font_size, color.to_html(false), text])
    label.size = Vector2(400, 0)
    overlay.add_child(label)
    label.position = at - Vector2(200, font_size * 0.7)
    var tween = label.create_tween()
    tween.tween_interval(hold)
    tween.tween_property(label, "modulate:a", 0.0, 0.3)
    tween.tween_callback(label.queue_free)

# A full-width title over a dark veil, with rules that open from the middle.
func _title_card(kicker: String, title: String, color: Color, hold := 0.8) -> void:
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

# A word that pops, rises and fades.
func _float_text(at: Vector2, text: String, color: Color, font_size := 18) -> void:
    var label = Label.new()
    label.text = text
    label.add_theme_font_size_override("font_size", font_size)
    label.add_theme_color_override("font_color", color)
    label.add_theme_color_override("font_outline_color", INK)
    label.add_theme_constant_override("outline_size", 6)
    label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    overlay.add_child(label)
    # Step sideways so quick events do not stack on one spot.
    float_count += 1
    var label_size = label.get_minimum_size()
    var start = at - label_size * 0.5 + Vector2((float_count % 3 - 1) * 18, 0)
    label.position = start
    label.pivot_offset = label_size * 0.5
    var tween = label.create_tween().set_parallel()
    tween.tween_property(label, "scale", Vector2.ONE, 0.2).from(Vector2.ONE * 1.8).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(label, "position:y", start.y - 40, 0.7).set_delay(0.08).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
    tween.tween_property(label, "modulate:a", 0.0, 0.3).set_delay(0.45)
    tween.chain().tween_callback(label.queue_free)

# --- Story events ---
func _on_scene_changed(_from_id: String, _to_id: String, how: String, choice_index: int) -> void:
    chosen = [_from_id, choice_index] if how == "choice" else []
    added = []
    match how:
        "choice":
            # The box rim catches the light as the page turns.
            _queue(0.0, func(): box_rim.create_tween().tween_property(box_rim, "self_modulate", Color.WHITE, 0.5).from(Color(1.8, 1.6, 1.2)))
        "jump":
            _queue(0.25, _veil)
        "reset":
            _queue(1.2, func(): _title_card("The story begins again", "A New Night", GOLD))

func _on_ending_reached(node_id: String) -> void:
    var title = node_id.trim_prefix("end_").replace("_", " ").capitalize()
    _queue(1.3, func(): _title_card("An ending", title, LAMP_LIGHT, 0.9))
    # The end row waits for the title card.
    var row: Control = demo.end_row
    row.modulate.a = 0.0
    _queue(0.0, func(): row.create_tween().tween_property(row, "modulate:a", 1.0, 0.3))

func _on_flag_set(flag: String) -> void:
    var noted = func():
        var chip = _find_chip(demo.flag_chips, flag)
        if chip == null:
            return
        var at = _point_of(chip)
        _ring(at, GOLD, 3.0)
        _sparks(at, GOLD, 8, 90.0, -60.0, 0.6, 2.0)
        _float_text(at + Vector2(0, -6), "+ %s" % flag, GOLD, 15)
    _queue(0.2, noted)

func _on_node_written(node_id: String, is_new: bool) -> void:
    var wrote = func():
        _flash_label(demo.nodes_value, AI_VIOLET)
        # An agent often writes several scenes in a row: step each banner down
        # while the ones before it are still showing.
        var now = _now()
        write_row = write_row + 1 if now < write_rows_until else 0
        write_rows_until = now + 1.3
        _banner(Vector2(STAGE_WIDTH * 0.5, 84 + (write_row % 4) * 28), "AI %s “%s”" % ["wrote" if is_new else "rewrote", node_id], AI_VIOLET, 20, 1.0)
        if node_id == demo.current_id and not is_new:
            # The reader's own scene was rewritten: type it out again.
            _flash_label(demo.dialogue_box, AI_VIOLET)
            var label: RichTextLabel = demo.text_label
            label.visible_ratio = 0.0
            label.create_tween().tween_property(label, "visible_ratio", 1.0, 0.01 * label.text.length())
    _queue(0.2, wrote)

func _on_choice_added(node_id: String, choice_index: int) -> void:
    added = [node_id, choice_index]

func _on_character_added(char_id: String) -> void:
    var person: Dictionary = demo.characters[char_id]
    var color = Color.html(person["color"])
    var meet = func():
        var at = Vector2(STAGE_WIDTH * 0.5, 120)
        _ring(at, color, 6.0)
        _sparks(at, color, 14, 160.0, 40.0, 0.7, 2.5)
        _banner(at, "New character: %s" % person["name"], color, 24, 1.0)
    _queue(0.4, meet)
