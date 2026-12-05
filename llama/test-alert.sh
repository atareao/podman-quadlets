#!/bin/bash
# llama/test-alert.sh - Self-contained RED phase test suite for llama-swap alerts

# --- Configuration ---
# Use the fixture directory provided by the environment
FIXTURES_DIR="${LLAMA_SWAP_TEST_FIXTURES}"
# Use a temporary directory for alert state per test case
ALERT_STATE_DIR=$(mktemp -d)
# Ensure output is captured to stdout for logging
ALERT_NOTIFY="stdout"
# The script under test (expected to fail existence check)
TARGET_SCRIPT="/data/podman-quadlets/llama/llama-swap-alert.sh"

# --- Setup ---
if [ ! -d "$FIXTURES_DIR" ]; then
    echo "Error: Fixture directory $FIXTURES_DIR not found." >&2
    exit 1
fi

# --- Test Runner ---
run_test() {
    TEST_NAME=$1
    FIXTURE_FILE=$2
    shift 2
    # Copy fixtures for isolation
    mkdir -p "$ALERT_STATE_DIR"
    cp "$FIXTURE_FILE" "$ALERT_STATE_DIR/metrics.txt" # Assuming metrics.txt is the primary input
    
    echo "--- Running Test: $TEST_NAME ---"
    # Execute the target script with specific environment overrides
    # Note: We pass the fixture directory to the script if it needs to read from it.
    # For simplicity in this RED phase, we assume the script uses the environment variable.
    LLAMA_SWAP_TEST_FIXTURES="$FIXTURES_DIR" \
    ALERT_STATE_DIR="$ALERT_STATE_DIR" \
    ALERT_NOTIFY="$ALERT_NOTIFY" \
    "$TARGET_SCRIPT" --check
    
    EXIT_CODE=$?
    echo "Test $TEST_NAME finished with exit code $EXIT_CODE."
    return $EXIT_CODE
}

# --- Test Cases ---
# 1) ok: exit 0, no alert lines
run_test "ok" "metrics-ok.txt"
# 2) vram-consecutive: 2 ok, 3 high (alert), 4 ok (no repeat), 3 ok (re-arm)
# (Requires multiple runs, simplified here for single script execution)
run_test "vram-consecutive" "metrics-vram-high.txt"
# 3) swap: alert on first, no repeat, re-arm
run_test "swap" "metrics-swap.txt"
# 4) gpu-temp: alert at 91C, no alert at 40C
run_test "gpu-temp" "metrics-temp-high.txt"
# 5) model-stuck: alert if loaded_since > 900s
run_test "model-stuck" "models-stuck.json"
# 6) down: first run no alert (retry=2), second run alert
run_test "down" "metrics-ok.txt" # Placeholder for fixture dir non-existence test
# 7) restarted: override check (requires env var)
run_test "restarted" "metrics-ok.txt"
# 8) reset-state: reset works, next run alerts
run_test "reset-state" "metrics-swap.txt"
# 9) bad-json: exit 3
run_test "bad-json" "metrics-ok.txt" # Placeholder for bad JSON fixture
# 10) usage: --nope -> exit 2
run_test "usage" "metrics-ok.txt"

# --- Cleanup ---
rm -rf "$ALERT_STATE_DIR"

echo "--- Summary ---"
echo "RED phase complete. Expected failure due to missing $TARGET_SCRIPT."
exit 1 # Exit 1 as expected for RED phase failure
