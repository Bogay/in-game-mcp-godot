#!/bin/bash

# Kill every Godot process we started when the script exits
GODOT_PIDS=()
cleanup() {
    for pid in "${GODOT_PIDS[@]}"; do
        echo "Stopping Godot server (PID: $pid)..."
        kill "$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
    done
}
trap cleanup EXIT

# start_godot <scene> <port> <log file> [auth token]: runs a scene headless in the background
start_godot() {
    local scene=$1 port=$2 log=$3 token=${4:-}
    if [ -x ./bin/godot ]; then
        MCP_PORT=$port MCP_AUTH_TOKEN=$token ./bin/godot --headless --path . "$scene" > "$log" 2>&1 &
    elif command -v godot &> /dev/null; then
        MCP_PORT=$port MCP_AUTH_TOKEN=$token godot --headless --path . "$scene" > "$log" 2>&1 &
    elif command -v flatpak &> /dev/null && flatpak list | grep -q org.godotengine.Godot; then
        flatpak run --env=MCP_PORT=$port --env=MCP_AUTH_TOKEN=$token org.godotengine.Godot --headless --path . "$scene" > "$log" 2>&1 &
    else
        echo "Error: Neither 'godot' binary nor 'org.godotengine.Godot' flatpak was found."
        exit 1
    fi
    GODOT_PIDS+=($!)
}

# run_godot_script <script>: runs a SceneTree script headless (no server) and returns its exit code
run_godot_script() {
    if [ -x ./bin/godot ]; then
        MCP_AUTO_START=false ./bin/godot --headless --path . -s "$1"
    elif command -v godot &> /dev/null; then
        MCP_AUTO_START=false godot --headless --path . -s "$1"
    else
        flatpak run --env=MCP_AUTO_START=false org.godotengine.Godot --headless --path . -s "$1"
    fi
}

# wait_for_port <port>
wait_for_port() {
    local port=$1 timeout=40
    echo "Waiting for port $port to open..."
    while ! (echo > /dev/tcp/127.0.0.1/$port) >/dev/null 2>&1; do
        sleep 0.5
        timeout=$((timeout-1))
        if [ $timeout -le 0 ]; then
            echo "Error: Timed out waiting for Godot server on port $port."
            exit 1
        fi
    done
}

echo "Starting Godot servers in headless mode..."
start_godot res://addons/mcp_server/examples/conformance_test_runner.tscn 9090 godot_test_run.log
start_godot res://addons/mcp_server/examples/aoe_demo.tscn 9091 godot_aoe_test_run.log
start_godot res://addons/mcp_server/examples/visual_novel_demo.tscn 9092 godot_vn_test_run.log
# The MCP App demo runs with a bearer token (it then listens on all interfaces).
APP_TOKEN="test-token-$RANDOM$RANDOM"
start_godot res://addons/mcp_server/examples/mcp_app_demo.tscn 9093 godot_app_test_run.log "$APP_TOKEN"
start_godot res://tests/godot/qol_server.tscn 9096 godot_qol_test_run.log
wait_for_port 9090
wait_for_port 9091
wait_for_port 9092
wait_for_port 9093
wait_for_port 9096
echo "Godot servers started on ports 9090 (conformance runner), 9091 (AoE demo), 9092 (visual novel), 9093 (MCP App demo) and 9096 (QoL test scene)."

echo "Running Model Context Protocol conformance tests..."
# Run the @modelcontextprotocol/conformance server tests
node node_modules/@modelcontextprotocol/conformance/dist/index.js server --url http://127.0.0.1:9090/sse
TEST_EXIT_CODE=$?

# Protocol 2026-07-28 (stateless) needs the pre-release conformance suite, installed
# as the "conformance-next" alias. The same server must pass both protocol eras.
echo "Running 2026-07-28 conformance tests..."
node node_modules/conformance-next/dist/index.js server --url http://127.0.0.1:9090/sse --requirements 2026-07-28
MODERN_EXIT_CODE=$?
# Extension scenarios run one at a time; skills scenarios are not part of --requirements.
for scenario in sep-2640-skills-enumeration sep-2640-skills-manifest sep-2640-skills-directory; do
    node node_modules/conformance-next/dist/index.js server --url http://127.0.0.1:9090/sse --scenario "$scenario" || MODERN_EXIT_CODE=1
