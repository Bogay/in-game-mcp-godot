extends RefCounted

signal tools_changed()

## Registered tools registry: tool_name -> Object/Node (duck-typed)
var available_tools: Dictionary = {}

## Cached tool manifests list
var cached_manifests: Array = []

## Parameters mirrored into Mcp-Param-* headers: tool_name -> [{ "name": String, "path": Array }]
var _param_headers: Dictionary = {}

var _tool_name_regex: RegEx
## RFC 9110 token (1*tchar), the allowed form of an x-mcp-header name.
var _header_token_regex := RegEx.create_from_string("^[!#$%&'*+\\-.^_`|~0-9A-Za-z]+$")

# Nested ProxyMCPTool helper: renames a duck-typed tool (command group prefix)
# and forwards every optional hook in snake_case or PascalCase.
# Its static helpers are the one place that calls into user objects, which may be
# GDScript, C# or GDExtension (Rust, C++) classes: they are found by method name only.
class ProxyMCPTool extends MCPTool:
    var _base_tool: Object
    var _custom_name: String
    
    func _init(base_tool: Object, custom_name: String) -> void:
        _base_tool = base_tool
        _custom_name = custom_name
        
    func _forward(snake: String, pascal: String, fallback: Variant) -> Variant:
        return ProxyMCPTool.duck_call(_base_tool, snake, pascal, fallback)
    
    ## Calls the snake_case or PascalCase hook. Returns `fallback` when there is none, and
    ## also (with an error) when the hook returns another type than `fallback` has.
    static func duck_call(obj: Object, snake: String, pascal: String, fallback: Variant) -> Variant:
        var method := snake if obj.has_method(snake) else (pascal if obj.has_method(pascal) else "")
        if method == "":
            return fallback
        return checked(obj.call(method), fallback, obj, method)
    
    ## `value` when it has the type of `fallback` (StringName counts as String), else `fallback`.
    static func checked(value: Variant, fallback: Variant, obj: Object, method: String) -> Variant:
        if typeof(value) == typeof(fallback):
            return value
        if fallback is String and value is StringName:
            return String(value)
        report_once(obj, method, "%s.%s() returned %s, expected %s. Using the default." % [describe(obj), method, type_string(typeof(value)), type_string(typeof(fallback))])
        return fallback
    
    static var _reported := {}
    
    ## push_error once per object and hook: manifests are rebuilt on every registry change.
    static func report_once(obj: Object, method: String, message: String) -> void:
        var key := "%d:%s" % [obj.get_instance_id(), method]
        if not _reported.has(key):
            _reported[key] = true
            push_error("[MCP] " + message)
    
    ## Script file for script classes, the class name for GDExtension and engine classes.
    static func describe(obj: Object) -> String:
        var script = obj.get_script()
        if script is Script and script.resource_path != "":
            return script.resource_path.get_file()
        return obj.get_class()
    
    ## Runs execute/Execute. A returned Signal is awaited (GDExtension tools finish later
    ## by emitting it with one Dictionary). Anything but a Dictionary becomes a tool error.
    static func run_execute(obj: Object, args: Dictionary) -> Dictionary:
        var method := "execute" if obj.has_method("execute") else ("Execute" if obj.has_method("Execute") else "")
        if method == "":
            return { "isError": true, "content": [{"type": "text", "text": "Not Implemented"}] }
        var result = await obj.callv(method, [args])
        if result is Signal:
            result = await result
        if result is Dictionary:
            return result
        var msg := "Tool %s.%s() returned %s instead of a Dictionary." % [describe(obj), method, type_string(typeof(result))]
        push_error("[MCP] " + msg)
        return { "isError": true, "content": [{"type": "text", "text": msg}] }
        
    func get_tool_name() -> String:
        return _custom_name
        
    func get_description() -> String:
        return _forward("get_description", "GetDescription", "No description.")
        
    func get_input_schema() -> Dictionary:
        return _forward("get_input_schema", "GetInputSchema", {})
        
    func get_title() -> String:
        return _forward("get_title", "GetTitle", "")
        
    func get_annotations() -> Dictionary:
        return _forward("get_annotations", "GetAnnotations", {})
        
    func get_output_schema() -> Dictionary:
        return _forward("get_output_schema", "GetOutputSchema", {})
        
    func get_tool_metadata() -> Dictionary:
        return _forward("get_tool_metadata", "GetToolMetadata", {})
        
    func get_task_support() -> String:
        return _forward("get_task_support", "GetTaskSupport", "forbidden")
        
    func get_icons() -> Array:
        return _forward("get_icons", "GetIcons", [])
        
    func execute(args: Dictionary) -> Dictionary:
        return await ProxyMCPTool.run_execute(_base_tool, args)

