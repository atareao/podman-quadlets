#!/usr/bin/env bash
# Alertas sobre las métricas de llama-swap. Ver llama/README.md.
set -uo pipefail

LLAMA_SWAP_METRICS_URL="${LLAMA_SWAP_METRICS_URL:-http://127.0.0.1:9292/metrics}"
LLAMA_SWAP_MODELS_URL="${LLAMA_SWAP_MODELS_URL:-http://127.0.0.1:9292/v1/models}"
LLAMA_SWAP_ACTIVITY_URL="${LLAMA_SWAP_ACTIVITY_URL:-http://127.0.0.1:9292/api/metrics/activity?limit=500}"
LLAMA_SWAP_UNIT="${LLAMA_SWAP_UNIT:-llama-swap.service}"
ALERT_VRAM_PCT="${ALERT_VRAM_PCT:-92}"
ALERT_SWAP_BYTES="${ALERT_SWAP_BYTES:-0}"
ALERT_GPU_TEMP_C="${ALERT_GPU_TEMP_C:-85}"
ALERT_LOADED_MAX_SECONDS="${ALERT_LOADED_MAX_SECONDS:-1800}"
ALERT_CONSECUTIVE="${ALERT_CONSECUTIVE:-3}"
ALERT_PROBE_RETRIES="${ALERT_PROBE_RETRIES:-2}"
ALERT_STATE_DIR="${ALERT_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/llama-swap-alert}"
ALERT_NOTIFY="${ALERT_NOTIFY:-auto}"

export LLAMA_SWAP_METRICS_URL LLAMA_SWAP_MODELS_URL LLAMA_SWAP_ACTIVITY_URL LLAMA_SWAP_CONTAINER
export ALERT_VRAM_PCT ALERT_SWAP_BYTES
export ALERT_GPU_TEMP_C ALERT_LOADED_MAX_SECONDS ALERT_CONSECUTIVE ALERT_PROBE_RETRIES

STATE_FILE="$ALERT_STATE_DIR/state.json"
METRICS_SRC=""
MODELS_SRC=""
TMP_FILES=()

usage() {
  printf 'uso: %s --check|--print-state|--reset-state\n' "${0##*/}" >&2
  exit 2
}

# shellcheck disable=SC2329 # se invoca desde el trap EXIT
cleanup() {
  local f
  for f in "${TMP_FILES[@]:-}"; do
    [ -n "$f" ] && rm -f "$f"
  done
}
trap cleanup EXIT

fetch() { # url dest
  curl -fsS --max-time 5 "$1" -o "$2"
}

load_metrics() {
  if [ -n "${LLAMA_SWAP_TEST_FIXTURES:-}" ]; then
    METRICS_SRC="${LLAMA_SWAP_TEST_FIXTURES}/metrics.txt"
    [ -r "$METRICS_SRC" ]
    return
  fi
  METRICS_SRC="$(mktemp)"
  TMP_FILES+=("$METRICS_SRC")
  fetch "$LLAMA_SWAP_METRICS_URL" "$METRICS_SRC"
}

load_models() {
  if [ -n "${LLAMA_SWAP_TEST_FIXTURES:-}" ]; then
    MODELS_SRC="${LLAMA_SWAP_TEST_FIXTURES}/models.json"
    [ -r "$MODELS_SRC" ]
    return
  fi
  MODELS_SRC="$(mktemp)"
  TMP_FILES+=("$MODELS_SRC")
  fetch "$LLAMA_SWAP_MODELS_URL" "$MODELS_SRC"
}

load_activity() {
  if [ -n "${LLAMA_SWAP_TEST_FIXTURES:-}" ]; then
    ACTIVITY_SRC="${LLAMA_SWAP_TEST_FIXTURES}/activity.json"
    [ -r "$ACTIVITY_SRC" ]
    return
  fi
  ACTIVITY_SRC="$(mktemp)"
  TMP_FILES+=("$ACTIVITY_SRC")
  fetch "$LLAMA_SWAP_ACTIVITY_URL" "$ACTIVITY_SRC"
}

metric_value() { # nombre [filtro-opcional]
  python3 - "$METRICS_SRC" "$1" "${2:-}" <<'PY'
import sys

path, name, needle = sys.argv[1], sys.argv[2], sys.argv[3]
best = 0.0
with open(path) as fh:
    for line in fh:
        line = line.strip()
        if not line or line.startswith("#") or not line.startswith(name):
            continue
        head, _, raw = line.rpartition(" ")
        if needle and needle not in head:
            continue
        try:
            best = max(best, float(raw))
        except ValueError:
            continue
print(f"{best:.10g}")
PY
}

