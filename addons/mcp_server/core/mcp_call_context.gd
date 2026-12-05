extends RefCounted
class_name MCPCallContext

## One tool call, with the helpers a tool needs, so it does not pass `args` around:
##
##     func heal(amount: int, ctx: MCPCallContext) -> String:   # register_method injects ctx
##         ctx.log("info", "healing %d" % amount)
##         ...
##
## Any tool can get one with MCPServer.get_context(args). Middleware receives it too.

const MODERN_VERSION_META := "io.modelcontextprotocol/protocolVersion"

## Name of the tool being called.
var tool_name: String = ""
## The client's arguments, without the server's `_meta`.
var arguments: Dictionary = {}
## The full args the tool receives (with `_meta`); pass them to MCPServer APIs.
var args: Dictionary = {}
## "2026-07-28" for stateless requests, "legacy" for session-based ones.
var era: String = "legacy"
## Free space for middleware (e.g. a user ID or a start time) that later middleware or the tool reads.
var metadata: Dictionary = {}

var _server: Node

func _init(server: Node, call_args: Dictionary) -> void:
    _server = server
    args = call_args
    arguments = call_args.duplicate()
    arguments.erase("_meta")
    var meta = call_args.get("_meta", {})
    if meta is Dictionary:
        tool_name = str(meta.get("tool_name", ""))
        if meta.has(MODERN_VERSION_META):
            era = str(meta[MODERN_VERSION_META])
        if meta.get("_ctx_metadata") is Dictionary:
            metadata = meta["_ctx_metadata"]
        else:
            meta["_ctx_metadata"] = metadata

## The task ID when this call runs as a task, else "".
var task_id: String:
    get:
        return _server.get_task_id(args)

func is_task() -> bool:
    return task_id != ""

## False once the caller stopped waiting (task cancelled, stream closed, call timed out).
## Long-running tools check it and stop their game-side work.
func is_active() -> bool:
    return _server.is_request_active(args)

## A log message for this call ("debug" ... "emergency").
func log(level: String, data: Variant, logger: String = "") -> void:
    _server.send_log_message(level, data, logger, args)

## Progress for this call, if the client asked for it (a progressToken). No-op otherwise.
func progress(value: float, total: float = 0.0, message: String = "") -> void:
    var meta = args.get("_meta", {})
    var token = meta.get("progressToken") if meta is Dictionary else null
    if token != null:
        _server.send_progress(token, value, total, message)

## The status message of the task this call runs as (no-op outside tasks).
func set_status(message: String) -> void:
    if is_task():
        _server.set_task_status_message(task_id, message)

## See MCPServer.input_required().
func input_required(input_requests: Dictionary, state: Dictionary = {}) -> Dictionary:
    return _server.input_required(input_requests, state)

## The client's answer to one input request key, or null.
func get_input(key: String) -> Variant:
    return _server.get_input_response(args, key)

## The state passed to input_required() in the previous round ({} on the first call).
func get_state() -> Dictionary:
    return _server.get_request_state(args)

## Whether the client declared a capability ("elicitation", "sampling", "roots") or extension ID.
func supports(capability: String) -> bool:
    return _server.client_supports(args, capability)

## Waits for answers in the middle of a call (inside tasks). See MCPServer.request_input().
func request_input(input_requests: Dictionary) -> Dictionary:
    return await _server.request_input(args, input_requests)
