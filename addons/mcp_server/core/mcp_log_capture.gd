extends Logger

## Keeps the last engine messages (errors, warnings, prints) in memory so AI clients can
## read them with the get_game_logs tool. Godot calls these methods from any thread,
## so everything goes through a mutex and nothing here prints.
## MCPServer installs it with OS.add_logger() when the Logger class exists (Godot 4.5+).

## Most entries kept; older ones are dropped first.
const CAPACITY := 1000
## Longest message kept, in characters.
const MAX_MESSAGE_LENGTH := 2000

const LEVELS: PackedStringArray = ["info", "warning", "error"]

var _mutex := Mutex.new()
var _entries: Array = []
var _next_seq := 1

func _log_error(function: String, file: String, line: int, code: String, rationale: String,
        _editor_notify: bool, error_type: int, _script_backtraces: Array) -> void:
    var level := "warning" if error_type == ERROR_TYPE_WARNING else "error"
    var kind: String = ["error", "warning", "script", "shader"][clampi(error_type, 0, 3)]
    var message := rationale if rationale != "" else code
    _append({
        "level": level,
        "kind": kind,
        "message": message.left(MAX_MESSAGE_LENGTH),
        "source": "%s:%d" % [file, line],
        "function": function,
    })

func _log_message(message: String, error: bool) -> void:
    var text := message.strip_edges()
    if text == "":
        return
    _append({ "level": "error" if error else "info", "kind": "print", "message": text.left(MAX_MESSAGE_LENGTH) })

func _append(entry: Dictionary) -> void:
    _mutex.lock()
    entry["seq"] = _next_seq
    entry["time_ms"] = Time.get_ticks_msec()
    _next_seq += 1
    _entries.append(entry)
    if _entries.size() > CAPACITY:
        _entries.pop_front()
    _mutex.unlock()

## Entries with seq > after_seq at or above min_level, oldest first, at most `limit`.
## Returns { "entries": Array, "next_seq": int, "missed": bool }; missed is true when
## entries after after_seq were already dropped from the buffer.
func read(after_seq: int, min_level: String, limit: int) -> Dictionary:
    var min_index := maxi(LEVELS.find(min_level), 0)
    var out: Array = []
    _mutex.lock()
    var oldest: int = _entries[0]["seq"] if not _entries.is_empty() else _next_seq
    var missed := after_seq + 1 < oldest and after_seq < _next_seq - 1
    var last_seen := after_seq
    for entry in _entries:
        if entry["seq"] <= after_seq:
            continue
        if out.size() >= limit:
            break
        last_seen = entry["seq"]
        if LEVELS.find(entry["level"]) >= min_index:
            out.append(entry.duplicate())
    var next := last_seen if out.size() >= limit else _next_seq - 1
    _mutex.unlock()
    return { "entries": out, "next_seq": next, "missed": missed }