container_started_at() {
  if [ -n "${LLAMA_SWAP_CONTAINER_STARTED_AT:-}" ]; then
    printf '%s' "$LLAMA_SWAP_CONTAINER_STARTED_AT"
    return 0
  fi
  [ -n "${LLAMA_SWAP_TEST_FIXTURES:-}" ] && return 0
  local ts
  ts="$(timeout 5 systemctl --user show "$LLAMA_SWAP_UNIT" -p ActiveEnterTimestamp --value 2>/dev/null)"
  if [ -z "$ts" ]; then
    ts="$(timeout 5 podman container inspect "$LLAMA_SWAP_CONTAINER" --format '{{.State.StartedAt}}' 2>/dev/null)"
  fi
  printf '%s' "$ts"
}

emit() { # id detalle
  local msg="llama-swap: $1 — $2"
  case "$ALERT_NOTIFY" in
    stdout) printf '%s\n' "$msg" ;;
    none) ;;
    notify-send) notify-send "llama-swap" "$msg" >/dev/null 2>&1 || logger -t llama-swap-alert -- "$msg" 2>/dev/null || true ;;
    *)
      logger -t llama-swap-alert -- "$msg" 2>/dev/null || true
      if [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ] && command -v notify-send >/dev/null 2>&1; then
        notify-send "llama-swap" "$msg" >/dev/null 2>&1 || true
      fi
      ;;
  esac
  if [ -n "${NTFY_URL:-}" ]; then
    curl -fsS -m 5 -d "$msg" "$NTFY_URL" >/dev/null 2>&1 || true
  fi
}

run_engine() { # probe vram swap temp started_at
  PROBE_OK="$1" VRAM_UTIL="$2" SWAP_USED="$3" GPU_TEMP="$4" STARTED_AT="$5"
  NOW="$(date +%s)"
  export PROBE_OK VRAM_UTIL SWAP_USED GPU_TEMP STARTED_AT NOW
  python3 - "$STATE_FILE" "$MODELS_SRC" "${ACTIVITY_SRC:-}" <<'PY'
import datetime, json, os, sys

state_path = sys.argv[1]
models_path = sys.argv[2] if len(sys.argv) > 2 else ""
activity_path = sys.argv[3] if len(sys.argv) > 3 else ""


def parse_ts(raw):
    if not raw:
        return None
    txt = str(raw).strip()
    if txt.endswith("Z"):
        txt = txt[:-1] + "+00:00"
    try:
        dt = datetime.datetime.fromisoformat(txt)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return int(dt.timestamp())
now = int(os.environ["NOW"])
probe_ok = os.environ.get("PROBE_OK") == "1"

default = {
    "version": 1,
    "consecutive": {"down": 0, "vram_high": 0},
    "active": {"down": False, "vram_high": False, "swap": False,
               "gpu_temp": False, "model_stuck": False, "restarted": False},
    "loaded_since": {},
    "container_started_at": "",
    "last_run": 0,
}

try:
    with open(state_path) as fh:
        state = json.load(fh)
except FileNotFoundError:
    state = {}
except json.JSONDecodeError:
    print(f"estado ilegible: {state_path}", file=sys.stderr)
    sys.exit(3)


def fill(dst, src):
    for key, value in src.items():
        if isinstance(value, dict):
            dst.setdefault(key, {})
            fill(dst[key], value)
        else:
            dst.setdefault(key, value)


fill(state, default)
state["version"] = 1
state["last_run"] = now

alerts = []


def set_active(key, value, detail=""):
    if value and not state["active"].get(key):
        state["active"][key] = True
        alerts.append((key, detail))
    elif not value:
        state["active"][key] = False


if not probe_ok:
    state["consecutive"]["down"] = int(state["consecutive"].get("down", 0)) + 1
    state["consecutive"]["vram_high"] = 0
    for key in ("vram_high", "swap", "gpu_temp", "model_stuck"):
        state["active"][key] = False
    if state["consecutive"]["down"] >= int(os.environ["ALERT_PROBE_RETRIES"]):
        set_active("down", True, f"sin respuesta en {os.environ.get('LLAMA_SWAP_METRICS_URL', '')}")
    else:
        state["active"]["down"] = False
else:
    state["consecutive"]["down"] = 0
    set_active("down", False)

    vram = float(os.environ["VRAM_UTIL"] or 0)
    swap = float(os.environ["SWAP_USED"] or 0)
    temp = float(os.environ["GPU_TEMP"] or 0)
    vram_limit = float(os.environ["ALERT_VRAM_PCT"])
    swap_limit = float(os.environ["ALERT_SWAP_BYTES"])
    temp_limit = float(os.environ["ALERT_GPU_TEMP_C"])

    if vram >= vram_limit:
        state["consecutive"]["vram_high"] = int(state["consecutive"].get("vram_high", 0)) + 1
    else:
        state["consecutive"]["vram_high"] = 0
    set_active(
        "vram_high",
        state["consecutive"]["vram_high"] >= int(os.environ["ALERT_CONSECUTIVE"]),
        f"GPU NVIDIA {vram:.1f}% >= {vram_limit:g}% ({state['consecutive']['vram_high']} lecturas)",
    )
    set_active("swap", swap > swap_limit,
               f"swap usado {swap / 2**30:.1f} GiB > {swap_limit / 2**30:.1f} GiB")
    set_active("gpu_temp", temp > temp_limit,
               f"GPU NVIDIA {temp:.1f} C > {temp_limit:g} C")

    try:
        with open(models_path) as fh:
            models = json.load(fh)
        entries = models.get("data", [])
        if not isinstance(entries, list):
            raise ValueError("data no es una lista")
    except (OSError, ValueError) as exc:
        print(f"modelos ilegibles: {exc}", file=sys.stderr)
        sys.exit(3)

    loaded = {}
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        name = entry.get("id")
        status = (entry.get("status") or {}).get("value")
        if name and status == "loaded":
            loaded[name] = True

    since = state.get("loaded_since") or {}
    for name in list(since):
        if name not in loaded:
            since.pop(name)
    last_seen = {}
    if activity_path:
        try:
            with open(activity_path) as fh:
                rows = json.load(fh).get("data") or []
        except (OSError, ValueError, AttributeError):
            rows = []
        for row in rows:
            if not isinstance(row, dict):
                continue
            model = row.get("model")
            ts = parse_ts(row.get("timestamp"))
            if model and ts is not None:
                last_seen[model] = max(last_seen.get(model, 0), ts)

    limit = int(os.environ["ALERT_LOADED_MAX_SECONDS"])
    stuck = ""
    for name in loaded:
        since.setdefault(name, now)
        anchor = last_seen[name] if name in last_seen else int(since[name])
        age = now - anchor
        if age > limit and not stuck:
            stuck = f"modelo {name} sin actividad {age} s > {limit} s"
    state["loaded_since"] = since
    set_active("model_stuck", bool(stuck), stuck)

started = os.environ.get("STARTED_AT", "")
previous = state.get("container_started_at", "")
if started:
    if previous and started != previous:
        alerts.append(("restarted", f"contenedor reiniciado ({started})"))
    state["container_started_at"] = started

tmp = state_path + ".tmp"
with open(tmp, "w") as fh:
    json.dump(state, fh, indent=2, sort_keys=True)
os.replace(tmp, state_path)

for key, detail in alerts:
    print(f"{key}\t{detail}")
PY
}

