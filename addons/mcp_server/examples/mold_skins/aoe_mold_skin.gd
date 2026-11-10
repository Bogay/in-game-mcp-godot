extends RefCounted

# Mold visuals for aoe_demo. Loaded only through mold_skins.gd when MoldGodot
# is installed; see that file for the rules.
#
# Each entity gets one layer with its static body, created when the demo
# reports it (resource_spawned, building_placed, unit_spawned). The entity's
# own _draw() keeps the dynamic overlays (selection, bars, tools).
#
# The game runs in real time, so effects fire at once where the event
# happens; there is no effect timeline. A cap on live effects keeps a big
# fight cheap: past it, new effects are skipped.

const MAX_FX = 48 # Live effect nodes in the overlay.
const MAX_FLOATS = 10 # Live floating texts; the first thing to drop in a busy moment.
const INTRO_DELAY = 0.7 # Seconds. The opening title card plays before the map pops in.

const GOLD = Color(0.96, 0.77, 0.42)
const HURT_RED = Color(0.95, 0.42, 0.38)
const INK = Color(0.05, 0.04, 0.08)
const DIM_TEXT = Color(0.72, 0.72, 0.78) # Orders that could not be carried out.
const INFO_TEXT = Color(0.9, 0.92, 0.98)

const OUTLINE = Color(0.1, 0.1, 0.12)
const STONE = Color(0.52, 0.53, 0.57)
const WOOD = Color(0.55, 0.4, 0.27)
const STEEL = Color(0.74, 0.76, 0.82)
const DUST = Color(0.78, 0.68, 0.5)
const LEAF = Color(0.35, 0.7, 0.38)

# One colour per resource, for deposits, icons and depletion puffs.
const RESOURCE_COLORS = {
    "food": Color(0.96, 0.7, 0.86),
    "wood": Color(0.84, 0.64, 0.42),
    "gold": GOLD,
}

# Distance from a building's centre to its bottom edge, where it rises from.
const BUILDING_BASE = { "town_center": 32.0, "barracks": 24.0, "house": 16.0 }

# Characters rise into place one after another: [rise]text[/rise].
class RiseFx extends RichTextEffect:
    var bbcode = "rise"

    func _process_custom_fx(fx: CharFXTransform) -> bool:
        var t = clampf((fx.elapsed_time - fx.relative_index * 0.035) / 0.3, 0.0, 1.0)
        fx.offset = Vector2(0, (1.0 - ease(t, 0.3)) * 18.0)
        fx.color.a *= t
        return true

var demo: Node2D
var overlay: Control # Above the map and the sidebar: pings, sparks, numbers, titles.
var intro: bool = false # True while the starting entities spawn.
var intro_count: int = 0
var float_count: int = 0 # Live floating texts.
var float_step: int = 0
var rng := RandomNumberGenerator.new() # Visual randomness only; the game keeps its own.

func setup(game: Node2D) -> void:
    demo = game
    _build_ground()
    overlay = Control.new()
    overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
    overlay.size = Vector2(demo.screen_width, demo.screen_height)
    demo.add_child(overlay)
    _skin_sidebar()
    demo.resource_spawned.connect(_on_resource_spawned)
    demo.building_placed.connect(_on_building_placed)
    demo.unit_spawned.connect(_on_unit_spawned)
    demo.building_completed.connect(_on_building_completed)
    demo.attack_landed.connect(_on_attack_landed)
    demo.entity_destroyed.connect(_on_entity_destroyed)
    demo.resource_depleted.connect(_on_resource_depleted)
    demo.resource_deposited.connect(_on_resource_deposited)
    demo.unit_queued.connect(_on_unit_queued)
    demo.order_failed.connect(_on_order_failed)
    demo.command_issued.connect(_on_command_issued)
    # The demo spawns the starting map right after setup, in this frame.
    intro = true
    _end_intro.call_deferred()
    _title_card("Human  ·  Agent 1  ·  Agent 2", "Skirmish", GOLD, 0.5)

func _end_intro() -> void:
    intro = false

# --- Shared helpers ---
func _body_layer(entity: Node2D) -> MoldUiLayer:
    var layer = MoldUiLayer.new()
    layer.show_behind_parent = true
    entity.add_child(layer)
    entity.mold_body = layer
    return layer

# A soft shadow under an entity. It does not bob with the body.
func _shadow(entity: Node2D, size: Vector2, y: float) -> void:
    var layer = MoldUiLayer.new()
    layer.show_behind_parent = true
    entity.add_child(layer)
    _put(layer, MoldShape.ellipse(size), MoldStyle.transparent(Color(INK, 0.28)), Vector2(0, y))

# Mold's regular polygons point down by default; rotate them with `rotation`.
const POINT_UP = PI
const POINT_RIGHT = -PI * 0.5

func _put(layer: MoldUiLayer, shape: MoldShape, style: MoldStyle, position: Vector2, order := 0, rotation := 0.0) -> MoldUiHandle:
    var handle = layer.create(shape, style, order)
    handle.set_position(position)
    if rotation != 0.0:
        handle.set_rotation(rotation)
    return handle

# Vertical gradient. On a UI canvas, +Y of the gradient direction runs down the screen.
func _shade(top: Color, bottom: Color) -> MoldStyle:
    return MoldStyle.dual_directional(top, bottom, Vector3.UP, MoldStyle.GradientSpace.OBJECT)

func _team(player_id: int) -> Color:
    return demo.players[player_id]["color"] if demo.players.has(player_id) else STONE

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

# --- Motion ---
# Calls `step(t)` every frame, with t going from 0 to 1 once per `period`
# seconds, forever. The tween belongs to `owner`, so it stops when owner is freed.
func _loop(owner: Node, period: float, step: Callable) -> void:
    owner.create_tween().set_loops().tween_method(step, 0.0, 1.0, period)

