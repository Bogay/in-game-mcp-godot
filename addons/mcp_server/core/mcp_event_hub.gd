extends RefCounted

## Game events for the io.modelcontextprotocol/events extension (2026-07-28).
## Game code registers event types and emits occurrences; clients receive them by
## polling (events/poll) or on a push stream (events/stream). Webhooks are not offered.
## Recent occurrences stay in a ring buffer per type, so clients can resume from a cursor.
## Cursors are "<epoch>.<seq>"; the epoch changes when the game restarts, so old cursors
## then report truncated: true.

signal list_changed()

const EXTENSION_ID := "io.modelcontextprotocol/events"
## Occurrences kept per event type.
const BUFFER_SIZE := 256
## Default and largest batch of events/poll.
const DEFAULT_MAX_EVENTS := 50
const MAX_EVENTS := 200
## How often clients should poll a live game.
const NEXT_POLL_MS := 1000
## Heartbeat bounds for push streams (the client may suggest a value in between).
const DEFAULT_HEARTBEAT_MS := 30000
const MIN_HEARTBEAT_MS := 5000
const MAX_HEARTBEAT_MS := 60000
## Most push streams open at once.
const MAX_STREAMS := 32

const ErrorCode = preload("res://addons/mcp_server/core/mcp_error_codes.gd")
const SUBSCRIPTION_ID_KEY := "io.modelcontextprotocol/subscriptionId"

class EventType extends RefCounted:
    var name: String
    var description: String
    var input_schema: Dictionary
    var payload_schema: Dictionary
    ## func(arguments: Dictionary, data: Dictionary) -> bool; invalid = default field matching
    var filter: Callable
    var buffer: Array = []    # occurrences with internal "_seq" and "_ticks"
    var next_seq := 1

class Stream extends RefCounted:
    signal ended()
    var context: RefCounted
    var event_name: String
    var arguments: Dictionary
    var subscription_id: Variant
    var heartbeat_ms: int
    var last_send_ms: int
    var cursor_seq: int

var types: Dictionary = {}       # name -> EventType
var streams: Dictionary = {}     # int -> Stream
var _next_stream_key := 1
var _epoch: String = Crypto.new().generate_random_bytes(4).hex_encode()

func register_event(event_name: String, description: String, payload_schema: Dictionary, input_schema: Dictionary = {}, filter: Callable = Callable()) -> void:
    var event_type := EventType.new()
    event_type.name = event_name
    event_type.description = description
    event_type.payload_schema = _object_schema(payload_schema)
    event_type.input_schema = _object_schema(input_schema)
    event_type.filter = filter
    var old: EventType = types.get(event_name)
    if old:
        # Re-registering (e.g. scene reload) keeps the history and cursors valid.
        event_type.buffer = old.buffer
        event_type.next_seq = old.next_seq
    types[event_name] = event_type
    list_changed.emit()

func unregister_event(event_name: String) -> void:
    if not types.erase(event_name):
        return
    for key in streams.keys():
        var stream: Stream = streams[key]
        if stream.event_name == event_name:
            _send(stream, "notifications/events/terminated", {
                "error": { "code": ErrorCode.NOT_FOUND, "message": "Event type removed", "data": { "kind": "event" } }
            })
            stream.ended.emit()
    list_changed.emit()

## events/list entries.
func manifests() -> Array:
    var out: Array = []
    for event_type in types.values():
        out.append({
            "name": event_type.name,
            "description": event_type.description,
            "delivery": ["poll", "push"],
            "inputSchema": event_type.input_schema,
            "payloadSchema": event_type.payload_schema,
        })
    return out

## Records an occurrence and pushes it to matching streams. Returns the occurrence.
func emit_event(event_name: String, data: Dictionary, event_id: String = "") -> Dictionary:
    var event_type: EventType = types.get(event_name)
    if event_type == null:
        push_warning("[MCP Events] emit_event('%s'): event type is not registered." % event_name)
        return {}
    var seq := event_type.next_seq
    event_type.next_seq += 1
    var occurrence := {
        "eventId": event_id if event_id != "" else "%s-%s-%d" % [event_name, _epoch, seq],
        "name": event_name,
        "timestamp": _iso_now(),
        "data": data,
        "_seq": seq,
        "_ticks": Time.get_ticks_msec(),
    }
    event_type.buffer.append(occurrence)
    if event_type.buffer.size() > BUFFER_SIZE:
        event_type.buffer.pop_front()
    for stream in streams.values():
        if stream.event_name == event_name and _matches(event_type, stream.arguments, data):
            stream.cursor_seq = seq
            _send(stream, "notifications/events/event", _public(occurrence, _cursor(seq)))
    return occurrence

