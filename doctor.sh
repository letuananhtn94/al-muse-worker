#!/usr/bin/env bash
# Kiểm tra chuẩn cài đặt Muse Worker (INSTALL_STANDARD.md, chuẩn v1.3).
# In PASS/FAIL/SKIP từng mục, exit 0 chỉ khi không có FAIL.
#   bash doctor.sh          # kiểm tra local
#   bash doctor.sh --full   # thêm --check-hub (gọi MCP thật tới Hub)
# Không in bí mật. Biến môi trường kiểm thử: AL_WORKER_HOME, HOOKS_DIR.
set -u

BASE="${AL_WORKER_HOME:-$HOME/al-muse-worker}"
HOOKS_DIR="${HOOKS_DIR:-$HOME/hooks}"
FULL=0
[ "${1:-}" = "--full" ] && FULL=1
PASS=0
FAIL=0
SKIP=0

ok()   { PASS=$((PASS + 1)); echo "PASS  $1"; }
bad()  { FAIL=$((FAIL + 1)); echo "FAIL  $1"; }
skip() { SKIP=$((SKIP + 1)); echo "SKIP  $1"; }

ENV_FILE="$BASE/worker.env"
env_get() {
  [ -f "$ENV_FILE" ] || return 0
  grep -E "^$1=" "$ENV_FILE" 2>/dev/null | tail -1 | cut -d= -f2- || true
}

# 1. worker.env tồn tại + quyền 600.
if [ -f "$ENV_FILE" ]; then
  ok "worker.env tồn tại"
  MODE="$(stat -c %a "$ENV_FILE" 2>/dev/null || echo '?')"
  if [ "$MODE" = "600" ]; then ok "worker.env mode 600"; else bad "worker.env mode $MODE, phải là 600"; fi
else
  bad "thiếu worker.env (chạy install.sh)"
fi

# 2. Giá trị ghim theo chuẩn.
for kv in "MUSE_LEASE_SECONDS 300" "MUSE_HEARTBEAT_SECONDS 60" \
          "MUSE_POLLING_SECONDS 5" "MUSE_ADAPTER_MODULE muse_adapter"; do
  set -- $kv
  V="$(env_get "$1")"
  if [ "$V" = "$2" ]; then ok "$1=$2"; else bad "$1='$V', chuẩn là $2"; fi
done

# 3. Hub URL: HTTPS origin, không /mcp.
HUB_URL="$(env_get MUSE_HUB_URL)"
case "$HUB_URL" in
  https://*/mcp|https://*/mcp/) bad "MUSE_HUB_URL không được kèm /mcp" ;;
  https://*) ok "MUSE_HUB_URL là HTTPS origin" ;;
  *) bad "MUSE_HUB_URL không phải HTTPS origin: '$HUB_URL'" ;;
esac

# 4. Worker ID đúng định dạng.
WORKER_ID="$(env_get MUSE_WORKER_ID)"
if printf '%s' "$WORKER_ID" | grep -Eq '^[a-z0-9][a-z0-9-]{2,31}$'; then
  ok "MUSE_WORKER_ID đúng định dạng ($WORKER_ID)"
else
  bad "MUSE_WORKER_ID sai định dạng: '$WORKER_ID'"
fi

# 5. Roles thuộc danh sách chuẩn.
ROLES="$(env_get MUSE_ROLES)"
ALLOWED_ROLES="general lead coder researcher writer reviewer video"
ROLES_OK=1
[ -n "$ROLES" ] || ROLES_OK=0
OLD_IFS="$IFS"; IFS=','
for r in $ROLES; do
  case " $ALLOWED_ROLES " in
    *" $r "*) ;;
    *) ROLES_OK=0 ;;
  esac
done
IFS="$OLD_IFS"
if [ "$ROLES_OK" = "1" ]; then ok "MUSE_ROLES thuộc danh sách chuẩn ($ROLES)"; else bad "MUSE_ROLES ngoài danh sách chuẩn: '$ROLES'"; fi