func _wave(t: float, phase := 0.0) -> float:
    return sin((t + phase) * TAU)

# Spread entities over the cycle so they do not all move in step.
func _phase_of(id: int) -> float:
    return fposmod(id * 0.618, 1.0)

# New entities pop in. The starting map waits for the title card, one after another.
func _arrive(entity: Node2D) -> float:
    var delay = 0.0
    if intro:
        delay = INTRO_DELAY + intro_count * 0.012
        intro_count += 1
    entity.scale = Vector2.ONE * 0.03 # Never exactly 0: a zero scale is a singular transform.
    var tween = entity.create_tween().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(entity, "scale", Vector2.ONE, 0.3).set_delay(delay)
    return delay

# --- Ground ---
func _build_ground() -> void:
    # Grass patches, tufts and a few flowers, drawn once behind the grid.
    var ground = MoldUiLayer.new()
    ground.show_behind_parent = true
    demo.add_child(ground)
    demo.move_child(ground, 1) # Right above the flat grass colour.
    var scatter = RandomNumberGenerator.new()
    scatter.seed = 7 # The same meadow every run.
    var area = Vector2(demo.play_area_width, demo.screen_height)
    for i in 16:
        var light = i % 2 == 0
        var tint = Color(0.3, 0.45, 0.22, 0.22) if light else Color(0.1, 0.18, 0.08, 0.22)
        var size = Vector2(scatter.randf_range(90, 220), scatter.randf_range(50, 120))
        _put(ground, MoldShape.ellipse(size), MoldStyle.dual_radial(tint, Color(tint, 0.0), MoldStyle.BlendMode.TRANSPARENT), Vector2(scatter.randf() * area.x, scatter.randf() * area.y))
    var blade_dark = MoldStyle.opaque(Color(0.14, 0.25, 0.11))
    var blade_light = MoldStyle.opaque(Color(0.27, 0.41, 0.2))
    for i in 110:
        var at = Vector2(scatter.randf_range(8, area.x - 8), scatter.randf_range(8, area.y - 8))
        var style = blade_light if i % 3 == 0 else blade_dark
        for lean in [-1, 0, 1]:
            _put(ground, MoldShape.line_2d(Vector3(0, 0, 0), Vector3(lean * 2.5, -5.0 + absf(lean), 0), 1.2), style, at + Vector2(lean * 2, 0), 1)
    for i in 14:
        var at = Vector2(scatter.randf_range(8, area.x - 8), scatter.randf_range(8, area.y - 8))
        var petal = Color(0.95, 0.9, 0.7) if i % 2 == 0 else Color(0.8, 0.75, 0.95)
        _put(ground, MoldShape.disc(1.8), MoldStyle.opaque(petal), at, 2)

# --- Units ---
func _on_unit_spawned(unit: AoEUnit) -> void:
    _shadow(unit, Vector2(18, 7) if unit.unit_type == "villager" else Vector2(22, 8), 8)
    _decorate_unit(unit)
    var delay = _arrive(unit)
    if not intro:
        # A trained unit: a ring in its team colour marks the new arrival.
        _ring(unit.position, _team(unit.owner_id), 2.4, MoldShape.disc_rim(10, 2))
        _sparks(unit.position, _team(unit.owner_id).lightened(0.4), 8, 70.0, -60.0, 0.5, 1.6)
    elif delay > 0.0:
        unit.modulate.a = 0.0
        unit.create_tween().tween_property(unit, "modulate:a", 1.0, 0.15).set_delay(delay)

func _decorate_unit(unit: AoEUnit) -> void:
    var layer = _body_layer(unit)
    var phase = _phase_of(unit.unit_id)
    _loop(layer, 1.2, func(t): _animate_unit(unit, layer, t + phase))
    var team: Color = unit.p_color
    if unit.unit_type == "villager":
        _put(layer, MoldShape.disc(8.5), MoldStyle.opaque(OUTLINE), Vector2.ZERO)
        _put(layer, MoldShape.disc(7.5), MoldStyle.dual_radial(team.lightened(0.35), team.darkened(0.2)), Vector2.ZERO, 1)
        _put(layer, MoldShape.ellipse(Vector2(15, 5)), MoldStyle.opaque(Color(0.7, 0.6, 0.3)), Vector2(0, -2), 2)
        _put(layer, MoldShape.disc(4.5, PI * 0.5, PI), MoldStyle.opaque(Color(0.88, 0.78, 0.42)), Vector2(0, -3), 3)
    else:
        _put(layer, MoldShape.disc(10.5), MoldStyle.opaque(OUTLINE), Vector2.ZERO)
        _put(layer, MoldShape.disc(9.5), MoldStyle.dual_radial(team.lightened(0.3), team.darkened(0.25)), Vector2.ZERO, 1)
        _put(layer, MoldShape.disc(6.5, PI * 0.5, PI), _shade(STEEL.lightened(0.2), STEEL.darkened(0.3)), Vector2(0, -2), 2)
        _put(layer, MoldShape.ellipse(Vector2(4, 7)), MoldStyle.opaque(team.lightened(0.2)), Vector2(0, -9), 3)
        _put(layer, MoldShape.regular_polygon(5, 5.5, 0.25), _shade(STEEL, STEEL.darkened(0.35)), Vector2(-7, 2), 3)
        _put(layer, MoldShape.disc(2.5), MoldStyle.opaque(team), Vector2(-7, 2), 4)

# Walkers hop and waddle, workers rock to their swing, idle units breathe.
func _animate_unit(unit: Node2D, layer: Control, t: float) -> void:
    match unit.state:
        "moving", "returning":
            layer.position.y = -2.5 * absf(_wave(t * 2.0))
            layer.rotation = 0.12 * _wave(t * 2.0, 0.25)
        "gathering", "building", "attacking":
            layer.position.y = 0.0
            layer.rotation = 0.1 * _wave(t * 4.0)
        _:
            layer.position.y = 0.6 * _wave(t)
            layer.rotation = 0.0

