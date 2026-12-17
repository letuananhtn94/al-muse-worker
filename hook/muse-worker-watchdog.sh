#!/usr/bin/env bash
# Hook watchdog (poll 60s, script nhẹ, 0 token khi im lặng):
# lớp dự phòng độc lập cho hook chính muse-worker-task-ready (poll 5s).
# - Hook chính còn tươi (<120s): watchdog im lặng, không tranh việc restart.
# - Heartbeat hook chính cũ >120s (hook bị tắt / script lỗi / không được
#   khôi phục sau thay VM): watchdog tự đảm nhiệm restart worker như hook
#   chính vẫn làm (worker chết -> supervisor.sh; presence cũ >180s ->
#   supervisor.sh restart), backoff 1 lần/60s, chỉ wake agent khi restart
#   thất bại >=3 lần liên tiếp, tối đa 1 wake/30 phút.
# - desired != running: im lặng tuyệt đối, không bao giờ tự bật worker.
set -euo pipefail
source "$HATCH_HOOK_RUNTIME"

BASE="$HOME/al-muse-worker"
DESIRED_FILE="$BASE/state/desired_state.txt"
PID_FILE="$BASE/state/worker.pid"
STATUS_FILE="$BASE/state/status.json"
STATE_DIR="$HOME/hooks/state"
MAIN_HEARTBEAT="$STATE_DIR/muse-worker-hook-heartbeat"
WATCHDOG_HEARTBEAT="$STATE_DIR/muse-worker-watchdog-heartbeat"
RESTART_STATE="$STATE_DIR/muse-worker-watchdog-restart.state"

mkdir -p "$STATE_DIR" 2>/dev/null || true
NOW="$(date +%s)"
DRY=0
[ "${HATCH_HOOK_DRY_RUN:-0}" = "1" ] && DRY=1

if [ "$DRY" != "1" ]; then
  printf '%s\n' "$NOW" > "$WATCHDOG_HEARTBEAT" 2>/dev/null || true
fi

DESIRED=""
[ -f "$DESIRED_FILE" ] && DESIRED="$(tr -d '[:space:]' < "$DESIRED_FILE")"
if [ "$DESIRED" != "running" ]; then
  silent "worker-not-running" '{"desired":"not-running"}'
fi

# Hook chính còn chạy thì watchdog không làm gì thêm.
MAIN_TS=0
if [ -f "$MAIN_HEARTBEAT" ]; then
  MAIN_TS="$(tr -d '[:space:]' < "$MAIN_HEARTBEAT")"
  case "$MAIN_TS" in ''|*[!0-9]*) MAIN_TS=0 ;; esac
fi
if [ "$MAIN_TS" -gt 0 ] && [ $((NOW - MAIN_TS)) -le 120 ]; then
  silent "main-hook-healthy" '{}'
fi

worker_alive() {
  [ -f "$PID_FILE" ] || return 1
  local pid
  pid="$(tr -d '[:space:]' < "$PID_FILE")"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

presence_stale() {
  local ts epoch
  [ -f "$STATUS_FILE" ] || return 1
  ts="$(grep -o '"last_presence_at": "[^"]*"' "$STATUS_FILE" 2>/dev/null | head -1 | cut -d'"' -f4)"
  [ -n "$ts" ] || return 1
  epoch="$(date -d "$ts" +%s 2>/dev/null || echo 0)"
  [ "$epoch" -gt 0 ] && [ $((NOW - epoch)) -gt 180 ]
}

RESTART_MODE=""
if ! worker_alive; then
  RESTART_MODE="start"
elif presence_stale; then
  RESTART_MODE="restart"
fi

if [ -z "$RESTART_MODE" ]; then
  # Hook chính chết nhưng worker vẫn sống + presence tươi: worker vẫn nhận
  # việc qua Hub, chỉ mất lớp wake khi có task. Wake agent 1 lần/30 phút
  # để sửa hook chính, vì script không tự enable lại hook được.
  LAST_ATTEMPT=0; FAILS=0; LAST_WAKE=0
  if [ -f "$RESTART_STATE" ]; then
    read -r LAST_ATTEMPT FAILS LAST_WAKE < "$RESTART_STATE" || true
  fi
  case "$LAST_WAKE" in ''|*[!0-9]*) LAST_WAKE=0 ;; esac
  if [ $((NOW - LAST_WAKE)) -ge 1800 ] && [ "$DRY" != "1" ]; then
    echo "$LAST_ATTEMPT $FAILS $NOW" > "$RESTART_STATE"
    wake "main-hook-dead-worker-ok" '{}'
  fi
  silent "main-hook-dead-worker-ok-backoff" '{}'
fi

LAST_ATTEMPT=0; FAILS=0; LAST_WAKE=0
if [ -f "$RESTART_STATE" ]; then
  read -r LAST_ATTEMPT FAILS LAST_WAKE < "$RESTART_STATE" || true
fi
case "$LAST_ATTEMPT" in ''|*[!0-9]*) LAST_ATTEMPT=0 ;; esac
case "$FAILS" in ''|*[!0-9]*) FAILS=0 ;; esac
case "$LAST_WAKE" in ''|*[!0-9]*) LAST_WAKE=0 ;; esac

if [ $((NOW - LAST_ATTEMPT)) -lt 60 ]; then
  silent "watchdog-restart-backoff" '{}'
fi
if [ "$DRY" = "1" ]; then
  silent "watchdog-would-restart-dry-run" "{\"mode\":\"$RESTART_MODE\"}"
fi

if [ "$RESTART_MODE" = "restart" ]; then
  timeout 45 bash "$BASE/supervisor.sh" restart >/dev/null 2>&1 || true
else
  timeout 30 bash "$BASE/supervisor.sh" >/dev/null 2>&1 || true
fi
sleep 2
if worker_alive; then
  echo "$NOW 0 $LAST_WAKE" > "$RESTART_STATE"
  log "watchdog-worker-restarted" "{\"mode\":\"$RESTART_MODE\"}" || true
  silent "watchdog-worker-restarted" "{\"mode\":\"$RESTART_MODE\"}"
fi

FAILS=$((FAILS + 1))
if [ "$FAILS" -ge 3 ] && [ $((NOW - LAST_WAKE)) -ge 1800 ]; then
  echo "$NOW $FAILS $NOW" > "$RESTART_STATE"
  wake "watchdog-restart-failed" "{\"fails\":$FAILS}"
fi
echo "$NOW $FAILS $LAST_WAKE" > "$RESTART_STATE"
silent "watchdog-restart-failed-retrying" "{\"fails\":$FAILS}"