## Checks a subscription. Returns {} when valid, else { "code", "message", "data"? }.
func validate_subscription(event_name: Variant, arguments: Variant) -> Dictionary:
    if not (event_name is String) or not types.has(event_name):
        return { "code": ErrorCode.NOT_FOUND, "message": "Unknown event: %s" % str(event_name), "data": { "kind": "event" } }
    if arguments != null and not (arguments is Dictionary):
        return { "code": ErrorCode.INVALID_PARAMS, "message": "Invalid params: arguments must be an object" }
    var required = types[event_name].input_schema.get("required", [])
    for key in required:
        if arguments == null or not arguments.has(key):
            return { "code": ErrorCode.INVALID_PARAMS, "message": "Invalid params: missing argument '%s'" % key }
    return {}

## events/poll. Assumes validate_subscription() passed.
func poll(event_name: String, arguments: Dictionary, cursor: Variant, max_age_ms: Variant, max_events: Variant) -> Dictionary:
    var event_type: EventType = types[event_name]
    var limit := DEFAULT_MAX_EVENTS
    if max_events is float or max_events is int:
        limit = clampi(int(max_events), 1, MAX_EVENTS)
    var start := _start_position(event_type, cursor, max_age_ms)
    var events: Array = []
    var position: int = start["seq"]
    var has_more := false
    for occurrence in event_type.buffer:
        if occurrence["_seq"] <= start["seq"] or occurrence["_ticks"] < start["min_ticks"]:
            continue
        if events.size() >= limit:
            has_more = true
            break
        position = occurrence["_seq"]
        if _matches(event_type, arguments, occurrence["data"]):
            events.append(_public(occurrence, null))
    if not has_more:
        position = event_type.next_seq - 1
    return {
        "events": events,
        "cursor": _cursor(position),
        "truncated": start["truncated"],
        "hasMore": has_more,
        "nextPollMs": NEXT_POLL_MS,
    }

## events/stream: opens a stream on the request context, replays from the cursor, then
## delivers live events until the client disconnects. Returns the final result payload.
func open_stream(context: RefCounted, subscription_id: Variant, event_name: String, arguments: Dictionary,
        cursor: Variant, max_age_ms: Variant, heartbeat_ms: Variant) -> Dictionary:
    if streams.size() >= MAX_STREAMS:
        return { "error": { "code": ErrorCode.RESOURCE_EXHAUSTED, "message": "Too many event streams", "data": { "limit": "streams", "max": MAX_STREAMS } } }
    var event_type: EventType = types[event_name]
    var stream := Stream.new()
    stream.context = context
    stream.event_name = event_name
    stream.arguments = arguments
    stream.subscription_id = subscription_id
    stream.heartbeat_ms = DEFAULT_HEARTBEAT_MS
    if heartbeat_ms is float or heartbeat_ms is int:
        stream.heartbeat_ms = clampi(int(heartbeat_ms), MIN_HEARTBEAT_MS, MAX_HEARTBEAT_MS)
    var start := _start_position(event_type, cursor, max_age_ms)
    stream.cursor_seq = start["seq"]
    var key := _next_stream_key
    _next_stream_key += 1
    streams[key] = stream
    _send(stream, "notifications/events/active", {
        "cursor": _cursor(start["seq"]),
        "truncated": start["truncated"],
        "heartbeatMs": stream.heartbeat_ms,
    })
    for occurrence in event_type.buffer.duplicate():
        if occurrence["_seq"] > start["seq"] and occurrence["_ticks"] >= start["min_ticks"]:
            stream.cursor_seq = occurrence["_seq"]
            if _matches(event_type, arguments, occurrence["data"]):
                _send(stream, "notifications/events/event", _public(occurrence, _cursor(occurrence["_seq"])))
    context.closed.connect(func(): stream.ended.emit())
    if context.is_open() and types.has(event_name):
        await stream.ended
    streams.erase(key)
    return { "_meta": { SUBSCRIPTION_ID_KEY: subscription_id } }

