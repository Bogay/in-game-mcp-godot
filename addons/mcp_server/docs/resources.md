# Resources

Expose game data as MCP resources: static scripts, lambdas, templates and subscriptions.

You can expose static resource scripts or register dynamic lambda resources:

```gdscript
# Static Resource
var resource_node = MyStaticResource.new()
add_child(resource_node)
MCPServer.register_resource(resource_node)

# Dynamic Resource (Inline callback)
MCPServer.register_dynamic_resource(
    "godot://game/fps",
    "Engine FPS",
    "text/plain",
    "Provides current real-time frames per second.",
    func() -> String:
        return str(Engine.get_frames_per_second()),
    { "title": "FPS", "icons": [MCPServer.make_icon(my_texture.get_image())] }  # optional
)
```

## Resource templates

One template covers many resources, such as every story node or every unit. Clients find it with `resources/templates/list`, read concrete URIs, and can autocomplete variables with `completion/complete`. Only simple `{name}` variables are supported (RFC 6570 level 1); a variable never spans a `/`.

```gdscript
MCPServer.register_resource_template(
    "game://unit/{id}",
    "Unit",
    "application/json",
    "One unit's state.",
    func(params: Dictionary) -> String:
        return JSON.stringify(units[int(params.id)].to_dict()),
    # Completions: an Array of values (filtered by prefix) or a Callable(prefix) -> Array
    { "id": func(prefix: String) -> Array:
        return units.keys().map(str).filter(func(k): return k.begins_with(prefix)) }
)
```

## Subscriptions

Clients can `resources/subscribe` to any registered or template URI. Call `notify_resource_updated()` whenever the data behind a resource changes; it is safe to call every frame because updates are rate-limited (250 ms per URI and session) and the last change is always delivered:

```gdscript
func _on_deck_changed() -> void:
    MCPServer.notify_resource_updated("cards://deck")
```