func _init() -> void:
    _tool_name_regex = RegEx.new()
    _tool_name_regex.compile("^[a-zA-Z0-9_-]+$")

func register_tool(tool: Object) -> void:
    if not tool:
        push_error("[MCP Tool Registry] Cannot register null tool.")
        return
    if not ((tool.has_method("execute") or tool.has_method("Execute")) and (tool.has_method("get_tool_name") or tool.has_method("GetToolName"))):
        push_error("[MCP Tool Registry] Tool registration failed. Object must implement get_tool_name and execute methods.")
        return
    var tool_name = _get_duck_tool_name(tool)
    if not _validate_tool_name(tool_name):
        push_error("[MCP Tool Registry] Tool registration failed. Tool name '%s' must match '^[a-zA-Z0-9_-]{1,64}$'." % tool_name)
        return
    if not _check_param_headers(tool_name, tool):
        return
    available_tools[tool_name] = tool
    _rebuild_manifests()

func unregister_tool(tool: Object) -> void:
    if not tool:
        return
    var tool_name = _get_duck_tool_name(tool)
    if available_tools.has(tool_name) and available_tools[tool_name] == tool:
        available_tools.erase(tool_name)
        _rebuild_manifests()

func unregister_tool_name(tool_name: String) -> void:
    if available_tools.has(tool_name):
        available_tools.erase(tool_name)
        _rebuild_manifests()

## options: optional "title" (String), "annotations" (Dictionary) and "outputSchema" (Dictionary).
func register_function(tool_name: String, desc: String, schema: Dictionary, target: Callable, metadata: Dictionary = {}, options: Dictionary = {}) -> void:
    if not _validate_tool_name(tool_name):
        push_error("[MCP Tool Registry] Function registration failed. Tool name '%s' must match '^[a-zA-Z0-9_-]{1,64}$'." % tool_name)
        return
    var dynamic_tool = DynamicMCPTool.new(tool_name, desc, schema, target, metadata, options)
    if not _check_param_headers(tool_name, dynamic_tool):
        return
    var replacing = available_tools.has(tool_name)
    available_tools[tool_name] = dynamic_tool
    if replacing:
        # Rebuild so the old manifest is not listed twice under the same name.
        _rebuild_manifests()
        return
    cached_manifests.append(_get_duck_manifest(dynamic_tool))
    tools_changed.emit()

## Tools of a command group: MCPCommandGroup, or any object with get_tools()/GetTools()
## returning an Array of tools and an optional prefix (property or get_prefix()/GetPrefix()).
func _group_tools(group: Object) -> Array:
    var tools = _call_duck(group, "get_tools", "GetTools", [])
    return tools.filter(func(t): return t is Object and is_instance_valid(t))

func _group_prefix(group: Object) -> String:
    for property in ["prefix", "Prefix"]:
        if property in group:
            return str(group.get(property))
    return str(_call_duck(group, "get_prefix", "GetPrefix", ""))

func register_command_group(group: Object) -> void:
    if not group:
        return
    var prefix := _group_prefix(group)
    for tool in _group_tools(group):
        var tool_name = _get_duck_tool_name(tool)
        if prefix != "":
            tool_name = prefix + tool_name
        if not _validate_tool_name(tool_name):
            push_error("[MCP Tool Registry] Command group tool registration failed. Tool name '%s' must match '^[a-zA-Z0-9_-]{1,64}$'." % tool_name)
            continue
        var proxy = ProxyMCPTool.new(tool, tool_name)
        if not _check_param_headers(tool_name, proxy):
            continue
        available_tools[tool_name] = proxy
    _rebuild_manifests()

func unregister_command_group(group: Object) -> void:
    if not group:
        return
    var changed := false
    var prefix := _group_prefix(group)
    for tool in _group_tools(group):
        var tool_name = _get_duck_tool_name(tool)
        if prefix != "":
            tool_name = prefix + tool_name
        if available_tools.has(tool_name):
            available_tools.erase(tool_name)
            changed = true
    if changed:
        _rebuild_manifests()

## Parameters of a tool that clients mirror into Mcp-Param-{name} headers.
func get_param_headers(tool_name: String) -> Array:
    return _param_headers.get(tool_name, [])

