#!/bin/bash
# Workshop pre-check. Run before the workshop (no game needed),
# and again with --server after you start the game.
#   ./workshop/precheck.sh
#   ./workshop/precheck.sh --server [port]

REQUIRED_MINOR="4.6"
PORT="${2:-9090}"
FAIL=0
ok()  { echo "  [OK]   $1"; }
bad() { echo "  [FAIL] $1"; FAIL=1; }

find_godot() {
    if [ -x ./bin/godot ]; then echo ./bin/godot
    elif command -v godot >/dev/null 2>&1; then echo godot
    fi
}

if [ "$1" = "--server" ]; then
    echo "Checking MCP server on port $PORT ..."
    if ! command -v curl >/dev/null 2>&1; then bad "curl not found"; exit 1; fi
    RESP=$(curl -s -m 5 -X POST "http://127.0.0.1:$PORT/sse" \
        -H 'Content-Type: application/json' \
        -H 'Accept: application/json, text/event-stream' \
        -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"precheck","version":"0"}}}')
    if echo "$RESP" | grep -q '"protocolVersion"'; then
        ok "Server answered the initialize request"
    else
        bad "No valid answer from http://127.0.0.1:$PORT/sse (is the game running?)"
    fi
else
    echo "Checking your setup ..."
    GODOT=$(find_godot)
    if [ -z "$GODOT" ]; then
        bad "Godot not found (put it on PATH or at ./bin/godot)"
    else
        VER=$("$GODOT" --version 2>/dev/null | head -n1)
        MAJOR=$(echo "$VER" | cut -d. -f1)
        MINOR=$(echo "$VER" | cut -d. -f2)
        if [ "$MAJOR" -gt 4 ] 2>/dev/null || { [ "$MAJOR" -eq 4 ] && [ "$MINOR" -ge 6 ]; } 2>/dev/null; then
            ok "Godot version $VER"
        else
            bad "Godot version is '$VER'. Need $REQUIRED_MINOR or newer (standard edition)"
        fi
    fi
    if (echo > /dev/tcp/127.0.0.1/$PORT) >/dev/null 2>&1; then
        bad "Port $PORT is already in use. Close the other program."
    else
        ok "Port $PORT is free"
    fi
    if [ -f project.godot ]; then ok "Running from project folder"; else bad "Run this from the project folder (project.godot not found)"; fi
fi

echo
if [ $FAIL -eq 0 ]; then echo "All checks passed."; else echo "Some checks failed. See workshop/TROUBLESHOOTING.md."; fi
exit $FAIL
