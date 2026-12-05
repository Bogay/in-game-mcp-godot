extends RefCounted

## Checks tool arguments against a tool's input schema (a JSON Schema subset):
## type (also arrays of types; "integer" accepts whole floats, since JSON numbers arrive
## as floats), required, properties, additionalProperties: false, enum, const,
## minimum / maximum / exclusiveMinimum / exclusiveMaximum, minLength / maxLength, pattern,
## items, minItems / maxItems, anyOf, oneOf. Other keywords are ignored.

## Most problems reported at once (the model fixes them in one retry).
const MAX_ERRORS := 10

## Returns a list of problems such as "/amount: expected integer, got \"ten\"" ([] when valid).
static func validate(value: Variant, schema: Variant) -> PackedStringArray:
    var errors := PackedStringArray()
    _check(value, schema, "", errors)
    return errors

## A tool error result listing the problems.
static func error_result(tool_name: String, errors: PackedStringArray) -> Dictionary:
    var lines := PackedStringArray(["Invalid arguments for '%s':" % tool_name])
    for e in errors:
        lines.append("- " + e)
    return { "isError": true, "content": [{ "type": "text", "text": "\n".join(lines) }] }

static func _check(value: Variant, schema: Variant, path: String, errors: PackedStringArray) -> void:
    if errors.size() >= MAX_ERRORS or not (schema is Dictionary):
        return
    var where := path if path != "" else "(arguments)"
    if schema.has("type") and not _type_matches(value, schema["type"]):
        errors.append("%s: expected %s, got %s" % [where, _type_names(schema["type"]), _show(value)])
        return
    if schema.has("const") and not _equal(value, schema["const"]):
        errors.append("%s: must be %s" % [where, _show(schema["const"])])
    if schema.get("enum") is Array and not schema["enum"].any(func(option): return _equal(value, option)):
        errors.append("%s: must be one of %s, got %s" % [where, _show(schema["enum"]), _show(value)])
    if value is int or value is float:
        _check_number(float(value), schema, where, errors)
    elif value is String:
        _check_string(value, schema, where, errors)
    elif value is Array:
        _check_array(value, schema, path, errors)
    elif value is Dictionary:
        _check_object(value, schema, path, errors)
    if schema.get("anyOf") is Array:
        if not schema["anyOf"].any(func(option): return validate(value, option).is_empty()):
            errors.append("%s: does not match any of the allowed shapes" % where)
    if schema.get("oneOf") is Array:
        var matches: int = schema["oneOf"].filter(func(option): return validate(value, option).is_empty()).size()
        if matches != 1:
            errors.append("%s: must match exactly one of the allowed shapes (matches %d)" % [where, matches])

static func _check_number(n: float, schema: Dictionary, where: String, errors: PackedStringArray) -> void:
    if _is_number(schema.get("minimum")) and n < float(schema["minimum"]):
        errors.append("%s: must be >= %s, got %s" % [where, _show(schema["minimum"]), _show(n)])
    if _is_number(schema.get("maximum")) and n > float(schema["maximum"]):
        errors.append("%s: must be <= %s, got %s" % [where, _show(schema["maximum"]), _show(n)])
    if _is_number(schema.get("exclusiveMinimum")) and n <= float(schema["exclusiveMinimum"]):
        errors.append("%s: must be > %s, got %s" % [where, _show(schema["exclusiveMinimum"]), _show(n)])
    if _is_number(schema.get("exclusiveMaximum")) and n >= float(schema["exclusiveMaximum"]):
        errors.append("%s: must be < %s, got %s" % [where, _show(schema["exclusiveMaximum"]), _show(n)])

static func _check_string(s: String, schema: Dictionary, where: String, errors: PackedStringArray) -> void:
    if _is_number(schema.get("minLength")) and s.length() < int(schema["minLength"]):
        errors.append("%s: must have at least %d characters" % [where, int(schema["minLength"])])
    if _is_number(schema.get("maxLength")) and s.length() > int(schema["maxLength"]):
        errors.append("%s: must have at most %d characters" % [where, int(schema["maxLength"])])
    if schema.get("pattern") is String:
        var regex := RegEx.create_from_string(schema["pattern"])
        if regex.is_valid() and regex.search(s) == null:
            errors.append("%s: must match the pattern %s" % [where, schema["pattern"]])

static func _check_array(arr: Array, schema: Dictionary, path: String, errors: PackedStringArray) -> void:
    var where := path if path != "" else "(arguments)"
    if _is_number(schema.get("minItems")) and arr.size() < int(schema["minItems"]):
        errors.append("%s: must have at least %d items" % [where, int(schema["minItems"])])
    if _is_number(schema.get("maxItems")) and arr.size() > int(schema["maxItems"]):
        errors.append("%s: must have at most %d items" % [where, int(schema["maxItems"])])
    if schema.get("items") is Dictionary:
        for i in arr.size():
            _check(arr[i], schema["items"], "%s/%d" % [path, i], errors)

static func _check_object(obj: Dictionary, schema: Dictionary, path: String, errors: PackedStringArray) -> void:
    var properties: Dictionary = schema["properties"] if schema.get("properties") is Dictionary else {}
    if schema.get("required") is Array:
        for key in schema["required"]:
            if not obj.has(key):
                errors.append("%s/%s: is required" % [path, key])
    for key in obj:
        if key == "_meta" and path == "":
            continue # the server's own metadata
        if properties.has(key):
            _check(obj[key], properties[key], "%s/%s" % [path, key], errors)
        elif schema.get("additionalProperties") is bool and not schema["additionalProperties"]:
            errors.append("%s/%s: is not a known parameter (known: %s)" % [path, key, ", ".join(PackedStringArray(properties.keys()))])
        elif schema.get("additionalProperties") is Dictionary:
            _check(obj[key], schema["additionalProperties"], "%s/%s" % [path, key], errors)

static func _type_matches(value: Variant, type_spec: Variant) -> bool:
    if type_spec is Array:
        return type_spec.any(func(t): return _type_matches(value, t))
    match str(type_spec):
        "object": return value is Dictionary
        "array": return value is Array
        "string": return value is String
        "boolean": return value is bool
        "null": return value == null
        "number": return value is int or value is float
        "integer": return value is int or (value is float and is_finite(value) and value == floorf(value))
    return true # unknown type names are not our business

static func _type_names(type_spec: Variant) -> String:
    if type_spec is Array:
        return " or ".join(PackedStringArray(type_spec.map(func(t): return str(t))))
    return str(type_spec)

static func _is_number(v: Variant) -> bool:
    return v is int or v is float

## JSON numbers arrive as floats: 3 and 3.0 are equal here.
static func _equal(a: Variant, b: Variant) -> bool:
    if _is_number(a) and _is_number(b):
        return is_equal_approx(float(a), float(b))
    return typeof(a) == typeof(b) and a == b

static func _show(v: Variant) -> String:
    if v is float and v == floorf(v) and absf(v) < 1e15:
        return str(int(v))
    return JSON.stringify(v)
