extends RefCounted

## One Streamable HTTP request and its response.
## The transport creates it for every POST; the protocol handler uses it to read
## headers, push messages on the response stream (progress, logs, subscription
## notifications) and notice when the client hangs up (cancellation in 2026-07-28).
## The response starts as plain JSON and turns into an SSE stream on the first send().

## The client closed the connection before the response was finished.
signal closed()

## Seconds between SSE keep-alive comments on an open stream.
const KEEPALIVE_INTERVAL_MS := 15000

const STATUS_TEXT := {
    200: "OK",
    202: "Accepted",
    400: "Bad Request",
    403: "Forbidden",
    404: "Not Found",
    500: "Internal Server Error",
}

## Request headers with lowercase names.
var headers: Dictionary = {}
## HTTP status of a plain JSON response. The protocol handler sets it for errors.
var http_status: int = 200
## Legacy Streamable HTTP session to echo in Mcp-Session-Id ("" for 2026-07-28 requests).
var session_id: String = ""

var _socket: StreamPeerTCP
var _cors_headers: String
var _streaming := false
var _done := false
var _closed := false
var _last_write_ms := 0

func _init(socket: StreamPeerTCP, p_headers: Dictionary, cors_headers: String) -> void:
    _socket = socket
    headers = p_headers
    _cors_headers = cors_headers

## Header value by case-insensitive name, or "" when absent.
func header(header_name: String) -> String:
    return str(headers.get(header_name.to_lower(), ""))

func has_header(header_name: String) -> bool:
    return headers.has(header_name.to_lower())

## False once the response was sent or the client went away.
func is_open() -> bool:
    return not _done and not _closed

func is_streaming() -> bool:
    return _streaming

## Writes a JSON-RPC message (notification) on the response stream.
## Returns false when the stream is already gone.
func send(message: Dictionary) -> bool:
    if not is_open():
        return false
    if not _streaming:
        _streaming = true
        _write(
            "HTTP/1.1 200 OK\r\n" +
            "Content-Type: text/event-stream\r\n" +
            "Cache-Control: no-cache\r\n" +
            "X-Accel-Buffering: no\r\n" +
            _session_header() +
            _cors_headers +
            "Connection: close\r\n\r\n"
        )
    _write("event: message\ndata: " + JSON.stringify(message) + "\n\n")
    return true

## Sends the final response and closes the connection. An empty text means
## "nothing to answer" (a notification): 202 Accepted.
func respond(text: String) -> void:
    if _done:
        return
    _done = true
    if _closed:
        return
    if _streaming:
        if text != "":
            _write("event: message\ndata: " + text + "\n\n")
    else:
        var status := http_status
        if text == "" and status == 200:
            status = 202
        _write(
            "HTTP/1.1 %d %s\r\n" % [status, STATUS_TEXT.get(status, "OK")] +
            "Content-Type: application/json\r\n" +
            "Content-Length: " + str(text.to_utf8_buffer().size()) + "\r\n" +
            _session_header() +
            _cors_headers +
            "Connection: close\r\n\r\n" +
            text
        )
    _socket.disconnect_from_host()

## Called by the transport every frame while the request is open.
func poll() -> void:
    if not is_open():
        return
    _socket.poll()
    if _socket.get_status() != StreamPeerTCP.STATUS_CONNECTED:
        _closed = true
        closed.emit()
        return
    if _streaming and Time.get_ticks_msec() - _last_write_ms >= KEEPALIVE_INTERVAL_MS:
        _write(": keepalive\n\n")

## Drops the connection without a response (server shutdown).
func abort() -> void:
    if not is_open():
        return
    _closed = true
    _socket.disconnect_from_host()
    closed.emit()

func _session_header() -> String:
    return "Mcp-Session-Id: " + session_id + "\r\n" if session_id != "" else ""

func _write(text: String) -> void:
    _last_write_ms = Time.get_ticks_msec()
    _socket.put_data(text.to_utf8_buffer())
