#!/bin/bash

# Define cleanup function to kill Godot process on exit
cleanup() {
    if [ -n "$GODOT_PID" ]; then
        echo "Stopping Godot server (PID: $GODOT_PID)..."
        kill "$GODOT_PID" 2>/dev/null
        wait "$GODOT_PID" 2>/dev/null
    fi
}
trap cleanup EXIT

echo "Starting Godot server in headless mode..."
if [ -x ./bin/godot ]; then
    ./bin/godot --headless --path . res://addons/mcp_server/examples/conformance_test_runner.tscn > godot_test_run.log 2>&1 &
elif command -v godot &> /dev/null; then
    godot --headless --path . res://addons/mcp_server/examples/conformance_test_runner.tscn > godot_test_run.log 2>&1 &
elif command -v flatpak &> /dev/null && flatpak list | grep -q org.godotengine.Godot; then
    flatpak run org.godotengine.Godot --headless --path . res://addons/mcp_server/examples/conformance_test_runner.tscn > godot_test_run.log 2>&1 &
else
    echo "Error: Neither 'godot' binary nor 'org.godotengine.Godot' flatpak was found."
    exit 1
fi
GODOT_PID=$!

# Wait for server to start up (listening on port 9090)
echo "Waiting for port 9090 to open..."
TIMEOUT=20
while ! (echo > /dev/tcp/127.0.0.1/9090) >/dev/null 2>&1; do
    sleep 0.5
    TIMEOUT=$((TIMEOUT-1))
    if [ $TIMEOUT -le 0 ]; then
        echo "Error: Timed out waiting for Godot server to start."
        exit 1
    fi
done

echo "Godot server started successfully on port 9090."
echo "Running Model Context Protocol conformance tests..."

# Run the @modelcontextprotocol/conformance server tests
npx conformance server --url http://127.0.0.1:9090/sse
TEST_EXIT_CODE=$?

# Run checks for newer spec features the conformance suite does not cover yet
echo "Running spec feature checks..."
node tests/spec_features_test.mjs http://127.0.0.1:9090/sse
FEATURE_EXIT_CODE=$?
if [ $TEST_EXIT_CODE -eq 0 ]; then
    TEST_EXIT_CODE=$FEATURE_EXIT_CODE
fi

if [ $TEST_EXIT_CODE -ne 0 ]; then
    echo "=================== GODOT SERVER LOGS ==================="
    cat godot_test_run.log
    echo "========================================================="
fi

echo "Tests completed with exit code: $TEST_EXIT_CODE"
exit $TEST_EXIT_CODE

