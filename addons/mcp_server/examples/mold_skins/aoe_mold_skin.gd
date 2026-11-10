extends RefCounted

# Mold visuals for aoe_demo. Loaded only through mold_skins.gd when MoldGodot
# is installed; see that file for the rules.
#
# Each entity gets one layer with its static body, created once at spawn.
# The entity's own _draw() keeps the dynamic overlays (selection, bars, tools).

const OUTLINE = Color(0.1, 0.1, 0.12)
const STONE = Color(0.52, 0.53, 0.57)
const WOOD = Color(0.55, 0.4, 0.27)
const STEEL = Color(0.74, 0.76, 0.82)

func _body_layer(entity: Node2D) -> MoldUiLayer:
    var layer = MoldUiLayer.new()
    layer.show_behind_parent = true
    entity.add_child(layer)
    entity.mold_body = layer
    return layer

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

# --- Units ---
func decorate_unit(unit: Node2D) -> void:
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
func decorate_building(building: Node2D) -> void:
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

# --- Resources ---
func decorate_resource(resource: Node2D) -> void:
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