# --- Buildings ---
func _on_building_placed(building: AoEBuilding) -> void:
    var wide = 70.0 if building.building_type == "town_center" else (54.0 if building.building_type == "barracks" else 38.0)
    var base: float = BUILDING_BASE.get(building.building_type, 16.0)
    _shadow(building, Vector2(wide, 12), base)
    var layer = _decorate_building(building)
    if building.is_under_construction:
        _add_scaffold(building, base)
        _loop(layer, 0.25, func(_t): _show_construction(building, layer, base))
        # A new site: dust kicks up where it is staked out.
        _ring(building.position + Vector2(0, base), DUST, 2.6, MoldShape.ellipse_rim(Vector2(wide, 14), 2))
        _sparks(building.position + Vector2(0, base), DUST, 10, 90.0, 120.0, 0.5, 2.0)
    elif intro:
        # Starting buildings rise from the ground after the title card.
        _set_rise(0.03, layer, base)
        var delay = INTRO_DELAY + intro_count * 0.012
        intro_count += 1
        layer.create_tween().tween_method(_set_rise.bind(layer, base), 0.03, 1.0, 0.45).set_delay(delay).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)

# Scales the body up from its bottom edge: 0.03 is flat on the ground, 1 is built.
func _set_rise(ratio: float, layer: Control, base: float) -> void:
    layer.scale = Vector2(1.0, ratio)
    layer.position.y = base * (1.0 - ratio)

# A construction site grows with its build progress and stays see-through until done.
func _show_construction(building: AoEBuilding, layer: Control, base: float) -> void:
    if layer.has_meta("built"):
        return
    if not building.is_under_construction:
        layer.set_meta("built", true)
        _set_rise(1.0, layer, base)
        layer.modulate.a = 1.0
        return
    _set_rise(lerpf(0.15, 1.0, clampf(building.health / building.max_health, 0.0, 1.0)), layer, base)
    layer.modulate.a = 0.6

# A dashed outline in the team colour marks the site's footprint while it is built.
func _add_scaffold(building: AoEBuilding, base: float) -> void:
    var layer = MoldUiLayer.new()
    layer.show_behind_parent = true
    building.add_child(layer)
    building.set_meta("scaffold", layer)
    var size = Vector2(base * 2.0 + 8.0, base * 2.0 + 8.0)
    var rim = _put(layer, MoldShape.rectangle_rim(size, 1.5, 0.1, MoldDash.fixed_count(16, 0.45)), MoldStyle.transparent(Color(building.p_color, 0.75)), Vector2.ZERO).control
    _loop(rim, 1.6, func(t): rim.modulate.a = 0.6 + 0.4 * _wave(t))

func _decorate_building(building: AoEBuilding) -> MoldUiLayer:
    var layer = _body_layer(building)
    var team: Color = building.p_color
    match building.building_type:
        "town_center":
            for side in [-1, 1]:
                _put(layer, MoldShape.rectangle(Vector2(18, 64), 0.2), _shade(STONE.lightened(0.15), STONE.darkened(0.3)), Vector2(24 * side, 0))
                _put(layer, MoldShape.rectangle_rim(Vector2(18, 64), 2, 0.2), MoldStyle.opaque(team), Vector2(24 * side, 0), 2)
                _put(layer, MoldShape.regular_polygon(3, 12, 0.15), _shade(team.lightened(0.2), team.darkened(0.3)), Vector2(24 * side, -38), 3, POINT_UP)
            _put(layer, MoldShape.rectangle(Vector2(34, 50), 0.15), _shade(STONE, STONE.darkened(0.4)), Vector2(0, 7), 1)
            _put(layer, MoldShape.rectangle_rim(Vector2(34, 50), 2, 0.15), MoldStyle.opaque(team), Vector2(0, 7), 2)
            _put(layer, MoldShape.rectangle(Vector2(14, 16), 0.5), MoldStyle.opaque(Color(0.28, 0.19, 0.1)), Vector2(0, 24), 3)
            _put(layer, MoldShape.line_2d(Vector3(0, -16, 0), Vector3(0, -44, 0), 2), MoldStyle.opaque(Color(0.82, 0.82, 0.85)), Vector2.ZERO, 3)
            var flag = _put(layer, MoldShape.regular_polygon(3, 7, 0.1), MoldStyle.opaque(team), Vector2(4, -38), 4, POINT_RIGHT).control
            # Flap: the pennant stretches and squeezes off the pole.
            var flap = func(t: float):
                var stretch = 0.75 + 0.25 * _wave(t)
                flag.scale.y = stretch
                flag.position.x = 4.0 * stretch
                flag.position.y = -38.0 + 0.8 * _wave(t * 2.0)
            _loop(flag, 0.9, flap)
        "barracks":
            _put(layer, MoldShape.rectangle(Vector2(48, 46), 0.12), _shade(WOOD.lightened(0.15), WOOD.darkened(0.35)), Vector2(0, 1))
            _put(layer, MoldShape.rectangle_rim(Vector2(48, 46), 2.5, 0.12), MoldStyle.opaque(team), Vector2(0, 1), 2)
            _put(layer, MoldShape.regular_polygon(3, 28, 0.1), _shade(Color(0.42, 0.3, 0.18), Color(0.25, 0.17, 0.1)), Vector2(0, -30), 1, POINT_UP)
            var blade = MoldStyle.opaque(Color(0.9, 0.9, 0.95))
            _put(layer, MoldShape.line_2d(Vector3(-10, -6, 0), Vector3(10, 14, 0), 2), blade, Vector2.ZERO, 3)
            _put(layer, MoldShape.line_2d(Vector3(10, -6, 0), Vector3(-10, 14, 0), 2), blade, Vector2.ZERO, 3)
        _:
            _put(layer, MoldShape.rectangle(Vector2(32, 30), 0.15), _shade(WOOD.lightened(0.1), WOOD.darkened(0.4)), Vector2(0, 1))
            _put(layer, MoldShape.rectangle_rim(Vector2(32, 30), 2, 0.15), MoldStyle.opaque(team), Vector2(0, 1), 2)
            _put(layer, MoldShape.regular_polygon(3, 19, 0.12), _shade(team.lightened(0.15), team.darkened(0.35)), Vector2(0, -21), 1, POINT_UP)
            _put(layer, MoldShape.rectangle(Vector2(8, 12), 0.4), MoldStyle.opaque(Color(0.25, 0.18, 0.1)), Vector2(2, 10), 3)
            var window = _put(layer, MoldShape.rectangle(Vector2(6, 6), 0.3), MoldStyle.opaque(Color(1.0, 0.92, 0.5)), Vector2(-8, -1), 3).control
            # Candlelight: two waves out of step give an uneven flicker.
            var phase = _phase_of(building.building_id)
            _loop(window, 2.0, func(t): window.modulate = Color.WHITE.lerp(Color(0.75, 0.6, 0.45), 0.5 + 0.25 * _wave(t * 3.0, phase) + 0.25 * _wave(t * 7.0)))
    return layer

