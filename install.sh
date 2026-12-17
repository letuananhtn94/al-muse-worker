#!/usr/bin/env bash
# Cài đặt chuẩn Muse Worker (INSTALL_STANDARD.md, chuẩn v1.3).
# Idempotent: chạy lại để sửa lệch cấu hình. Không ghi token, không in bí mật.
#
# Cách dùng:
#   bash install.sh --hub-url https://hub.example.com --worker-id muse-ten --roles general
#   bash install.sh            # giữ hub/id/roles hiện có, chuẩn hoá phần còn lại
#   bash install.sh --dry-run  # chỉ in việc sẽ làm
#   bash install.sh --skip-venv
#
# Biến môi trường (chỉ dùng khi kiểm thử): AL_WORKER_HOME, HOOKS_DIR.
set -euo pipefail

STANDARD_VERSION=1.3
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
BASE="${AL_WORKER_HOME:-$HOME/al-muse-worker}"
HOOKS_DIR="${HOOKS_DIR:-$HOME/hooks}"
DRY_RUN=0
SKIP_VENV=0
HUB_URL=""
WORKER_ID=""
ROLES=""

while [ $# -gt 0 ]; do
  case "$1" in
    --hub-url) HUB_URL="$2"; shift 2 ;;
    --worker-id) WORKER_ID="$2"; shift 2 ;;
    --roles) ROLES="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --skip-venv) SKIP_VENV=1; shift ;;
    *) echo "install: tham số không rõ: $1" >&2; exit 2 ;;
  esac
done

say() { echo "install: $*"; }
run() {
  if [ "$DRY_RUN" = "1" ]; then
    say "[dry-run] $*"
  else
    "$@"
  fi
}

# Đọc cấu hình hiện có (nếu có) để giữ hub/id/roles khi không truyền tham số.
ENV_FILE="$BASE/worker.env"
env_get() {
  [ -f "$ENV_FILE" ] || return 0
  grep -E "^$1=" "$ENV_FILE" 2>/dev/null | tail -1 | cut -d= -f2- || true
}
[ -n "$HUB_URL" ] || HUB_URL="$(env_get MUSE_HUB_URL)"
[ -n "$WORKER_ID" ] || WORKER_ID="$(env_get MUSE_WORKER_ID)"
[ -n "$ROLES" ] || ROLES="$(env_get MUSE_ROLES)"

MISSING=""
[ -n "$HUB_URL" ] || MISSING="$MISSING --hub-url"
[ -n "$WORKER_ID" ] || MISSING="$MISSING --worker-id"
[ -n "$ROLES" ] || MISSING="$MISSING --roles"
if [ -n "$MISSING" ]; then
  echo "install: thiếu tham số bắt buộc:$MISSING" >&2
  echo "install: chủ hệ thống cấp hub-url, worker-id (duy nhất trên Hub) và roles." >&2
  exit 2
fi

# Kiểm tra hợp đồng cấu hình (INSTALL_STANDARD.md mục 2).
case "$HUB_URL" in
  https://*) ;;
  *) echo "install: --hub-url phải là HTTPS origin, ví dụ https://hub.example.com" >&2; exit 2 ;;
esac
case "$HUB_URL" in
  */mcp|*/mcp/) echo "install: --hub-url không kèm /mcp" >&2; exit 2 ;;
esac
HUB_URL="${HUB_URL%/}"
if ! printf '%s' "$WORKER_ID" | grep -Eq '^[a-z0-9][a-z0-9-]{2,31}$'; then
  echo "install: --worker-id phải gồm chữ thường/số/gạch ngang, 3-32 ký tự" >&2
  exit 2
fi
ALLOWED_ROLES="general lead coder researcher writer reviewer video"
OLD_IFS="$IFS"; IFS=','
for r in $ROLES; do
  case " $ALLOWED_ROLES " in
    *" $r "*) ;;
    *) IFS="$OLD_IFS"; echo "install: role không thuộc danh sách chuẩn: $r (cho phép: $ALLOWED_ROLES)" >&2; exit 2 ;;
  esac
done
IFS="$OLD_IFS"

say "chuẩn v$STANDARD_VERSION, đích: $BASE, worker: $WORKER_ID, roles: $ROLES"

# 1. Thư mục + file code (không đụng state/queue, state/results).
run mkdir -p "$BASE/state/queue" "$BASE/state/results" "$BASE/state/executing" "$BASE/hook"
run mkdir -p "$HOOKS_DIR/scripts" "$HOOKS_DIR/state"
if [ "$SRC_DIR" != "$BASE" ]; then
  for f in muse_worker.py muse_adapter.py hub_mcp_client.py supervisor.sh bootstrap.sh \
           install.sh doctor.sh requirements.txt worker.env.example \
           INSTALL_STANDARD.md MUSE_PROMPT.md MUSE_SETUP.md EXECUTOR_PROTOCOL.md README.md; do
    [ -f "$SRC_DIR/$f" ] && run cp -f "$SRC_DIR/$f" "$BASE/$f"
  done
  run cp -f "$SRC_DIR/hook/muse-worker-task-ready.sh" "$BASE/hook/muse-worker-task-ready.sh"
  run cp -f "$SRC_DIR/hook/muse-worker-watchdog.sh" "$BASE/hook/muse-worker-watchdog.sh"
  run cp -f "$SRC_DIR/hook/HOOK_PROMPT.md" "$BASE/hook/HOOK_PROMPT.md"