## Validates x-mcp-header annotations and remembers them. Clients must drop tools with
## invalid annotations without telling anyone, so we refuse to register them instead.
func _check_param_headers(tool_name: String, tool: Object) -> bool:
    var found: Array = []
    var problem := _collect_param_headers(_get_duck_input_schema(tool), [], true, found)
    if problem == "":
        var seen := {}
        for entry in found:
            var lower: String = entry["name"].to_lower()
            if seen.has(lower):
                problem = "x-mcp-header '%s' is used twice (names are case-insensitive)" % entry["name"]
                break
            seen[lower] = true
    if problem != "":
        push_error("[MCP Tool Registry] Tool '%s' not registered: %s." % [tool_name, problem])
        return false
    if found.is_empty():
        _param_headers.erase(tool_name)
    else:
        _param_headers[tool_name] = found
    return true

## Walks a schema. x-mcp-header may only sit on string, integer or boolean properties
## reached through "properties" keys alone. Returns "" or the first problem.
func _collect_param_headers(schema: Variant, path: Array, reachable: bool, found: Array) -> String:
    if schema is Array:
        for item in schema:
            var problem := _collect_param_headers(item, path, false, found)
            if problem != "":
                return problem
        return ""
    if not (schema is Dictionary):
        return ""
    if schema.has("x-mcp-header"):
        var header_name = schema["x-mcp-header"]
        var where := "/".join(path) if not path.is_empty() else "(root)"
        if not reachable or path.is_empty():
            return "x-mcp-header at '%s' is not a property reachable through 'properties' only" % where
        if not (header_name is String) or _header_token_regex.search(header_name) == null:
            return "x-mcp-header at '%s' must be a non-empty HTTP token (letters, digits, !#$%%&'*+-.^_`|~)" % where
        if not ["string", "integer", "boolean"].has(schema.get("type")):
            return "x-mcp-header at '%s' needs type string, integer or boolean" % where
        found.append({ "name": header_name, "path": path.duplicate() })
    for key in schema:
        var child = schema[key]
        if key == "properties" and child is Dictionary:
            for prop in child:
                var child_path := path.duplicate()
                child_path.append(prop)
                var problem := _collect_param_headers(child[prop], child_path, reachable, found)
                if problem != "":
                    return problem
        elif child is Dictionary or child is Array:
            var problem := _collect_param_headers(child, path, false, found)
            if problem != "":
                return problem
    return ""

func _validate_tool_name(tool_name: String) -> bool:
    if tool_name.length() == 0 or tool_name.length() > 64:
        return false
    return _tool_name_regex.search(tool_name) != null

func _rebuild_manifests() -> void:
    cached_manifests.clear()
    for tool_name in available_tools:
        var tool = available_tools[tool_name]
        cached_manifests.append(_get_duck_manifest(tool))
    tools_changed.emit()

func _get_duck_tool_name(tool: Object) -> String:
    return _call_duck(tool, "get_tool_name", "GetToolName", "unnamed_tool")

func _get_duck_description(tool: Object) -> String:
    return _call_duck(tool, "get_description", "GetDescription", "No description.")

## Calls the snake_case or PascalCase variant of an optional hook (type-checked).
func _call_duck(tool: Object, snake: String, pascal: String, fallback: Variant) -> Variant:
    return ProxyMCPTool.duck_call(tool, snake, pascal, fallback)

## Guarantees a schema is an object schema (conformance requires "type": "object").
func _normalize_object_schema(schema: Variant) -> Dictionary:
    if not (schema is Dictionary):
        schema = {}
    if schema.is_empty() or not schema.has("type"):
        var full_schema = { "type": "object", "properties": {}, "required": [] }
        full_schema.merge(schema, true)
        return full_schema
    return schema

func _get_duck_input_schema(tool: Object) -> Dictionary:
    return _normalize_object_schema(_call_duck(tool, "get_input_schema", "GetInputSchema", {}))

func _get_duck_title(tool: Object) -> String:
    return _call_duck(tool, "get_title", "GetTitle", "")

func _get_duck_annotations(tool: Object) -> Dictionary:
    return _call_duck(tool, "get_annotations", "GetAnnotations", {})

## Returns the normalized output schema, or {} when the tool has none.
func _get_duck_output_schema(tool: Object) -> Dictionary:
    var schema = _call_duck(tool, "get_output_schema", "GetOutputSchema", {})
    if not (schema is Dictionary) or schema.is_empty():
        return {}
    return _normalize_object_schema(schema)