func _on_building_completed(building: AoEBuilding) -> void:
    var base: float = BUILDING_BASE.get(building.building_type, 16.0)
    var at = building.position
    if building.has_meta("scaffold"):
        building.get_meta("scaffold").queue_free()
        building.remove_meta("scaffold")
    # The finished building settles with a squash, dust and a gold ring.
    var layer: Control = building.mold_body
    layer.set_meta("built", true)
    layer.modulate.a = 1.0
    layer.pivot_offset = Vector2(0, base)
    layer.position.y = 0.0
    var tween = layer.create_tween().set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(layer, "scale", Vector2.ONE, 0.35).from(Vector2(1.15, 0.85))
    _ring(at, GOLD, 3.5, MoldShape.disc_rim(base, 2.5))
    _sparks(at + Vector2(0, base), DUST, 14, 110.0, 160.0, 0.55, 2.2)
    _sparks(at, GOLD, 8, 90.0, -80.0, 0.6, 1.8)
    _float_text(at - Vector2(0, base + 30), "%s ready" % building.building_type.capitalize().replace("_", " "), GOLD, 13)

# --- Resources ---
func _on_resource_spawned(resource: AoEResource) -> void:
    _shadow(resource, Vector2(26, 8) if resource.resource_type != "gold_mine" else Vector2(34, 10), 12)
    _decorate_resource(resource)
    _arrive(resource)

func _decorate_resource(resource: AoEResource) -> void:
    var layer = _body_layer(resource)
    var phase = _phase_of(resource.resource_id)
    # Shrink as the resource runs out.
    _loop(layer, 1.0, func(_t): layer.scale = Vector2.ONE * lerpf(0.6, 1.0, clampf(resource.amount / resource.max_amount, 0.0, 1.0)))
    match resource.resource_type:
        "gold_mine":
            _put(layer, MoldShape.regular_polygon(6, 17, 0.25), _shade(Color(0.55, 0.55, 0.6), Color(0.3, 0.3, 0.34)), Vector2.ZERO)
            var gold = MoldStyle.dual_radial(Color(1.0, 0.95, 0.6), Color(0.95, 0.68, 0.05))
            for spot in [Vector2(-6, -3), Vector2(5, 3), Vector2(-1, 7)]:
                _put(layer, MoldShape.regular_polygon(4, 4, 0.2), gold, spot, 1)
            # A short glint now and then.
            var sparkle = _put(layer, MoldShape.disc(1.5), MoldStyle.opaque(Color.WHITE), Vector2(4, -6), 2).control
            _loop(sparkle, 1.8, func(t): sparkle.scale = Vector2.ONE * (0.3 + 1.5 * pow(maxf(0.0, _wave(t, phase)), 6.0)))
        "berry_bush":
            for spot in [Vector2(-6, 2), Vector2(6, 2), Vector2(0, -4)]:
                _put(layer, MoldShape.disc(9.5), MoldStyle.dual_radial(Color(0.2, 0.55, 0.28), Color(0.06, 0.3, 0.13)), spot)
            for spot in [Vector2(-5, -2), Vector2(5, -1), Vector2(0, 5), Vector2(-1, -8)]:
                _put(layer, MoldShape.disc(2.8), MoldStyle.dual_radial(Color(1.0, 0.45, 0.45), Color(0.8, 0.08, 0.12)), spot, 1)
        _:
            _put(layer, MoldShape.rectangle(Vector2(6, 13), 0.3), MoldStyle.opaque(Color(0.4, 0.26, 0.12)), Vector2(0, 8))
            # The crown is its own layer, pivoting on the trunk top, so it sways in the wind.
            var crown = MoldUiLayer.new()
            crown.position = Vector2(0, 2)
            layer.add_child(crown)
            for blob in [[Vector2(-6, -2), 7.5], [Vector2(6, -2), 7.5], [Vector2(0, -5), 10.0], [Vector2(0, -11), 7.5]]:
                _put(crown, MoldShape.disc(blob[1]), MoldStyle.dual_radial(Color(0.25, 0.62, 0.3), Color(0.07, 0.36, 0.13)), blob[0] - crown.position, 1)
            _loop(crown, 3.2, func(t): crown.rotation = 0.06 * _wave(t, phase))

