#!/bin/bash
# Starts the MCP Inspector against a running Godot game with this addon.
# Usage:
#   scripts/inspect.sh [url] [--cli args...]
# Examples:
#   scripts/inspect.sh
#   scripts/inspect.sh http://127.0.0.1:9091/sse
#   MCP_AUTH_TOKEN=secret scripts/inspect.sh http://127.0.0.1:9093/sse --cli --method tools/list

set -euo pipefail

URL="http://127.0.0.1:9090/sse"
if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
    URL="$1"
    shift
fi

if ! command -v npx >/dev/null 2>&1; then
    echo "Error: npx is required to run @modelcontextprotocol/inspector (install Node.js)." >&2
    exit 1
fi

ARGS=(--transport http --server-url "$URL")
if [ -n "${MCP_AUTH_TOKEN:-}" ]; then
    ARGS+=(--header "Authorization: Bearer ${MCP_AUTH_TOKEN}")
fi

exec npx -y @modelcontextprotocol/inspector "${ARGS[@]}" "$@"