check() {
  mkdir -p "$ALERT_STATE_DIR" || { echo "no puedo crear $ALERT_STATE_DIR" >&2; exit 3; }
  local probe=1 ok_models=1 rc=0
  load_metrics || probe=0
  ACTIVITY_SRC=""
  if [ "$probe" -eq 1 ]; then
    load_models || ok_models=0
    [ "$ok_models" -eq 0 ] && probe=0
    [ "$probe" -eq 1 ] && { load_activity || ACTIVITY_SRC=""; }
  fi

  local vram=0 swap=0 temp=0
  if [ "$probe" -eq 1 ]; then
    vram="$(metric_value llamaswap_gpu_memory_util_percent)"
    swap="$(metric_value llamaswap_swap_used_bytes)"
    temp="$(metric_value llamaswap_gpu_temperature_celsius)"
  fi

  local started out
  started="$(container_started_at)"
  out="$(run_engine "$probe" "$vram" "$swap" "$temp" "$started")" || rc=$?
  [ "$rc" -eq 3 ] && exit 3

  local id detail
  if [ -n "$out" ]; then
    while IFS=$'\t' read -r id detail; do
      [ -n "$id" ] && emit "$id" "$detail"
    done <<<"$out"
  fi
  exit 0
}

print_state() {
  if [ -r "$STATE_FILE" ]; then cat "$STATE_FILE"; else printf '{}\n'; fi
  exit 0
}

reset_state() {
  rm -f "$STATE_FILE"
  exit 0
}

case "${1:-}" in
  --check) check ;;
  --print-state) print_state ;;
  --reset-state) reset_state ;;
  *) usage ;;
esac