func _on_resource_depleted(resource_type: String, at: Vector2) -> void:
    # The node is gone; a puff of its colour marks where it was.
    var color = LEAF if resource_type != "gold_mine" else GOLD
    _ring(at, Color(color, 0.8), 2.4)
    _sparks(at, color, 14, 100.0, 140.0, 0.6, 2.4)
    if resource_type == "berry_bush":
        _sparks(at, RESOURCE_COLORS["food"], 6, 80.0, 140.0, 0.5, 2.0)
    _float_text(at - Vector2(0, 22), "Depleted", DIM_TEXT, 11)

func _on_resource_deposited(player_id: int, cargo_type: String, amount: int, at: Vector2) -> void:
    var color: Color = RESOURCE_COLORS.get(cargo_type, INFO_TEXT)
    _float_text(at - Vector2(0, 46), "+%d %s" % [amount, cargo_type], color, 12)
    var cells: Dictionary = demo.player_cells.get(player_id, {})
    if cells.has(cargo_type):
        _flash_label(cells[cargo_type], color)

# --- Orders ---
func _on_command_issued(player_id: int, unit_ids: Array, action: String, target: Vector2) -> void:
    var team = _team(player_id)
    match action:
        "attack":
            _ping(target, HURT_RED, 18.0)
            _ping(target, Color(HURT_RED, 0.6), 26.0, 0.12)
        "gather":
            _ping(target, team, 22.0, 0.0, MoldShape.disc_rim(22, 2, 0.0, TAU, MoldDash.fixed_count(8, 0.4)))
        "build":
            _ping(target, team, 20.0, 0.0, MoldShape.regular_polygon_rim(4, 24, 2, 0.15))
        _:
            _ping(target, team, 14.0)
    # Each ordered unit blinks a small ring, so a watcher sees who got the order.
    var units = demo.unit_container.get_children()
    for id in unit_ids.slice(0, 12):
        var unit = demo._find_entity_by_id(units, int(id))
        if unit:
            _ring(unit.position, Color(team.lightened(0.3), 0.9), 1.7, MoldShape.disc_rim(11, 1.5))

func _on_unit_queued(building: AoEBuilding, unit_type: String) -> void:
    _ring(building.position, Color(building.p_color, 0.8), 2.0, MoldShape.disc_rim(20, 2))
    _float_text(building.position - Vector2(0, 46), "+%s" % unit_type.capitalize(), INFO_TEXT, 12)

func _on_order_failed(_player_id: int, reason: String, at: Vector2) -> void:
    _float_text(at - Vector2(0, 30), reason, DIM_TEXT, 12)

# --- Combat ---
func _on_attack_landed(attacker: AoEUnit, target: Node2D, damage: float) -> void:
    var at = target.position
    _streak(attacker.position, at)
    _sparks(at, Color(1.0, 0.9, 0.7), 6, 140.0, 220.0, 0.3, 1.5)
    var body: Control = target.mold_body
    if body:
        body.create_tween().tween_property(body, "modulate", Color.WHITE, 0.3).from(Color(1.9, 0.6, 0.6))
        var shake = body.create_tween()
        for offset in [-3.0, 2.5, -1.0, 0.0]:
            shake.tween_property(body, "position:x", offset, 0.05)
    _float_text(at - Vector2(0, 18), "-%d" % int(damage), HURT_RED, 13)

func _on_entity_destroyed(kind: String, entity_type: String, owner_id: int, at: Vector2) -> void:
    var team = _team(owner_id)
    if kind == "unit":
        # The unit bursts into motes of its team colour.
        _burst(at, team.lightened(0.4), 0.5)
        _sparks(at, team.lightened(0.2), 14, 110.0, 160.0, 0.7, 2.0)
        _ring(at, Color(HURT_RED, 0.8), 2.2, MoldShape.disc_rim(10, 2))
        return
    # A building collapses: rubble, dust, a shake and a banner.
    var big = entity_type == "town_center"
    _burst(at, Color(1.0, 0.85, 0.6), 1.2 if big else 0.9)
    _sparks(at, STONE.lightened(0.2), 28 if big else 18, 200.0, 280.0, 0.8, 3.0)
    _sparks(at, team, 10, 160.0, 220.0, 0.7, 2.2)
    _ring(at, Color(DUST, 0.8), 5.0 if big else 3.5)
    _screen_shake(7.0 if big else 4.0)
    _banner(at - Vector2(0, 60), "%s lost" % entity_type.capitalize().replace("_", " "), HURT_RED, 18)