## Sends heartbeats on quiet streams. Called every frame by MCPServer.
func tick(now_ms: int) -> void:
    for stream in streams.values():
        if now_ms - stream.last_send_ms >= stream.heartbeat_ms:
            _send(stream, "notifications/events/heartbeat", { "cursor": _cursor(stream.cursor_seq) })

## Ends every stream (server stopping). Their requests get the final result.
func close_all() -> void:
    for stream in streams.values():
        stream.ended.emit()
    streams.clear()

## Where delivery starts: { "seq": last seq already seen, "min_ticks": int, "truncated": bool }.
func _start_position(event_type: EventType, cursor: Variant, max_age_ms: Variant) -> Dictionary:
    var head := event_type.next_seq - 1
    if not (cursor is String) or cursor == "":
        return { "seq": head, "min_ticks": 0, "truncated": false } # null cursor: start from now
    var parts: PackedStringArray = cursor.split(".")
    if parts.size() != 2 or parts[0] != _epoch or not parts[1].is_valid_int() or int(parts[1]) > head:
        # Not ours, or from before a restart: start from now and report the gap.
        return { "seq": head, "min_ticks": 0, "truncated": true }
    var seq := int(parts[1])
    var truncated := false
    var oldest: int = event_type.buffer[0]["_seq"] if not event_type.buffer.is_empty() else event_type.next_seq
    if seq + 1 < oldest:
        seq = oldest - 1
        truncated = true
    var min_ticks := 0
    if max_age_ms is float or max_age_ms is int:
        min_ticks = Time.get_ticks_msec() - int(max_age_ms)
        for occurrence in event_type.buffer:
            if occurrence["_seq"] > seq and occurrence["_ticks"] < min_ticks:
                truncated = true
                break
    return { "seq": seq, "min_ticks": min_ticks, "truncated": truncated }

## Default filter: every argument that is also a payload field must be equal.
## Arguments that are not payload fields (options) do not filter.
func _matches(event_type: EventType, arguments: Dictionary, data: Dictionary) -> bool:
    if event_type.filter.is_valid():
        return bool(event_type.filter.call(arguments, data))
    for key in arguments:
        if data.has(key) and not _same_value(data[key], arguments[key]):
            return false
    return true

## JSON numbers arrive as floats while payloads often hold ints: compare numbers by value.
static func _same_value(a: Variant, b: Variant) -> bool:
    if (a is int or a is float) and (b is int or b is float):
        return is_equal_approx(float(a), float(b))
    return typeof(a) == typeof(b) and a == b

func _cursor(seq: int) -> String:
    return "%s.%d" % [_epoch, seq]

static func _public(occurrence: Dictionary, cursor: Variant) -> Dictionary:
    var out := {
        "eventId": occurrence["eventId"],
        "name": occurrence["name"],
        "timestamp": occurrence["timestamp"],
        "data": occurrence["data"],
    }
    if cursor != null:
        out["cursor"] = cursor
    return out

func _send(stream: Stream, method: String, params: Dictionary) -> void:
    var payload := params.duplicate()
    payload["_meta"] = { SUBSCRIPTION_ID_KEY: stream.subscription_id }
    stream.last_send_ms = Time.get_ticks_msec()
    stream.context.send({ "jsonrpc": "2.0", "method": method, "params": payload })

static func _object_schema(schema: Dictionary) -> Dictionary:
    if schema.is_empty():
        return { "type": "object", "properties": {} }
    if not schema.has("type"):
        var full := { "type": "object" }
        full.merge(schema)
        return full
    return schema

static func _iso_now() -> String:
    var unix_ms := int(Time.get_unix_time_from_system() * 1000.0)
    return "%s.%03dZ" % [Time.get_datetime_string_from_unix_time(unix_ms / 1000, false), unix_ms % 1000]
