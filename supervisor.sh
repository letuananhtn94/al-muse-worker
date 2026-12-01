#!/bin/bash
# Supervisor cho Muse Worker — được cron của nền tảng gọi định kỳ.
# Idempotent, chống chạy trùng, tôn trọng Stop của người dùng.
# Không ghi đè cấu hình. Không in bí mật.
set -u
BASE="$HOME/al-muse-worker"
STATE="$BASE/state"
LOG="$STATE/supervisor.log"
mkdir -p "$STATE/queue" "$STATE/results"
DESIRED="running"
[ -f "$STATE/desired_state.txt" ] && DESIRED="$(cat "$STATE/desired_state.txt" | tr -d '[:space:]')"
echo "$(date -u +%FT%TZ) supervisor: desired=$DESIRED" >> "$LOG"
if [ "$DESIRED" = "stopped" ]; then
  if [ -f "$STATE/worker.pid" ]; then
    PID="$(cat "$STATE/worker.pid" 2>/dev/null || true)"
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
      kill -TERM "$PID" 2>/dev/null || true
      echo "$(date -u +%FT%TZ) supervisor: stopped worker pid=$PID" >> "$LOG"
    fi
  fi
  exit 0
fi
# supervisor.sh restart: dừng worker hiện tại (SIGTERM, chờ tối đa 10s,
# rồi SIGKILL nếu cần) rồi khởi động lại với code/cấu hình mới.
if [ "${1:-}" = "restart" ]; then
  echo "running" > "$STATE/desired_state.txt"
  if [ -f "$STATE/worker.pid" ]; then
    PID="$(cat "$STATE/worker.pid" 2>/dev/null || true)"
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
      kill -TERM "$PID" 2>/dev/null || true
      for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$PID" 2>/dev/null || break; sleep 1; done
      if kill -0 "$PID" 2>/dev/null; then kill -KILL "$PID" 2>/dev/null || true; sleep 1; fi
      echo "$(date -u +%FT%TZ) supervisor: restarted, stopped old worker pid=$PID" >> "$LOG"
    fi
  fi
fi
# desired=running: khởi động lại nếu chưa chạy
if [ -f "$STATE/worker.pid" ]; then
  PID="$(cat "$STATE/worker.pid" 2>/dev/null || true)"
  if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
    echo "$(date -u +%FT%TZ) supervisor: worker already running pid=$PID" >> "$LOG"
    exit 0
  fi
fi
# Kiểm tra lock còn giữ không (worker khác đang chạy)
if [ -f "$BASE/.venv/bin/python" ] && [ -f "$BASE/muse_worker.py" ]; then
  cd "$BASE" || exit 1
  nohup "$BASE/.venv/bin/python" "$BASE/muse_worker.py" >> /dev/null 2>&1 &  # log() already writes worker.log; redirect stdout to avoid duplicate lines
  echo "$(date -u +%FT%TZ) supervisor: started worker pid=$!" >> "$LOG"
else
  echo "$(date -u +%FT%TZ) supervisor: venv or worker missing, run bootstrap.sh first" >> "$LOG"
  exit 1
fi