fi
run chmod +x "$BASE/supervisor.sh" "$BASE/bootstrap.sh" "$BASE/install.sh" "$BASE/doctor.sh" \
  "$BASE/hook/muse-worker-task-ready.sh" "$BASE/hook/muse-worker-watchdog.sh"

# 2. venv + thư viện.
if [ "$SKIP_VENV" = "1" ]; then
  say "bỏ qua venv (--skip-venv)"
elif [ ! -x "$BASE/.venv/bin/python" ]; then
  run python3 -m venv "$BASE/.venv"
  run "$BASE/.venv/bin/pip" install -q -r "$BASE/requirements.txt"
else
  say "venv đã có"
fi

# 3. worker.env chuẩn hoá: đúng các khóa dưới đây, không có token.
NEW_ENV="$(cat <<EOF
MUSE_HUB_URL=$HUB_URL
MUSE_WORKER_ID=$WORKER_ID
MUSE_ROLES=$ROLES
MUSE_LEASE_SECONDS=300
MUSE_HEARTBEAT_SECONDS=60
MUSE_POLLING_SECONDS=5
MUSE_ADAPTER_MODULE=muse_adapter
EOF
)"
if [ "$DRY_RUN" = "1" ]; then
  say "[dry-run] ghi $ENV_FILE (chuẩn hoá, chmod 600, không token)"
else
  if [ -f "$ENV_FILE" ] && [ "$(cat "$ENV_FILE")" != "$NEW_ENV" ]; then
    cp -f "$ENV_FILE" "$ENV_FILE.bak"
    say "đã sao lưu worker.env cũ thành worker.env.bak"
  fi
  printf '%s\n' "$NEW_ENV" > "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  say "đã ghi worker.env chuẩn (chmod 600, không token)"
fi

# 4. desired_state: tạo running nếu chưa có, không ghi đè (tôn trọng Stop).
if [ ! -f "$BASE/state/desired_state.txt" ]; then
  if [ "$DRY_RUN" = "1" ]; then
    say "[dry-run] tạo state/desired_state.txt = running"
  else
    echo "running" > "$BASE/state/desired_state.txt"
  fi
fi

# 5. Script hook chuẩn.
run cp -f "$BASE/hook/muse-worker-task-ready.sh" "$HOOKS_DIR/scripts/muse-worker-task-ready.sh"
run chmod +x "$HOOKS_DIR/scripts/muse-worker-task-ready.sh"
run cp -f "$BASE/hook/muse-worker-watchdog.sh" "$HOOKS_DIR/scripts/muse-worker-watchdog.sh"
run chmod +x "$HOOKS_DIR/scripts/muse-worker-watchdog.sh"
say "đã cài script hook + watchdog chuẩn vào $HOOKS_DIR/scripts/"

cat <<EOF

install: phần script xong. Muse PHẢI làm tiếp đúng checklist này (script không tự làm được):
  1. Token MCP: kết nối secret store tên custom.muse-hub cho host của Hub
     (chủ hệ thống nhập token qua form bảo mật). Không ghi token vào file/env/log.
  2. Hook: tạo/cập nhật hook id muse-worker-task-ready, poll_interval_secs=5,
     script_path ~/hooks/scripts/muse-worker-task-ready.sh,
     prompt nguyên văn trong hook/HOOK_PROMPT.md, delivery là chat điều phối.
     Chạy dry-run trước, đúng mới enable. Đối chiếu hooks.view sau khi
     enable: enabled, poll 5, script_path đúng (không dán script trực tiếp).
  3. Hook watchdog: tạo/cập nhật hook id muse-worker-watchdog,
     poll_interval_secs=60, script_path ~/hooks/scripts/muse-worker-watchdog.sh,
     delivery là chat điều phối. Dry-run trước (phải im lặng khi hook chính
     khỏe), đúng mới enable. Đối chiếu hooks.view: enabled, poll 60,
     script_path đúng (không dán script trực tiếp).
  4. Thêm dòng kiểm tra worker vào HEARTBEAT.md theo nguyên văn trong
     INSTALL_STANDARD.md.
  5. Khởi động worker: bash $BASE/supervisor.sh
  6. Chờ ít nhất 70 giây cho cả hai hook ghi heartbeat, rồi kiểm tra:
     bash $BASE/doctor.sh --full  (phải PASS toàn bộ, gồm heartbeat
     hook chính < 30s và heartbeat watchdog < 90s)
  7. Nghiệm thu: giao 1 task test đúng Worker ID $WORKER_ID qua Hub,
     hook phải đánh thức agent, kết quả thật phải về Hub; và tắt hook
     chính + kill worker, watchdog phải tự khởi động lại worker trong
     tối đa ~3 phút, rồi bật lại hook chính. Chưa qua thì chưa xong.
EOF
