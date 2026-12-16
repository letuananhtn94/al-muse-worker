#!/usr/bin/env bash
# Hook: canh task Muse Worker + tự khởi động lại worker, không tốn token.
# Poll 5s bằng script nhẹ, không gọi Hub, không dùng bí mật.
# - Worker chết mà desired=running: tự chạy supervisor.sh (tối đa 1 lần/60s).
# - Worker còn sống nhưng presence cũ quá 180s (không liên lạc được Hub):
#   supervisor.sh restart, vì kiểm tra pid thôi thì không thấy lỗi này.
#   chỉ wake agent khi khởi động lại thất bại >=3 lần liên tiếp
#   (và tối đa 1 lần wake/30 phút cho cùng sự cố).
# - Có task queue chưa có kết quả và chưa từng thấy xong: wake agent thực thi.
# - Task đã từng thấy có kết quả: ghi nhớ job_id + mtime file queue, để
#   file kết quả bị dọn mất cũng không wake lại / làm lại việc cũ.
# - Marker 10 phút chống wake lặp trong lúc agent đang thực thi task.
set -euo pipefail
source "$HATCH_HOOK_RUNTIME"

BASE="$HOME/al-muse-worker"
QUEUE="$BASE/state/queue"
RESULTS="$BASE/state/results"
EXECUTING="$BASE/state/executing"
DESIRED_FILE="$BASE/state/desired_state.txt"
PID_FILE="$BASE/state/worker.pid"
STATE_DIR="$HOME/hooks/state"
DONE_FILE="$STATE_DIR/muse-worker-done-jobs.tsv"
RESTART_STATE="$STATE_DIR/muse-worker-restart.state"
HEARTBEAT_FILE="$STATE_DIR/muse-worker-hook-heartbeat"

mkdir -p "$EXECUTING" "$STATE_DIR" 2>/dev/null || true
NOW="$(date +%s)"
DRY=0
[ "$HATCH_HOOK_DRY_RUN" = "1" ] && DRY=1

# Heartbeat: bằng chứng hook thật sự đang chạy (đã tạo + đã enable),
# không chỉ có file script trên đĩa. doctor.sh kiểm tra tuổi file này.
# Dry-run không ghi, để không giả lập được trạng thái enabled.
if [ "$DRY" != "1" ]; then
  printf '%s\n' "$NOW" > "$HEARTBEAT_FILE" 2>/dev/null || true
fi

DESIRED=""
[ -f "$DESIRED_FILE" ] && DESIRED="$(tr -d '[:space:]' < "$DESIRED_FILE")"
if [ "$DESIRED" != "running" ]; then
  silent "worker-not-running" '{"desired":"not-running"}'
fi

worker_alive() {
  [ -f "$PID_FILE" ] || return 1
  local pid
  pid="$(tr -d '[:space:]' < "$PID_FILE")"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

presence_stale() {
  # Worker còn sống nhưng last_presence_at cũ quá 180s: Hub coi offline
  # (ngưỡng 120s) dù tiến trình chưa chết. Không đọc được thì coi như tươi.
  local ts epoch
  [ -f "$BASE/state/status.json" ] || return 1
  ts="$(grep -o '"last_presence_at": "[^"]*"' "$BASE/state/status.json" 2>/dev/null | head -1 | cut -d'"' -f4)"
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

if [ -n "$RESTART_MODE" ]; then
  LAST_ATTEMPT=0
  FAILS=0
  LAST_WAKE=0
  if [ -f "$RESTART_STATE" ]; then
    read -r LAST_ATTEMPT FAILS LAST_WAKE < "$RESTART_STATE" || true
  fi
  case "$LAST_ATTEMPT" in ''|*[!0-9]*) LAST_ATTEMPT=0 ;; esac
  case "$FAILS" in ''|*[!0-9]*) FAILS=0 ;; esac
  case "$LAST_WAKE" in ''|*[!0-9]*) LAST_WAKE=0 ;; esac
  if [ $((NOW - LAST_ATTEMPT)) -lt 60 ]; then
    silent "worker-restart-backoff" '{}'
  fi
  if [ "$DRY" = "1" ]; then
    silent "worker-dead-dry-run" '{}'
  fi
  if [ "$RESTART_MODE" = "restart" ]; then
    timeout 45 bash "$BASE/supervisor.sh" restart >/dev/null 2>&1 || true
  else
    timeout 30 bash "$BASE/supervisor.sh" >/dev/null 2>&1 || true
  fi
  sleep 2
  if worker_alive; then
    echo "$NOW 0 $LAST_WAKE" > "$RESTART_STATE"
    log "worker-restarted" '{}' || true
  else
    FAILS=$((FAILS + 1))
    if [ "$FAILS" -ge 3 ] && [ $((NOW - LAST_WAKE)) -ge 1800 ]; then
      echo "$NOW $FAILS $NOW" > "$RESTART_STATE"
      wake "worker-restart-failed" "{\"fails\":$FAILS}"
    fi
    echo "$NOW $FAILS $LAST_WAKE" > "$RESTART_STATE"
    silent "worker-restart-failed-retrying" "{\"fails\":$FAILS}"
  fi
fi

for q in "$QUEUE"/*.json; do
  [ -e "$q" ] || continue
  JOB_ID="$(basename "$q" .json)"
  Q_MTIME="$(stat -c %Y "$q" 2>/dev/null || echo 0)"
  if [ -f "$RESULTS/$JOB_ID.result.json" ]; then
    if [ "$DRY" != "1" ]; then
      SEEN="$(awk -F '\t' -v id="$JOB_ID" '$1==id{f=1} END{print f+0}' "$DONE_FILE" 2>/dev/null || echo 0)"
      if [ "$SEEN" != "1" ]; then
        printf '%s\t%s\n' "$JOB_ID" "$Q_MTIME" >> "$DONE_FILE"
      fi
    fi
    continue
  fi
  DONE_MTIME="$(awk -F '\t' -v id="$JOB_ID" '$1==id{m=$2} END{print m}' "$DONE_FILE" 2>/dev/null || true)"
  if [ -n "$DONE_MTIME" ] && [ "$Q_MTIME" -le "$DONE_MTIME" ]; then
    continue
  fi
  MARKER="$EXECUTING/$JOB_ID.claimed-by-hook"
  if [ -f "$MARKER" ]; then
    MARKED_AT="$(stat -c %Y "$MARKER" 2>/dev/null || echo 0)"
    if [ $((NOW - MARKED_AT)) -lt 600 ]; then
      continue
    fi
    [ "$DRY" != "1" ] && rm -f "$MARKER"
  fi
  PROMPT="$(jq -r '.prompt // ""' "$q" 2>/dev/null || echo "")"
  if [ "$DRY" != "1" ]; then
    echo "$NOW" > "$MARKER"
  fi
  wake "task-ready" "{\"job_id\":\"$JOB_ID\",\"prompt\":$(jq -Rn --arg p "$PROMPT" '$p')}"
done

silent "no-pending-task" '{}'