const TASK_SUPPORT_VALUES: PackedStringArray = ["forbidden", "optional", "required"]

## "forbidden", "optional" or "required". Unknown values fall back to "forbidden".
func get_task_support(tool: Object) -> String:
    var value: String = _call_duck(tool, "get_task_support", "GetTaskSupport", "forbidden")
    if not TASK_SUPPORT_VALUES.has(value):
        push_warning("[MCP Tool Registry] Tool '%s': invalid taskSupport '%s', using 'forbidden'." % [_get_duck_tool_name(tool), value])
        return "forbidden"
    return value

func _get_duck_manifest(tool: Object) -> Dictionary:
    var manifest: Dictionary
    if tool.has_method("to_manifest") or tool.has_method("ToManifest"):
        manifest = _call_duck(tool, "to_manifest", "ToManifest", {}).duplicate()
        if not manifest.has("name"):
            manifest["name"] = _get_duck_tool_name(tool)
    else:
        manifest = {
            "name": _get_duck_tool_name(tool),
            "description": _get_duck_description(tool),
            "inputSchema": _get_duck_input_schema(tool)
        }
        var title = _get_duck_title(tool)
        if title != "":
            manifest["title"] = title
        var annotations = _get_duck_annotations(tool)
        if not annotations.is_empty():
            manifest["annotations"] = annotations
        var output_schema = _get_duck_output_schema(tool)
        if not output_schema.is_empty():
            manifest["outputSchema"] = output_schema
        var task_support = get_task_support(tool)
        if task_support != "forbidden":
            manifest["execution"] = { "taskSupport": task_support }
        var icons = _call_duck(tool, "get_icons", "GetIcons", [])
        if icons is Array and not icons.is_empty():
            manifest["icons"] = icons
        
        var meta = {}
        if tool.has_method("get_tool_metadata") or tool.has_method("GetToolMetadata"):
            meta = _call_duck(tool, "get_tool_metadata", "GetToolMetadata", {})
        elif "tool_metadata" in tool and tool.tool_metadata is Dictionary:
            meta = tool.tool_metadata
            
        if not meta.is_empty():
            manifest["_meta"] = meta
    
    # Keep the advertised taskSupport in sync with what tools/call enforces.
    var support = get_task_support(tool)
    if support == "forbidden":
        manifest.erase("execution")
    else:
        manifest["execution"] = { "taskSupport": support }
    
    # Normalize schemas even when the tool built its own manifest.
    manifest["inputSchema"] = _normalize_object_schema(manifest.get("inputSchema", {}))
    if manifest.has("outputSchema"):
        if manifest["outputSchema"] is Dictionary and not manifest["outputSchema"].is_empty():
            manifest["outputSchema"] = _normalize_object_schema(manifest["outputSchema"])
        else:
            manifest.erase("outputSchema")
    return manifest

## Shapes a tool's result into a valid CallToolResult.
## - Tools with an outputSchema may return plain data; it becomes structuredContent.
## - structuredContent is mirrored as JSON text in content for older clients.
## - A missing structuredContent on a tool with an outputSchema becomes an error result.
func finalize_tool_result(tool: Object, result: Dictionary) -> Dictionary:
    var output = result.duplicate()
    var output_schema = _get_duck_output_schema(tool)
    var is_error = output.get("isError", false) == true
    var tool_name = _get_duck_tool_name(tool)
    
    if not output_schema.is_empty() and not is_error \
            and not output.has("structuredContent") and not output.has("content"):
        output = { "structuredContent": result.duplicate() }
    
    if output.has("structuredContent") and not output.has("content"):
        output["content"] = [{ "type": "text", "text": JSON.stringify(output["structuredContent"]) }]
    if not output.has("content"):
        output["content"] = []
    
    if output_schema.is_empty() or is_error:
        return output
    
    var structured = output.get("structuredContent")
    if not (structured is Dictionary):
        var msg = "Tool '%s' declares an outputSchema but returned no structuredContent object." % tool_name
        push_error("[MCP Tool Registry] " + msg)
        return { "isError": true, "content": [{ "type": "text", "text": msg }] }
    
    var required = output_schema.get("required", [])
    if required is Array:
        for key in required:
            if not structured.has(key):
                push_warning("[MCP Tool Registry] Tool '%s' structuredContent is missing required key '%s'." % [tool_name, key])
    return output

func execute_duck_tool(tool: Object, args: Dictionary) -> Dictionary:
    return await ProxyMCPTool.run_execute(tool, args)
