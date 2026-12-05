#!/usr/bin/env bash
# Suite de tests de llama/llama-swap-alert.sh. Sin red: usa fixtures.
TMPDIRS=()

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$ROOT/llama-swap-alert.sh"
SRC_FIX="$ROOT/fixtures"

PASS=0; FAIL=0; FAILED=""; CASE=""; W=""; OUT=""; RC=0

ok()  { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); FAILED="${FAILED}
  - ${CASE}: $*"; }

begin() { CASE="$1"; W="$(mktemp -d)"; TMPDIRS+=("$W"); mkdir -p "$W/fixtures" "$W/state"; }
fixt() {
  cp "$SRC_FIX/$1" "$W/fixtures/metrics.txt"
  cp "$SRC_FIX/${2:-models-ok.json}" "$W/fixtures/models.json"
}
run_alert() {
  OUT="$(env LLAMA_SWAP_TEST_FIXTURES="$W/fixtures" ALERT_STATE_DIR="$W/state" \
    ALERT_NOTIFY=stdout "$SCRIPT" "$@" 2>&1)"
  RC=$?
}
alerts_of() { grep -c "^llama-swap: $1" <<<"$OUT" 2>/dev/null || true; }
expect_rc() { if [ "$RC" -eq "$1" ]; then ok; else bad "exit=$RC esperado $1 ($OUT)"; fi; }
expect_alerts() {
  local n; n="$(alerts_of "$1")"
  if [ "$n" -eq "$2" ]; then ok; else bad "alerta '$1' x$n esperado x$2 ($OUT)"; fi
}
expect_no_alerts() {
  local n; n="$(grep -c '^llama-swap: ' <<<"$OUT" 2>/dev/null || true)"
  if [ "$n" -eq 0 ]; then ok; else bad "$n alertas inesperadas ($OUT)"; fi
}

begin ok; fixt metrics-ok.txt
run_alert --check; expect_rc 0; expect_no_alerts

begin vram-consecutive; fixt metrics-vram-high.txt
run_alert --check; expect_no_alerts
run_alert --check; expect_no_alerts
run_alert --check; expect_alerts vram_high 1
run_alert --check; expect_alerts vram_high 0
fixt metrics-ok.txt
run_alert --check; run_alert --check; run_alert --check
fixt metrics-vram-high.txt
run_alert --check; run_alert --check; expect_no_alerts
run_alert --check; expect_alerts vram_high 1

begin swap; fixt metrics-swap.txt
run_alert --check; expect_alerts swap 1
run_alert --check; expect_alerts swap 0
fixt metrics-ok.txt; run_alert --check; expect_no_alerts
fixt metrics-swap.txt; run_alert --check; expect_alerts swap 1

begin gpu-temp; fixt metrics-temp-high.txt
run_alert --check; expect_alerts gpu_temp 1
fixt metrics-ok.txt; run_alert --check; expect_alerts gpu_temp 0

begin model-stuck; fixt metrics-ok.txt models-stuck.json
activity_fixture() { # antigüedad en segundos
  python3 - "$W/fixtures/activity.json" "$1" <<'PY'
import datetime, json, sys
path, age = sys.argv[1], int(sys.argv[2])
ts = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=age)
json.dump({"data": [{"model": "m1", "timestamp": ts.strftime("%Y-%m-%dT%H:%M:%SZ")}]}, open(path, "w"))
PY
}
activity_fixture 60
run_alert --check; expect_alerts model_stuck 0
activity_fixture 2000
run_alert --check; expect_alerts model_stuck 1
activity_fixture 60
run_alert --check; expect_alerts model_stuck 0
activity_fixture 2000
run_alert --check; expect_alerts model_stuck 1

begin down
run_alert --check; expect_rc 0; expect_alerts down 0
run_alert --check; expect_alerts down 1

begin restarted; fixt metrics-ok.txt
export LLAMA_SWAP_CONTAINER_STARTED_AT="2026-01-01T00:00:00Z"
run_alert --check; expect_alerts restarted 0
export LLAMA_SWAP_CONTAINER_STARTED_AT="2026-01-02T00:00:00Z"
run_alert --check; expect_alerts restarted 1
unset LLAMA_SWAP_CONTAINER_STARTED_AT

begin reset-state; fixt metrics-swap.txt
run_alert --check; expect_alerts swap 1
run_alert --reset-state; expect_rc 0
if [ -f "$W/state/state.json" ]; then bad "state.json sigue existiendo"; else ok; fi
run_alert --check; expect_alerts swap 1

begin bad-json; fixt metrics-ok.txt
printf '{not json' > "$W/fixtures/models.json"
run_alert --check; expect_rc 3

begin usage
run_alert --nope; expect_rc 2




for d in "${TMPDIRS[@]:-}"; do [ -n "$d" ] && rm -rf "$d"; done
printf '\nPASS=%d FAIL=%d\n' "$PASS" "$FAIL"
if [ "$FAIL" -ne 0 ]; then printf 'Fallos:%s\n' "$FAILED"; exit 1; fi
exit 0