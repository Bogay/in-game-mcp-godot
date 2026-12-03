extends RefCounted

signal resources_changed()

## Registered resources: URI -> Object (duck-typed)
var available_resources: Dictionary = {}

## Cached resource manifests list
var cached_manifests: Array = []

## Resource templates: uri_template -> TemplateEntry
var resource_templates: Dictionary = {}

## Cached resources/templates/list entries
var cached_template_manifests: Array = []

## Most completion values a client gets at once (spec limit).
const MAX_COMPLETIONS := 100

## A parameterized resource such as "vn://node/{id}" (RFC 6570 level 1: simple {var} only).
class TemplateEntry extends RefCounted:
    var uri_template: String
    var name: String
    var mime_type: String
    var description: String
    var read_callback: Callable   # func(params: Dictionary) -> String | Dictionary | PackedByteArray
    var completions: Dictionary   # var name -> Array of values or Callable(prefix: String) -> Array
    var variables: PackedStringArray = []
    var regex: RegEx

const DynamicMCPResourceClass = preload("res://addons/mcp_server/dynamic_mcp_resource.gd")

func register_resource(resource: Object) -> void:
    if not resource:
        push_error("[MCP Resource Registry] Cannot register null resource.")
        return
    if not (resource.has_method("get_uri") or resource.has_method("GetUri")):
        push_error("[MCP Resource Registry] Resource must implement get_uri.")
        return
        
    var uri = _get_duck_uri(resource)
    available_resources[uri] = resource
    _rebuild_manifests()

func unregister_resource(resource: Object) -> void:
    if not resource:
        return
    var uri = _get_duck_uri(resource)
    if available_resources.get(uri) == resource:
        available_resources.erase(uri)
        _rebuild_manifests()

func unregister_uri(uri: String) -> void:
    if available_resources.has(uri):
        available_resources.erase(uri)
        _rebuild_manifests()

func register_dynamic_resource(uri: String, name: String, mime_type: String, desc: String, read_callback: Callable, options: Dictionary = {}) -> void:
    var dynamic_res = DynamicMCPResourceClass.new(uri, name, mime_type, desc, read_callback, options)
    available_resources[uri] = dynamic_res
    _rebuild_manifests()

## Registers a parameterized resource. read_callback receives the URI variables:
##   register_resource_template("vn://node/{id}", "Story node", "application/json", "...",
##       func(params): return JSON.stringify(nodes[params.id]),
##       { "id": func(prefix): return nodes.keys().filter(func(k): return k.begins_with(prefix)) })
func register_resource_template(uri_template: String, name: String, mime_type: String, desc: String, read_callback: Callable, completions: Dictionary = {}) -> void:
    var entry := TemplateEntry.new()
    entry.uri_template = uri_template
    entry.name = name
    entry.mime_type = mime_type
    entry.description = desc
    entry.read_callback = read_callback
    entry.completions = completions
    var pattern := "^"
    var rest := uri_template
    while true:
        var open := rest.find("{")
        if open == -1:
            pattern += _regex_escape(rest)
            break
        var close := rest.find("}", open)
        if close == -1:
            push_error("[MCP Resource Registry] Unclosed '{' in URI template '%s'." % uri_template)
            return
        var var_name := rest.substr(open + 1, close - open - 1)
        if not var_name.is_valid_identifier():
            push_error("[MCP Resource Registry] Only simple {name} variables are supported (got '{%s}')." % var_name)
            return
        pattern += _regex_escape(rest.substr(0, open)) + "([^/?#]+)"
        entry.variables.append(var_name)
        rest = rest.substr(close + 1)
    entry.regex = RegEx.create_from_string(pattern + "$")
    resource_templates[uri_template] = entry
    _rebuild_manifests()

func unregister_resource_template(uri_template: String) -> void:
    if resource_templates.erase(uri_template):
        _rebuild_manifests()

## Finds the template that matches a concrete URI.
## Returns { "entry": TemplateEntry, "params": Dictionary } or {}.
func match_template(uri: String) -> Dictionary:
    for entry in resource_templates.values():
        var m: RegExMatch = entry.regex.search(uri)
        if m:
            var params := {}
            for i in entry.variables.size():
                params[entry.variables[i]] = m.get_string(i + 1).uri_decode()
            return { "entry": entry, "params": params }
    return {}