# --- Sidebar ---
func _skin_sidebar() -> void:
    var title: Label = demo.sidebar_title
    title.add_theme_color_override("font_color", GOLD)
    title.add_theme_color_override("font_outline_color", INK)
    title.add_theme_constant_override("outline_size", 4)
    # Resource headers get an icon in the resource's colour.
    var headers = demo.players_grid.get_children().slice(0, 5)
    for i in range(1, 5):
        var key = ["", "food", "wood", "gold", "pop"][i]
        var icon = _label_icon(headers[i], 12)
        _draw_resource_icon(icon, key)
        headers[i].add_theme_color_override("font_color", RESOURCE_COLORS.get(key, INFO_TEXT).darkened(0.1))
    # Each player name gets a swatch in the team colour.
    for id in demo.player_cells:
        var swatch = _label_icon(demo.player_cells[id]["name"], 14)
        var team = _team(id)
        swatch.create(MoldShape.disc(5), MoldStyle.dual_radial(team.lightened(0.35), team.darkened(0.2)))
        swatch.create(MoldShape.disc_rim(5, 1.2), MoldStyle.opaque(INK), 1)
    # Section headers in gold; separators become faint gold rules with a diamond.
    var plain_labels = [title, demo.selection_title, demo.selection_details, demo.conn_label]
    for child in demo.sidebar_layout.get_children():
        if child is HSeparator:
            var line = StyleBoxLine.new()
            line.color = Color(GOLD, 0.3)
            line.thickness = 1
            child.add_theme_stylebox_override("separator", line)
            var pin = MoldUiLayer.new()
            pin.set_anchors_preset(Control.PRESET_CENTER)
            child.add_child(pin)
            pin.create(MoldShape.regular_polygon(4, 4, 0.2), MoldStyle.dual_radial(GOLD.lightened(0.3), GOLD.darkened(0.3)))
        elif child is Label and not child in plain_labels and child.get_parent() == demo.sidebar_layout and child.text != "" and not child.text.begins_with("Visuals"):
            child.text = child.text.trim_suffix(":").to_upper()
            child.add_theme_font_size_override("font_size", 12)
            child.add_theme_color_override("font_color", GOLD.darkened(0.1))
    # The client count gets a status light that follows the label's colour.
    var light = _label_icon(demo.conn_label, 16)
    var dot = light.create(MoldShape.disc(4.5), MoldStyle.opaque(Color.WHITE)).control
    var glow = light.create(MoldShape.disc(9), MoldStyle.dual_radial(Color(1, 1, 1, 0.5), Color(1, 1, 1, 0.0), MoldStyle.BlendMode.TRANSPARENT), -1).control
    var label: Label = demo.conn_label
    var pulse = func(t: float):
        var color = label.get_theme_color("font_color")
        dot.modulate = color
        glow.modulate = Color(color, 0.6 + 0.4 * _wave(t))
    _loop(light, 1.6, pulse)
    # Legend icons: small Mold copies of the map pieces instead of emoji.
    for key in demo.legend_icons:
        var icon_label: Label = demo.legend_icons[key]
        icon_label.text = ""
        var icon = MoldUiLayer.new()
        icon.set_anchors_preset(Control.PRESET_CENTER)
        icon_label.add_child(icon)
        _draw_legend_icon(icon, key)

const LEGEND_TEAM = Color(0.62, 0.68, 0.8) # Neutral stand-in for a team colour.

func _draw_legend_icon(icon: MoldUiLayer, key: String) -> void:
    match key:
        "tree":
            _put(icon, MoldShape.rectangle(Vector2(3, 6), 0.3), MoldStyle.opaque(Color(0.4, 0.26, 0.12)), Vector2(0, 4))
            for blob in [[Vector2(-3, 0), 3.5], [Vector2(3, 0), 3.5], [Vector2(0, -3), 4.5]]:
                _put(icon, MoldShape.disc(blob[1]), MoldStyle.dual_radial(Color(0.3, 0.68, 0.34), Color(0.08, 0.38, 0.14)), blob[0], 1)
        "gold_mine":
            _put(icon, MoldShape.regular_polygon(6, 7.5, 0.25), _shade(Color(0.58, 0.58, 0.63), Color(0.32, 0.32, 0.36)), Vector2.ZERO)
            _put(icon, MoldShape.regular_polygon(4, 3, 0.2), MoldStyle.dual_radial(GOLD.lightened(0.4), GOLD.darkened(0.2)), Vector2(0, 0), 1)
        "berry_bush":
            for spot in [Vector2(-3, 1), Vector2(3, 1), Vector2(0, -2)]:
                _put(icon, MoldShape.disc(4.5), MoldStyle.dual_radial(Color(0.2, 0.55, 0.28), Color(0.06, 0.3, 0.13)), spot)
            for spot in [Vector2(-2, -1), Vector2(2, 1), Vector2(0, -4)]:
                _put(icon, MoldShape.disc(1.4), MoldStyle.opaque(Color(1.0, 0.45, 0.5)), spot, 1)
        "town_center":
            for side in [-1, 1]:
                _put(icon, MoldShape.rectangle(Vector2(4, 12), 0.2), _shade(STONE.lightened(0.15), STONE.darkened(0.3)), Vector2(5 * side, 1))
                _put(icon, MoldShape.regular_polygon(3, 3, 0.1), MoldStyle.opaque(LEGEND_TEAM), Vector2(5 * side, -6.5), 1, POINT_UP)
            _put(icon, MoldShape.rectangle(Vector2(7, 9), 0.15), _shade(STONE, STONE.darkened(0.4)), Vector2(0, 2.5), 1)
        "barracks":
            _put(icon, MoldShape.rectangle(Vector2(12, 9), 0.12), _shade(WOOD.lightened(0.15), WOOD.darkened(0.35)), Vector2(0, 2))
            _put(icon, MoldShape.regular_polygon(3, 7, 0.1), MoldStyle.opaque(Color(0.42, 0.3, 0.18)), Vector2(0, -4.5), 1, POINT_UP)
            _put(icon, MoldShape.line_2d(Vector3(-3, -1, 0), Vector3(3, 5, 0), 1), MoldStyle.opaque(STEEL), Vector2.ZERO, 2)
            _put(icon, MoldShape.line_2d(Vector3(3, -1, 0), Vector3(-3, 5, 0), 1), MoldStyle.opaque(STEEL), Vector2.ZERO, 2)
        "house":
            _put(icon, MoldShape.rectangle(Vector2(10, 7), 0.15), _shade(WOOD.lightened(0.1), WOOD.darkened(0.4)), Vector2(0, 3))
            _put(icon, MoldShape.regular_polygon(3, 6.5, 0.12), MoldStyle.opaque(LEGEND_TEAM), Vector2(0, -3), 1, POINT_UP)
            _put(icon, MoldShape.rectangle(Vector2(2, 2), 0.3), MoldStyle.opaque(Color(1.0, 0.92, 0.5)), Vector2(-2.5, 3), 2)
        "villager":
            _put(icon, MoldShape.disc(5.5), MoldStyle.opaque(OUTLINE), Vector2.ZERO)
            _put(icon, MoldShape.disc(4.8), MoldStyle.dual_radial(LEGEND_TEAM.lightened(0.3), LEGEND_TEAM.darkened(0.2)), Vector2.ZERO, 1)
            _put(icon, MoldShape.ellipse(Vector2(10, 3)), MoldStyle.opaque(Color(0.7, 0.6, 0.3)), Vector2(0, -1.5), 2)
            _put(icon, MoldShape.disc(3, PI * 0.5, PI), MoldStyle.opaque(Color(0.88, 0.78, 0.42)), Vector2(0, -2), 3)
        _:
            _put(icon, MoldShape.disc(6), MoldStyle.opaque(OUTLINE), Vector2.ZERO)
            _put(icon, MoldShape.disc(5.3), MoldStyle.dual_radial(LEGEND_TEAM.lightened(0.3), LEGEND_TEAM.darkened(0.25)), Vector2.ZERO, 1)
            _put(icon, MoldShape.disc(4, PI * 0.5, PI), _shade(STEEL.lightened(0.2), STEEL.darkened(0.3)), Vector2(0, -1), 2)
            _put(icon, MoldShape.line_2d(Vector3(3, 1, 0), Vector3(8, -3, 0), 1.2), MoldStyle.opaque(Color(0.92, 0.92, 0.96)), Vector2.ZERO, 3)

