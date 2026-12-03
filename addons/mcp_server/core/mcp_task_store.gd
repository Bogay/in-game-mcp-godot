extends RefCounted

## In-memory store for MCP tasks.
## Two wire formats share it:
## - "legacy": core tasks of protocol 2025-11-25 (task-augmented tools/call). A task
##   belongs to the session that created it; other sessions cannot see it.
## - "modern": the io.modelcontextprotocol/tasks extension (2026-07-28). There are no
##   sessions; the unguessable task ID is what grants access.
## Tasks are lost when the game exits.

## Emitted on every status change, so the server can notify clients.
signal status_changed(record: TaskRecord)

const ERA_LEGACY := "legacy"
const ERA_MODERN := "modern"
## Session ID used for modern tasks (never a real session).
const MODERN_SESSION := "~modern"

const STATUS_WORKING := "working"
const STATUS_INPUT_REQUIRED := "input_required"
const STATUS_COMPLETED := "completed"
const STATUS_FAILED := "failed"
const STATUS_CANCELLED := "cancelled"
const TERMINAL_STATUSES: PackedStringArray = [STATUS_COMPLETED, STATUS_FAILED, STATUS_CANCELLED]

## Retention bounds in milliseconds. Clients may request a ttl; we clamp it.
const DEFAULT_TTL_MS := 300000   # 5 minutes
const MIN_TTL_MS := 10000        # 10 seconds
const MAX_TTL_MS := 3600000      # 1 hour
const POLL_INTERVAL_MS := 1000
const LIST_PAGE_SIZE := 50

## One task. Waiters await `changed` and re-check the status.
class TaskRecord extends RefCounted:
    signal changed()
    var task_id: String
    var session_id: String
    var tool_name: String
    var tool: WeakRef
    var status: String = "working"
    var status_message: String = ""
    var created_at_ms: int      # Unix time, for ISO timestamps
    var updated_at_ms: int
    var expires_at_ticks: int   # Time.get_ticks_msec() deadline
    var ttl_ms: int
    var result: Dictionary = {}
    var era: String = "legacy"
    ## Modern failed tasks: the JSON-RPC error object.
    var error: Dictionary = {}
    ## Modern input_required tasks: requests still waiting for tasks/update.
    var input_requests: Dictionary = {}
    ## Modern: answers received through tasks/update.
    var input_responses: Dictionary = {}

## task_id -> TaskRecord, in creation order (Dictionary keeps insertion order).
var _tasks: Dictionary = {}
var _crypto := Crypto.new()

static func is_terminal(status: String) -> bool:
    return TERMINAL_STATUSES.has(status)

## Creates a working task. requested_ttl may be null (use default).
func create(session_id: String, tool_name: String, tool: Object, requested_ttl: Variant, era: String = ERA_LEGACY) -> TaskRecord:
    var ttl := DEFAULT_TTL_MS
    if requested_ttl is float or requested_ttl is int:
        ttl = clampi(int(requested_ttl), MIN_TTL_MS, MAX_TTL_MS)
    var now := _unix_ms()
    var record := TaskRecord.new()
    record.task_id = _crypto.generate_random_bytes(16).hex_encode()
    record.session_id = session_id
    record.era = era
    record.tool_name = tool_name
    record.tool = weakref(tool)
    record.created_at_ms = now
    record.updated_at_ms = now
    record.ttl_ms = ttl
    record.expires_at_ticks = Time.get_ticks_msec() + ttl
    _tasks[record.task_id] = record
    return record

## Forgets a task that was never shown to the client.
func discard(record: TaskRecord) -> void:
    _tasks.erase(record.task_id)

## Returns the task only if it belongs to session_id; null otherwise.
func get_task(session_id: String, task_id: String) -> TaskRecord:
    var record: TaskRecord = _tasks.get(task_id)
    if record == null or record.session_id != session_id:
        return null
    return record

## Finds a task by ID alone. For game code that only knows the ID.
func get_task_any_session(task_id: String) -> TaskRecord:
    return _tasks.get(task_id)

## Paginated list for one session. Returns { "tasks": Array, "nextCursor": String or "" },
## or {} when the cursor is invalid.
func list_tasks(session_id: String, cursor: Variant) -> Dictionary:
    var offset := 0
    if cursor is String and cursor != "":
        if not cursor.is_valid_int() or int(cursor) < 0:
            return {}
        offset = int(cursor)
    var mine: Array = []
    for record in _tasks.values():
        if record.session_id == session_id:
            mine.append(record)
    var page: Array = []
    for i in range(offset, mini(offset + LIST_PAGE_SIZE, mine.size())):
        page.append(to_dict(mine[i]))
    var next := ""
    if offset + LIST_PAGE_SIZE < mine.size():
        next = str(offset + LIST_PAGE_SIZE)
    return { "tasks": page, "nextCursor": next }

