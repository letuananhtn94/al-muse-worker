#!/bin/bash
# Bootstrap idempotent cho Muse Worker — chạy lại an toàn sau khi VM bị thay.
# - Không ghi đè worker.env đã có (cp -n).
# - Không commit / in credential. Git clone trực tiếp sẽ thất bại với repo
#   private nếu không có credential git; file repo được khôi phục qua
#   GitHub App (MCP) như lần cài đầu, hoặc từ bản sao bền vững trong $HOME.
# - Tạo venv nếu thiếu, cài requirements, tạo thư mục state, tạo unit systemd
#   user (chỉ là file cấu hình; bus systemd user chưa được kiểm chứng trên VM này).
# - Cơ chế phục hồi chính được nền tảng hỗ trợ là: $HOME bền vững +
#   cron của Muse (runtime-managed) gọi supervisor.sh định kỳ.
#   Không có startup hook / cloud-init / template VM nào do nền tảng
#   cung cấp cho agent đăng ký từ trong VM — đã kiểm tra tài liệu
#   ~/docs/chat/scheduling-and-watching.md, không có cơ chế đó.
set -u
BASE="$HOME/al-muse-worker"
cd "$BASE" || { echo "bootstrap: $BASE not found"; exit 1; }
mkdir -p "$BASE/state/queue" "$BASE/state/results"
if [ ! -d "$BASE/.venv" ]; then
  python3 -m venv .venv
fi
"$BASE/.venv/bin/pip" install -q -r requirements.txt
cp -n worker.env.example worker.env 2>/dev/null || true
chmod 600 worker.env 2>/dev/null || true
grep -q MUSE_ADAPTER_MODULE worker.env || echo "MUSE_ADAPTER_MODULE=muse_adapter" >> worker.env
# desired_state mặc định: running, nhưng không ghi đè nếu đã có (tôn trọng Stop cũ)
if [ ! -f "$BASE/state/desired_state.txt" ]; then
  echo "running" > "$BASE/state/desired_state.txt"
fi
mkdir -p "$HOME/.config/systemd/user"
cat > "$HOME/.config/systemd/user/muse-worker.service" << 'UNIT'
[Unit]
Description=Muse Task Worker
StartLimitIntervalSec=0

[Service]
Type=simple
WorkingDirectory=%h/al-muse-worker
EnvironmentFile=%h/al-muse-worker/worker.env
Environment=PYTHONUNBUFFERED=1
ExecStart=%h/al-muse-worker/.venv/bin/python %h/al-muse-worker/muse_worker.py
Restart=always
RestartSec=5

[Install]
WantedBy=default.target
UNIT
echo "bootstrap: done. systemd user unit written to ~/.config/systemd/user/muse-worker.service"
echo "bootstrap: NOTE — systemctl --user needs a user bus; on this VM it reports 'Failed to connect to bus'. Primary recovery is the Muse cron watchdog calling supervisor.sh."