done

# Run checks for newer spec features the conformance suite does not cover yet
echo "Running spec feature checks..."
node tests/spec_features_test.mjs http://127.0.0.1:9090/sse
FEATURE_EXIT_CODE=$?

echo "Running 2026-07-28 feature checks..."
node tests/modern_features_test.mjs http://127.0.0.1:9090/sse
MODERN_FEATURE_EXIT_CODE=$?

echo "Running skills checks..."
node tests/skills_test.mjs http://127.0.0.1:9090/sse
SKILLS_EXIT_CODE=$?

echo "Running game tool checks..."
node tests/game_tools_test.mjs http://127.0.0.1:9090/sse
GAME_TOOLS_EXIT_CODE=$?

# Run task checks against the real AoE game simulation
echo "Running AoE task checks..."
node tests/aoe_tasks_test.mjs http://127.0.0.1:9091/sse
AOE_EXIT_CODE=$?

# Input requests and waiting for the reader in the visual novel
echo "Running visual novel input checks..."
node tests/vn_input_test.mjs http://127.0.0.1:9092/sse
VN_EXIT_CODE=$?

# MCP App resources and the bearer token
echo "Running MCP App and auth checks..."
node tests/mcp_app_test.mjs http://127.0.0.1:9093/sse "$APP_TOKEN"
APP_EXIT_CODE=$?
if grep -q "$APP_TOKEN" godot_app_test_run.log; then
    echo "  ✗ the bearer token appears in godot_app_test_run.log"
    APP_EXIT_CODE=1
fi

# WebMCP bridge: the JS glue against a mock modelContext, and the GDScript helpers
echo "Running WebMCP bridge checks..."
node tests/webmcp_test.mjs && run_godot_script res://tests/godot/webmcp_bridge_test.gd
WEBMCP_EXIT_CODE=$?

# Duck-typed contract for tools/resources/groups from other languages (no server)
echo "Running duck contract checks..."
run_godot_script res://tests/godot/duck_contract_test.gd > godot_duck_test_run.log 2>&1
DUCK_EXIT_CODE=$?
grep -E "✓|✗|checks? passed|check\(s\) failed" godot_duck_test_run.log

# Quality-of-life core helpers (no server) and end-to-end QoL scene
echo "Running QoL unit checks..."
run_godot_script res://tests/godot/qol_unit_test.gd
QOL_UNIT_EXIT_CODE=$?

echo "Running QoL end-to-end checks..."
node tests/qol_test.mjs http://127.0.0.1:9096/sse
QOL_E2E_EXIT_CODE=$?

# C# examples compile against GodotSharp (skipped when dotnet is not installed)
echo "Running the C# compile check..."
./tests/csharp/compile_check.sh
CSHARP_EXIT_CODE=$?

# GDExtension (Rust) tools end to end; skipped without cargo
echo "Running GDExtension (Rust) checks..."
tests/gdextension/build_and_test.sh
GDEXT_EXIT_CODE=$?

for code in $MODERN_EXIT_CODE $FEATURE_EXIT_CODE $MODERN_FEATURE_EXIT_CODE $GAME_TOOLS_EXIT_CODE $SKILLS_EXIT_CODE $AOE_EXIT_CODE $VN_EXIT_CODE $APP_EXIT_CODE $WEBMCP_EXIT_CODE $DUCK_EXIT_CODE $QOL_UNIT_EXIT_CODE $QOL_E2E_EXIT_CODE $CSHARP_EXIT_CODE $GDEXT_EXIT_CODE; do
    if [ $TEST_EXIT_CODE -eq 0 ]; then
        TEST_EXIT_CODE=$code
    fi
done

if [ $TEST_EXIT_CODE -ne 0 ]; then
    echo "=================== GODOT SERVER LOGS ==================="
    cat godot_test_run.log
    echo "------------------------ AoE demo ------------------------"
    cat godot_aoe_test_run.log
    echo "--------------------- Visual novel -----------------------"
    cat godot_vn_test_run.log
    echo "--------------------- MCP App demo -----------------------"
    cat godot_app_test_run.log
    echo "========================================================="
fi

echo "Tests completed with exit code: $TEST_EXIT_CODE"
exit $TEST_EXIT_CODE