# 6. Không có token trong env.
TOKEN="$(env_get MUSE_MCP_TOKEN)"
if [ -z "$TOKEN" ]; then
  ok "không có token trong worker.env"
else
  bad "có MUSE_MCP_TOKEN trong worker.env — token chỉ được nằm trong secret store"
fi

# 7. File code + venv.
for f in muse_worker.py muse_adapter.py hub_mcp_client.py supervisor.sh \
         hook/muse-worker-task-ready.sh hook/HOOK_PROMPT.md; do
  if [ -f "$BASE/$f" ]; then ok "có $f"; else bad "thiếu $f"; fi
done
if [ -x "$BASE/.venv/bin/python" ]; then
  ok "venv python tồn tại"
  if "$BASE/.venv/bin/python" -c 'import httpx' 2>/dev/null; then
    ok "import httpx được"
  else
    bad "không import được httpx (chạy install.sh)"
  fi
else
  bad "thiếu .venv (chạy install.sh)"
fi

# 8. Thư mục state.
for d in state/queue state/results state/executing; do
  if [ -d "$BASE/$d" ]; then ok "có $d"; else bad "thiếu $d"; fi
done

# 9. desired_state + worker sống + presence tươi.
DESIRED=""
[ -f "$BASE/state/desired_state.txt" ] && DESIRED="$(tr -d '[:space:]' < "$BASE/state/desired_state.txt")"
case "$DESIRED" in
  running|stopped) ok "desired_state=$DESIRED" ;;
  *) bad "desired_state không hợp lệ: '$DESIRED'" ;;
esac
if [ "$DESIRED" = "running" ]; then
  PID=""
  [ -f "$BASE/state/worker.pid" ] && PID="$(tr -d '[:space:]' < "$BASE/state/worker.pid")"
  if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
    ok "worker đang chạy (pid $PID)"
  else
    bad "worker không chạy dù desired=running (chạy supervisor.sh hoặc chờ hook tự khởi động lại)"
  fi
  if [ -f "$BASE/state/status.json" ]; then
    PRESENCE_CHECK="$("$BASE/.venv/bin/python" - "$BASE/state/status.json" <<'PY' 2>/dev/null || echo "error"
import json, sys
from datetime import datetime, timezone
d = json.load(open(sys.argv[1]))
print("reachable" if d.get("hub_reachable") else "unreachable")
ts = d.get("last_presence_at")
if ts:
    age = (datetime.now(timezone.utc) - datetime.fromisoformat(ts.replace("Z", "+00:00"))).total_seconds()
    print(f"presence_age={int(age)}")
else:
    print("presence_age=none")
PY
)"
    case "$PRESENCE_CHECK" in
      *reachable*) ok "Hub kết nối được (status.json)" ;;
      *) bad "Hub chưa kết nối được theo status.json" ;;
    esac
    AGE="$(printf '%s\n' "$PRESENCE_CHECK" | sed -n 's/^presence_age=//p')"
    case "$AGE" in
      ''|none|error) bad "không đọc được last_presence_at" ;;
      *) if [ "$AGE" -lt 120 ]; then ok "presence tươi (${AGE}s < 120s)"; else bad "presence cũ ${AGE}s (>= 120s, Hub sẽ coi offline)"; fi ;;
    esac
  else
    bad "thiếu state/status.json"
  fi
else
  skip "worker/presence (desired=stopped)"
  skip "Hub reachable (desired=stopped)"
fi

# 10. Script hook đã cài khớp bản chuẩn.
if [ -f "$HOOKS_DIR/scripts/muse-worker-task-ready.sh" ]; then
  if cmp -s "$HOOKS_DIR/scripts/muse-worker-task-ready.sh" "$BASE/hook/muse-worker-task-ready.sh"; then
    ok "script hook khớp bản chuẩn"
  else
    bad "script hook khác bản chuẩn (chạy lại install.sh)"
  fi
else
  bad "chưa cài script hook vào $HOOKS_DIR/scripts/"
fi