func read_template(entry: TemplateEntry, params: Dictionary) -> Dictionary:
    if not entry.read_callback.is_valid():
        return { "text": "Read callback is invalid or has been freed." }
    @warning_ignore("redundant_await")
    var result = await entry.read_callback.call(params)
    return _coerce_read_result(result)

## Values for completion/complete on a template variable. Returns the spec "completion" object.
func complete_template_argument(uri_template: String, arg_name: String, prefix: String) -> Dictionary:
    var entry: TemplateEntry = resource_templates.get(uri_template)
    var values: Array = []
    if entry and entry.completions.has(arg_name):
        var source = entry.completions[arg_name]
        if source is Callable and source.is_valid():
            @warning_ignore("redundant_await")
            var produced = await source.call(prefix)
            if produced is Array:
                values = produced
        elif source is Array:
            for v in source:
                if str(v).begins_with(prefix):
                    values.append(v)
    return make_completion(values)

## Builds the "completion" object, capped at MAX_COMPLETIONS.
static func make_completion(values: Array) -> Dictionary:
    var strings: Array = []
    for v in values:
        strings.append(str(v))
    return {
        "values": strings.slice(0, MAX_COMPLETIONS),
        "total": strings.size(),
        "hasMore": strings.size() > MAX_COMPLETIONS
    }

## True for a registered URI or one matching a template.
func has_uri(uri: String) -> bool:
    return available_resources.has(uri) or not match_template(uri).is_empty()

static func _regex_escape(text: String) -> String:
    var out := ""
    for c in text:
        if "\\^$.|?*+()[]{}".contains(c):
            out += "\\"
        out += c
    return out

static func _coerce_read_result(result: Variant) -> Dictionary:
    if result is Dictionary:
        return result
    elif result is String:
        return { "text": result }
    elif result is PackedByteArray:
        return { "blob": Marshalls.raw_to_base64(result) }
    return { "text": str(result) }

func _rebuild_manifests() -> void:
    cached_manifests.clear()
    for uri in available_resources:
        var res = available_resources[uri]
        cached_manifests.append(_get_duck_manifest(res))
    cached_template_manifests.clear()
    for entry in resource_templates.values():
        var manifest := { "uriTemplate": entry.uri_template, "name": entry.name, "mimeType": entry.mime_type }
        if entry.description != "":
            manifest["description"] = entry.description
        cached_template_manifests.append(manifest)
    resources_changed.emit()

func _get_duck_uri(resource: Object) -> String:
    if resource.has_method("get_uri"):
        return resource.get_uri()
    elif resource.has_method("GetUri"):
        return resource.GetUri()
    return ""

func _get_duck_name(resource: Object) -> String:
    if resource.has_method("get_name"):
        return resource.get_name()
    elif resource.has_method("GetName"):
        return resource.GetName()
    return "Unnamed Resource"

func _get_duck_mime_type(resource: Object) -> String:
    if resource.has_method("get_mime_type"):
        return resource.get_mime_type()
    elif resource.has_method("GetMimeType"):
        return resource.GetMimeType()
    return "text/plain"

func _get_duck_description(resource: Object) -> String:
    if resource.has_method("get_description"):
        return resource.get_description()
    elif resource.has_method("GetDescription"):
        return resource.GetDescription()
    return ""

func _get_duck_manifest(resource: Object) -> Dictionary:
    if resource.has_method("to_manifest"):
        return resource.to_manifest()
    elif resource.has_method("ToManifest"):
        return resource.ToManifest()
        
    var manifest = {
        "uri": _get_duck_uri(resource),
        "name": _get_duck_name(resource),
        "mimeType": _get_duck_mime_type(resource)
    }
    var desc = _get_duck_description(resource)
    if desc != "":
        manifest["description"] = desc
    return manifest

func read_duck_resource(resource: Object) -> Dictionary:
    if resource.has_method("read"):
        @warning_ignore("redundant_await")
        return await resource.read()
    elif resource.has_method("Read"):
        @warning_ignore("redundant_await")
        return await resource.Read()
    return { "text": "" }