# Makes room left of a label's text and returns a layer centred in that room.
func _label_icon(label: Label, room: float) -> MoldUiLayer:
    var pad = StyleBoxEmpty.new()
    pad.content_margin_left = room
    label.add_theme_stylebox_override("normal", pad)
    var layer = MoldUiLayer.new()
    layer.set_anchors_preset(Control.PRESET_CENTER_LEFT)
    layer.position.x = room * 0.4
    label.add_child(layer)
    return layer

func _draw_resource_icon(icon: MoldUiLayer, key: String) -> void:
    match key:
        "food":
            for spot in [Vector2(-2, 1), Vector2(2, 1), Vector2(0, -2)]:
                _put(icon, MoldShape.disc(2.3), MoldStyle.dual_radial(Color(1.0, 0.6, 0.75), Color(0.75, 0.25, 0.45)), spot)
        "wood":
            _put(icon, MoldShape.rectangle(Vector2(9, 5), 1.0), _shade(WOOD.lightened(0.25), WOOD.darkened(0.2)), Vector2.ZERO)
            _put(icon, MoldShape.disc(2), MoldStyle.opaque(RESOURCE_COLORS["wood"].lightened(0.3)), Vector2(3, 0), 1)
        "gold":
            _put(icon, MoldShape.regular_polygon(4, 4.5, 0.2), MoldStyle.dual_radial(GOLD.lightened(0.4), GOLD.darkened(0.3)), Vector2.ZERO)
        _:
            _put(icon, MoldShape.disc(2.2), MoldStyle.opaque(INFO_TEXT), Vector2(0, -2.5))
            _put(icon, MoldShape.ellipse(Vector2(8, 6), PI * 0.5, PI), MoldStyle.opaque(INFO_TEXT), Vector2(0, 4))

func decorate_action_button(btn: Button) -> void:
    _skin_button(btn, GOLD, INK)

# A Mold pill behind the button text.
func _skin_button(btn: Button, color: Color, text_color: Color) -> void:
    for state in ["normal", "hover", "pressed", "disabled", "focus"]:
        var empty = StyleBoxEmpty.new()
        empty.content_margin_left = 12
        empty.content_margin_right = 12
        empty.content_margin_top = 4
        empty.content_margin_bottom = 4
        btn.add_theme_stylebox_override(state, empty)
    btn.add_theme_font_size_override("font_size", 11)
    for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
        btn.add_theme_color_override(state, text_color)
    var face = _fit_part(btn, MoldShape.rectangle(Vector2(100, 100), 1.0), _shade(color.lightened(0.2), color.darkened(0.35)))
    var rim = _fit_part(btn, MoldShape.rectangle_rim(Vector2(100, 100), 1.5, 1.0), MoldStyle.opaque(color.lightened(0.45)))
    for part in [face, rim]:
        part.show_behind_parent = true
    btn.mouse_entered.connect(func(): btn.create_tween().tween_property(face, "self_modulate", Color(1.25, 1.25, 1.25), 0.12))
    btn.mouse_exited.connect(func(): btn.create_tween().tween_property(face, "self_modulate", Color.WHITE, 0.12))
    btn.button_down.connect(func(): face.self_modulate = Color(0.8, 0.8, 0.8))
    btn.button_up.connect(func(): face.self_modulate = Color(1.25, 1.25, 1.25))
    # New buttons fade in with the selection that brought them.
    btn.modulate.a = 0.0
    btn.create_tween().tween_property(btn, "modulate:a", 1.0, 0.15)

# --- Effects ---
func _room() -> bool:
    return overlay.get_child_count() < MAX_FX

# A throwaway layer at `at` in the overlay, or null when the overlay is full.
func _fx_layer(at: Vector2) -> MoldUiLayer:
    if not _room():
        return null
    var layer = MoldUiLayer.new()
    layer.position = at
    overlay.add_child(layer)
    return layer

func _fade_out(node: CanvasItem, duration: float, grow: float) -> void:
    var tween = node.create_tween().set_parallel().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
    tween.tween_property(node, "scale", node.scale * grow, duration)
    tween.tween_property(node, "modulate:a", 0.0, duration)
    tween.chain().tween_callback(node.queue_free)

func _burst(at: Vector2, color: Color, size := 1.0) -> void:
    var layer = _fx_layer(at)
    if layer == null:
        return
    layer.create(MoldShape.disc(16), MoldStyle.dual_radial(Color(color, 0.9), Color(color, 0.0), MoldStyle.BlendMode.TRANSPARENT))
    for i in 8:
        var ray = layer.create(MoldShape.line_2d(Vector3(12, 0, 0), Vector3(26, 0, 0), 3), MoldStyle.opaque(color), 1)
        ray.set_rotation(i * TAU / 8 + 0.2)
    layer.scale = Vector2.ONE * 0.6 * size
    _fade_out(layer, 0.3, 2.4)

