extends RefCounted

## Converts engine Variants to JSON-safe values and back.
## JSON has no Vector2 or Color, so tools agree on these shapes:
##   Vector2/Vector2i -> [x, y]        (accepted back: [x, y] or { "x", "y" })
##   Vector3/Vector3i -> [x, y, z]     (accepted back: [x, y, z] or { "x", "y", "z" })
##   Color            -> { r, g, b, a, hex }  (accepted back: "#rrggbb[aa]", a color name, [r, g, b, a?] or { r, g, b, a? })
## Objects become { class, id, name } and are never accepted back.

## Deepest nesting serialized; deeper values become "...".
const MAX_DEPTH := 8

static func to_json(val: Variant, depth: int = 0) -> Variant:
    if depth > MAX_DEPTH:
        return "..."
    match typeof(val):
        TYPE_NIL:
            return null
        TYPE_BOOL, TYPE_INT, TYPE_FLOAT, TYPE_STRING:
            return val
        TYPE_STRING_NAME, TYPE_NODE_PATH:
            return str(val)
        TYPE_VECTOR2, TYPE_VECTOR2I:
            return [val.x, val.y]
        TYPE_VECTOR3, TYPE_VECTOR3I:
            return [val.x, val.y, val.z]
        TYPE_VECTOR4, TYPE_VECTOR4I:
            return [val.x, val.y, val.z, val.w]
        TYPE_COLOR:
            return { "r": val.r, "g": val.g, "b": val.b, "a": val.a, "hex": val.to_html() }
        TYPE_RECT2, TYPE_RECT2I:
            return { "position": [val.position.x, val.position.y], "size": [val.size.x, val.size.y] }
        TYPE_TRANSFORM2D:
            return { "x": [val.x.x, val.x.y], "y": [val.y.x, val.y.y], "origin": [val.origin.x, val.origin.y] }
        TYPE_TRANSFORM3D:
            return {
                "basis": [[val.basis.x.x, val.basis.x.y, val.basis.x.z], [val.basis.y.x, val.basis.y.y, val.basis.y.z], [val.basis.z.x, val.basis.z.y, val.basis.z.z]],
                "origin": [val.origin.x, val.origin.y, val.origin.z]
            }
        TYPE_QUATERNION:
            return [val.x, val.y, val.z, val.w]
        TYPE_ARRAY, TYPE_PACKED_INT32_ARRAY, TYPE_PACKED_INT64_ARRAY, TYPE_PACKED_FLOAT32_ARRAY, \
                TYPE_PACKED_FLOAT64_ARRAY, TYPE_PACKED_STRING_ARRAY, TYPE_PACKED_VECTOR2_ARRAY, TYPE_PACKED_VECTOR3_ARRAY:
            var arr = []
            for item in val:
                arr.append(to_json(item, depth + 1))
            return arr
        TYPE_DICTIONARY:
            var dict = {}
            for key in val:
                dict[str(key)] = to_json(val[key], depth + 1)
            return dict
        TYPE_OBJECT:
            if not is_instance_valid(val):
                return null
            return { "class": val.get_class(), "id": val.get_instance_id(), "name": str(val.name) if "name" in val else "" }
        _:
            return str(val)

## Converts a JSON value to a Variant of target_type (a TYPE_* constant; TYPE_NIL means
## "any", which passes JSON values through). Returns { "value": Variant } or { "error": String }.
static func from_json(value: Variant, target_type: int) -> Dictionary:
    match target_type:
        TYPE_NIL:
            return { "value": value }
        TYPE_BOOL:
            if value is bool:
                return { "value": value }
        TYPE_INT:
            if (value is float or value is int) and is_equal_approx(float(value), roundf(float(value))):
                return { "value": int(value) }
        TYPE_FLOAT:
            if value is float or value is int:
                return { "value": float(value) }
        TYPE_STRING:
            if value is String:
                return { "value": value }
        TYPE_STRING_NAME:
            if value is String:
                return { "value": StringName(value) }
        TYPE_NODE_PATH:
            if value is String:
                return { "value": NodePath(value) }
        TYPE_VECTOR2, TYPE_VECTOR2I:
            var parts = _components(value, ["x", "y"])
            if parts != null:
                return { "value": Vector2(parts[0], parts[1]) if target_type == TYPE_VECTOR2 else Vector2i(int(parts[0]), int(parts[1])) }
        TYPE_VECTOR3, TYPE_VECTOR3I:
            var parts = _components(value, ["x", "y", "z"])
            if parts != null:
                return { "value": Vector3(parts[0], parts[1], parts[2]) if target_type == TYPE_VECTOR3 else Vector3i(int(parts[0]), int(parts[1]), int(parts[2])) }
        TYPE_COLOR:
            if value is String:
                var invalid := Color(-1, -1, -1, -1)
                var parsed := Color.from_string(value, invalid)
                if parsed != invalid:
                    return { "value": parsed }
            var with_alpha = _components(value, ["r", "g", "b", "a"])
            if with_alpha != null:
                return { "value": Color(with_alpha[0], with_alpha[1], with_alpha[2], with_alpha[3]) }
            var rgb = _components(value, ["r", "g", "b"])
            if rgb != null:
                return { "value": Color(rgb[0], rgb[1], rgb[2]) }
        TYPE_ARRAY:
            if value is Array:
                return { "value": value }
        TYPE_DICTIONARY:
            if value is Dictionary:
                return { "value": value }
        _:
            return { "error": "values of type %s cannot be set from JSON" % type_string(target_type) }
    return { "error": "expected %s, got %s" % [describe_type(target_type), JSON.stringify(value)] }

## Human-readable JSON shape for a type, for error messages and tool descriptions.
static func describe_type(target_type: int) -> String:
    match target_type:
        TYPE_NIL: return "any JSON value"
        TYPE_BOOL: return "a boolean"
        TYPE_INT: return "an integer"
        TYPE_FLOAT: return "a number"
        TYPE_STRING, TYPE_STRING_NAME, TYPE_NODE_PATH: return "a string"
        TYPE_VECTOR2, TYPE_VECTOR2I: return "[x, y]"
        TYPE_VECTOR3, TYPE_VECTOR3I: return "[x, y, z]"
        TYPE_COLOR: return "\"#rrggbb\" or [r, g, b, a] (0-1)"
        TYPE_ARRAY: return "an array"
        TYPE_DICTIONARY: return "an object"
    return type_string(target_type)

## Numbers from [a, b, ...] or { "a": .., "b": .. } with exactly these keys, or null.
static func _components(value: Variant, keys: Array) -> Variant:
    var out: Array = []
    if value is Array:
        if value.size() != keys.size():
            return null
        for item in value:
            if not (item is float or item is int):
                return null
            out.append(float(item))
        return out
    if value is Dictionary:
        for key in keys:
            var item = value.get(key)
            if not (item is float or item is int):
                return null
            out.append(float(item))
        return out
    return null