# 10b. Hook thật sự đang chạy: heartbeat do chính script hook ghi mỗi
# lượt poll 5s. Chỉ có file script trên đĩa là chưa đủ — hook chưa tạo,
# chưa enable, hoặc trỏ sai script_path đều cho heartbeat thiếu/cũ và
# worker sẽ chết lặng ở lần VM bị thay tiếp theo.
HEARTBEAT_FILE="$HOOKS_DIR/state/muse-worker-hook-heartbeat"
if [ -f "$HEARTBEAT_FILE" ]; then
  HB_MTIME="$(stat -c %Y "$HEARTBEAT_FILE" 2>/dev/null || echo 0)"
  HB_AGE=$(( $(date +%s) - HB_MTIME ))
  if [ "$HB_AGE" -ge 0 ] && [ "$HB_AGE" -lt 30 ]; then
    ok "hook đang chạy thật (heartbeat ${HB_AGE}s < 30s)"
  else
    bad "heartbeat hook cũ ${HB_AGE}s (>= 30s): hook chưa enable, trỏ sai script_path, hoặc đã dừng — kiểm tra hooks.list rồi chờ 10s chạy lại doctor"
  fi
else
  bad "chưa có heartbeat hook ($HEARTBEAT_FILE): hook chưa chạy lần nào — tạo + enable hook muse-worker-task-ready (poll 5s), chờ 10s rồi chạy lại doctor"
fi

# 10c. Script watchdog khớp bản chuẩn + watchdog đang chạy thật
# (heartbeat tươi dưới 90s, poll 60s). Cùng bài học v1.1: chỉ có file
# script trên đĩa là chưa đủ.
if [ -f "$HOOKS_DIR/scripts/muse-worker-watchdog.sh" ]; then
  if cmp -s "$HOOKS_DIR/scripts/muse-worker-watchdog.sh" "$BASE/hook/muse-worker-watchdog.sh"; then
    ok "script watchdog khớp bản chuẩn"
  else
    bad "script watchdog khác bản chuẩn (chạy lại install.sh)"
  fi
else
  bad "chưa cài script watchdog vào $HOOKS_DIR/scripts/"
fi
WATCHDOG_HEARTBEAT="$HOOKS_DIR/state/muse-worker-watchdog-heartbeat"
if [ -f "$WATCHDOG_HEARTBEAT" ]; then
  WD_MTIME="$(stat -c %Y "$WATCHDOG_HEARTBEAT" 2>/dev/null || echo 0)"
  WD_AGE=$(( $(date +%s) - WD_MTIME ))
  if [ "$WD_AGE" -ge 0 ] && [ "$WD_AGE" -lt 90 ]; then
    ok "watchdog đang chạy thật (heartbeat ${WD_AGE}s < 90s)"
  else
    bad "heartbeat watchdog cũ ${WD_AGE}s (>= 90s): hook muse-worker-watchdog chưa enable, trỏ sai script_path, hoặc đã dừng — kiểm tra hooks.list rồi chờ 70s chạy lại doctor"
  fi
else
  bad "chưa có heartbeat watchdog ($WATCHDOG_HEARTBEAT): hook muse-worker-watchdog chưa chạy lần nào — tạo + enable hook (poll 60s), chờ 70s rồi chạy lại doctor"
fi

# 11. --full: gọi MCP thật tới Hub.
if [ "$FULL" = "1" ]; then
  if [ -x "$BASE/.venv/bin/python" ]; then
    if (cd "$BASE" && timeout 60 "$BASE/.venv/bin/python" muse_worker.py --check-hub >/dev/null 2>&1); then
      ok "--check-hub qua (MCP thật tới Hub)"
    else
      bad "--check-hub thất bại (kiểm tra token secret store custom.muse-hub và Hub URL)"
    fi
  else
    bad "--check-hub không chạy được vì thiếu venv"
  fi
else
  skip "--check-hub (thêm --full để gọi MCP thật)"
fi

echo "----"
echo "doctor: PASS $PASS, FAIL $FAIL, SKIP $SKIP"
echo "doctor: heartbeat tươi chứng minh hook đang chạy; Muse vẫn đối chiếu thêm hooks.list — poll_interval_secs phải bằng 5."
[ "$FAIL" = "0" ]