# An outline that grows and fades: a circle by default, or any rim shape.
func _ring(at: Vector2, color: Color, size := 3.0, shape: MoldShape = null) -> void:
    var layer = _fx_layer(at)
    if layer == null:
        return
    layer.create(shape if shape else MoldShape.disc_rim(18, 3), MoldStyle.transparent(color))
    _fade_out(layer, 0.45, size)

# An order marker: an outline that closes in on the spot, then fades.
func _ping(at: Vector2, color: Color, radius: float, delay := 0.0, shape: MoldShape = null) -> void:
    var layer = _fx_layer(at)
    if layer == null:
        return
    layer.create(shape if shape else MoldShape.disc_rim(radius, 2.5), MoldStyle.transparent(color))
    layer.create(MoldShape.disc(2.5), MoldStyle.opaque(color), 1)
    layer.scale = Vector2.ONE * 1.8
    layer.modulate.a = 0.0
    var tween = layer.create_tween().set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
    tween.tween_interval(delay)
    tween.tween_property(layer, "modulate:a", 1.0, 0.08)
    tween.parallel().tween_property(layer, "scale", Vector2.ONE * 0.8, 0.35)
    tween.parallel().tween_property(layer, "rotation", PI * 0.25, 0.35)
    tween.tween_property(layer, "modulate:a", 0.0, 0.25)
    tween.tween_callback(layer.queue_free)

# A quick white swipe from the attacker to its target.
func _streak(from: Vector2, to: Vector2) -> void:
    var layer = _fx_layer(from)
    if layer == null:
        return
    var reach = to - from
    var tip = reach - reach.limit_length(10.0)
    layer.create(MoldShape.line_2d(Vector3(0, 0, 0), Vector3(tip.x, tip.y, 0), 2.5), MoldStyle.transparent(Color(1.0, 0.95, 0.8, 0.85)))
    var tween = layer.create_tween()
    tween.tween_property(layer, "modulate:a", 0.0, 0.15)
    tween.tween_callback(layer.queue_free)

# Throws `count` sparks out of `at`. Each flies at up to `speed` px/s, is pulled
# down by `gravity` (negative floats up) and fades out over `life` seconds.
func _sparks(at: Vector2, color: Color, count: int, speed: float, gravity: float, life: float, radius := 2.5) -> void:
    var layer = _fx_layer(at)
    if layer == null:
        return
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

func _screen_shake(strength: float) -> void:
    var tween = demo.create_tween()
    for offset in [Vector2(-strength, 2), Vector2(strength * 0.8, -2), Vector2(-strength * 0.4, 1), Vector2.ZERO]:
        tween.tween_property(demo, "position", offset, 0.05)

# --- Text animation ---
# Tints a UI label and lets it fade back, so a changed stat catches the eye.
func _flash_label(label: CanvasItem, color: Color) -> void:
    label.create_tween().tween_property(label, "modulate", Color.WHITE, 0.6).from(Color.WHITE.lerp(color, 0.8) * 1.4)

# A number or word that pops, rises and fades. Map text is smaller than the
# card battler's: a unit is only 20 px across.
func _float_text(at: Vector2, text: String, color: Color, font_size := 13) -> void:
    if float_count >= MAX_FLOATS or not _room():
        return
    float_count += 1
    var label = Label.new()
    label.text = text
    label.add_theme_font_size_override("font_size", font_size)
    label.add_theme_color_override("font_color", color)
    label.add_theme_color_override("font_outline_color", INK)
    label.add_theme_constant_override("outline_size", 4)
    label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    overlay.add_child(label)
    # Step sideways so quick repeats do not stack on one spot.
    float_step += 1
    var label_size = label.get_minimum_size()
    var start = at - label_size * 0.5 + Vector2((float_step % 3 - 1) * 10, 0)
    label.position = start
    label.pivot_offset = label_size * 0.5
    var tween = label.create_tween().set_parallel()
    tween.tween_property(label, "scale", Vector2.ONE, 0.2).from(Vector2.ONE * 1.8).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
    tween.tween_property(label, "position:y", start.y - 28, 0.7).set_delay(0.08).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
    tween.tween_property(label, "modulate:a", 0.0, 0.3).set_delay(0.45)
    tween.chain().tween_callback(func():
        float_count -= 1
        label.queue_free())

func _rise_label(bbcode: String) -> RichTextLabel:
    var label = RichTextLabel.new()
    label.bbcode_enabled = true
    label.fit_content = true
    label.scroll_active = false
    label.autowrap_mode = TextServer.AUTOWRAP_OFF
    label.mouse_filter = Control.MOUSE_FILTER_IGNORE
    label.add_theme_color_override("font_outline_color", INK)
    label.add_theme_constant_override("outline_size", 6)
    label.install_effect(RiseFx.new())
    label.text = "[center][rise]%s[/rise][/center]" % bbcode
    return label

# A short line of text that rises in over `at`, holds, then fades.
func _banner(at: Vector2, text: String, color: Color, font_size := 18, hold := 0.8) -> void:
    var label = _rise_label("[font_size=%d][color=#%s]%s[/color][/font_size]" % [font_size, color.to_html(false), text])
    label.size = Vector2(300, 0)
    overlay.add_child(label)
    label.position = at - Vector2(150, font_size * 0.7)
    var tween = label.create_tween()
    tween.tween_interval(hold)
    tween.tween_property(label, "modulate:a", 0.0, 0.3)
    tween.tween_callback(label.queue_free)

# A full-width title over a dark veil, with rules that open from the middle.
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