## Moves a task to a new status. Terminal tasks never change again.
## Returns false if the task was already terminal.
func set_status(record: TaskRecord, status: String, message: String = "", result: Dictionary = {}) -> bool:
    if is_terminal(record.status):
        return false
    record.status = status
    record.status_message = message
    if is_terminal(status):
        record.result = result
        # Keep finished tasks for their ttl so the client can still fetch the result.
        record.expires_at_ticks = Time.get_ticks_msec() + record.ttl_ms
    record.updated_at_ms = _unix_ms()
    status_changed.emit(record)
    record.changed.emit()
    return true

## Ends a task with a failure. Modern tasks carry a JSON-RPC error object,
## legacy tasks an error tool result.
func fail(record: TaskRecord, message: String, code: int = -32603) -> bool:
    if record.era == ERA_MODERN:
        record.error = { "code": code, "message": message }
    return set_status(record, STATUS_FAILED, message, _error_result(message))

## Updates the human-readable message of a running task.
func set_message(record: TaskRecord, message: String) -> void:
    if is_terminal(record.status) or record.status_message == message:
        return
    record.status_message = message
    record.updated_at_ms = _unix_ms()
    status_changed.emit(record)
    record.changed.emit()

## Removes expired tasks and fails tasks whose tool is gone (scene changed or freed).
## is_tool_registered: Callable(tool_name: String, tool: Object) -> bool
func sweep(is_tool_registered: Callable) -> void:
    var now := Time.get_ticks_msec()
    for task_id in _tasks.keys():
        var record: TaskRecord = _tasks[task_id]
        if not is_terminal(record.status):
            var tool = record.tool.get_ref()
            if tool == null or not is_tool_registered.call(record.tool_name, tool):
                fail(record, "The tool '%s' was removed before the task finished (scene changed?)." % record.tool_name)
                continue
        if now >= record.expires_at_ticks:
            if not is_terminal(record.status):
                fail(record, "Task expired after %d ms before it finished." % record.ttl_ms)
            _tasks.erase(task_id)
            record.changed.emit() # wake tasks/result waiters so they see it is gone

## Cancels and drops every task of a session (session ended).
func drop_session(session_id: String) -> void:
    for task_id in _tasks.keys():
        var record: TaskRecord = _tasks[task_id]
        if record.session_id != session_id:
            continue
        if not is_terminal(record.status):
            set_status(record, STATUS_CANCELLED, "Session ended.", _error_result("Task cancelled: session ended."))
        _tasks.erase(task_id)
        record.changed.emit()

## Cancels and drops every task (server stopped).
func clear() -> void:
    var sessions := {}
    for record in _tasks.values():
        sessions[record.session_id] = true
    for session_id in sessions:
        drop_session(session_id)

func has_task(task_id: String) -> bool:
    return _tasks.has(task_id)

## Wire format of a task (the Task type in the spec).
func to_dict(record: TaskRecord) -> Dictionary:
    var task := {
        "taskId": record.task_id,
        "status": record.status,
        "createdAt": _iso(record.created_at_ms),
        "lastUpdatedAt": _iso(record.updated_at_ms),
        "ttl": record.ttl_ms,
        "pollInterval": POLL_INTERVAL_MS
    }
    if record.status_message != "":
        task["statusMessage"] = record.status_message
    return task

## Wire format of a modern task (DetailedTask of the tasks extension):
## completed tasks inline their result, failed ones the error, and
## input_required ones the requests still waiting for an answer.
func to_detailed_dict(record: TaskRecord) -> Dictionary:
    var task := to_basic_dict(record)
    match record.status:
        STATUS_COMPLETED:
            var payload: Dictionary = record.result.duplicate(true)
            var meta = payload.get("_meta")
            if meta is Dictionary:
                meta.erase("io.modelcontextprotocol/related-task")
                if meta.is_empty():
                    payload.erase("_meta")
            task["result"] = payload
        STATUS_FAILED:
            task["error"] = record.error if not record.error.is_empty() else { "code": -32603, "message": record.status_message }
        STATUS_INPUT_REQUIRED:
            task["inputRequests"] = record.input_requests.duplicate(true)
    return task

## Modern Task fields without result, error or input requests.
func to_basic_dict(record: TaskRecord) -> Dictionary:
    var task := {
        "taskId": record.task_id,
        "status": record.status,
        "createdAt": _iso(record.created_at_ms),
        "lastUpdatedAt": _iso(record.updated_at_ms),
        "ttlMs": record.ttl_ms,
        "pollIntervalMs": POLL_INTERVAL_MS
    }
    if record.status_message != "":
        task["statusMessage"] = record.status_message
    return task

static func _error_result(text: String) -> Dictionary:
    return { "isError": true, "content": [{ "type": "text", "text": text }] }

static func _unix_ms() -> int:
    return int(Time.get_unix_time_from_system() * 1000.0)

static func _iso(unix_ms: int) -> String:
    # get_datetime_string_from_unix_time treats the value as UTC.
    return "%s.%03dZ" % [Time.get_datetime_string_from_unix_time(unix_ms / 1000, false), unix_ms % 1000]
