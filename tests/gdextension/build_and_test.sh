#!/bin/bash
# Builds the Rust example (examples/gdextension_rust) and checks it end to end:
# a throwaway Godot project in .tmp/gdext-project gets a copy of the addon, the built
# library and a .gdextension file, then tests/gdextension_test.mjs runs against it.
# The main project never gets a .gdextension: Godot would try to load it on every start.
#
# Skipped (exit 0) without cargo or Godot. Linux x86_64 only for now.
# Usage: tests/gdextension/build_and_test.sh   (from anywhere; run_conformance_tests.sh calls it)
set -u
cd "$(dirname "$0")/../.."
ROOT=$PWD
PORT=${MCP_GDEXT_PORT:-9094}
PROJECT=$ROOT/.tmp/gdext-project
LOG=$ROOT/godot_gdext_test_run.log

CARGO=$(command -v cargo || echo "$HOME/.cargo/bin/cargo")
if [ ! -x "$CARGO" ]; then
    echo "Skipping the GDExtension check: cargo not found (install Rust from https://rustup.rs)."
    exit 0
fi
if [ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]; then
    echo "Skipping the GDExtension check: the harness only knows Linux x86_64 library names."
    exit 0
fi
GODOT=$( [ -x ./bin/godot ] && echo ./bin/godot || command -v godot || true)
if [ -z "$GODOT" ]; then
    echo "Skipping the GDExtension check: no Godot binary (./bin/godot or godot on PATH)."
    exit 0
fi
GODOT=$(realpath "$GODOT")

# Keep build state inside the repo (sandboxes may block ~/.cargo and /tmp).
mkdir -p "$ROOT/.tmp/tmpdir"
export TMPDIR=$ROOT/.tmp/tmpdir
export CARGO_HOME=${MCP_CARGO_HOME:-$ROOT/.tmp/cargo-home}
export CARGO_TARGET_DIR=$ROOT/.tmp/rust-target

# Some sandboxes cannot run the system C linker's helpers; fall back to a Nix gcc wrapper.
links() {
    printf 'int main(void){return 0;}\n' > "$TMPDIR/cc_probe.c"
    "$1" "$TMPDIR/cc_probe.c" -o "$TMPDIR/cc_probe" > /dev/null 2>&1
}
if [ -z "${CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER:-}" ] && ! links cc; then
    for gcc in $(ls -d /nix/store/*-gcc-wrapper-*/bin/gcc 2>/dev/null | sort -rV); do
        if links "$gcc"; then
            export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=$gcc
            echo "cc cannot link here; using $gcc"
            break
        fi
    done
fi

echo "Building examples/gdextension_rust..."
if ! "$CARGO" build --locked --manifest-path examples/gdextension_rust/Cargo.toml; then
    echo "cargo build failed."
    exit 1
fi
LIB=$CARGO_TARGET_DIR/debug/librust_mcp_example.so

rm -rf "$PROJECT"
mkdir -p "$PROJECT/addons" "$PROJECT/bin"
cp -r addons/mcp_server "$PROJECT/addons/"
rm -rf "$PROJECT/addons/mcp_server/examples"   # demos are not needed and slow the import down
cp "$LIB" "$PROJECT/bin/"
cat > "$PROJECT/project.godot" <<'GODOT'
config_version=5

[application]

config/name="GDExtension MCP check"
run/main_scene="res://main.tscn"

[autoload]

MCPServer="*res://addons/mcp_server/mcp_server.gd"
GODOT
cat > "$PROJECT/rust_mcp_example.gdextension" <<'GDEXT'
[configuration]

entry_symbol = "gdext_rust_init"
compatibility_minimum = 4.5
reloadable = false

[libraries]

linux.debug.x86_64 = "res://bin/librust_mcp_example.so"
linux.release.x86_64 = "res://bin/librust_mcp_example.so"
GDEXT
cat > "$PROJECT/main.tscn" <<'TSCN'
[gd_scene format=3]

[node name="RustMcpRegistrar" type="RustMcpRegistrar"]
TSCN

# The first import of a fresh project with a GDExtension can abort after the scan has
# finished (Godot 4.7 + godot-rust); the second one is clean.
( "$GODOT" --headless --path "$PROJECT" --import > "$LOG" 2>&1 ) 2> /dev/null \
    || "$GODOT" --headless --path "$PROJECT" --import >> "$LOG" 2>&1

MCP_PORT=$PORT "$GODOT" --headless --path "$PROJECT" >> "$LOG" 2>&1 &
GODOT_PID=$!
for _ in $(seq 1 100); do
    (echo > /dev/tcp/127.0.0.1/$PORT) 2> /dev/null && break
    sleep 0.2
done

node tests/gdextension_test.mjs "http://127.0.0.1:$PORT/mcp"
EXIT_CODE=$?
kill $GODOT_PID 2> /dev/null
wait $GODOT_PID 2> /dev/null

if grep -qE "SCRIPT ERROR|panicked" "$LOG"; then
    echo "Errors in $LOG:"
    grep -E -A3 "SCRIPT ERROR|panicked" "$LOG" | head -30
    EXIT_CODE=1
fi
exit $EXIT_CODE
