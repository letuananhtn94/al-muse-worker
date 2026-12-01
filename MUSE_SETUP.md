# Cài đặt Muse Worker trên Linux VM

Repo private: https://github.com/letuananhtn94/al-muse-worker
Hub: https://hub.example.com (API task không cần auth; chỉ dùng mạng/IP được chủ hệ thống cho phép).

## Yêu cầu trước khi chạy
- Python 3.9+, git, venv; kiểm tra quyền truy cập repo bằng credential được cấp riêng, không lưu token vào repo hoặc log.
- Kiểm tra curl -fsS https://hub.example.com/health
- Đọc muse_worker.py. worker yêu cầu adapter Muse thực tế; KHÔNG chạy worker thật cho đến khi tích hợp runtime Muse thực tế, có phạm vi quyền được chủ hệ thống duyệt. Không chạy prompt như shell command. Không báo complete giả.
- Tích hợp heartbeat định kỳ (ví dụ 60 giây với lease 300 giây) khi đang thực hiện task; dừng công việc nếu mất quyền lease; đảm bảo tác vụ có thể retry an toàn. Dùng worker ID riêng cho mỗi instance đang chạy; giữ role theo cấu hình được cấp.

## Cài đặt (sau khi adapter thực thi thật đã được kiểm thử)
Clone vào thư mục bền vững được cấp cho user Muse. Ví dụ:
```sh
git clone https://github.com/letuananhtn94/al-muse-worker.git "$HOME/al-muse-worker"
cd "$HOME/al-muse-worker"
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
cp -n worker.env.example worker.env
chmod 600 worker.env
```
Sửa worker.env với ID và roles riêng, không ghi đè cấu hình cũ. Không chạy bằng root.

## Service systemd
Chỉ dùng nếu nền tảng cho phép background service lâu dài. Tạo ~/.config/systemd/user/muse-worker.service:
```ini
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
```
```sh
systemctl --user daemon-reload
systemctl --user enable --now muse-worker.service
systemctl --user status muse-worker.service
journalctl --user -u muse-worker.service -n 50 --no-pager
```
Nếu được quản trị viên cho phép, bật lingering bằng loginctl enable-linger cho user Muse để user service chạy khi không đăng nhập. Nếu không có systemd, sử dụng supervisor hoặc startup mechanism chính thức của nền tảng, không tìm cách vượt giới hạn vòng đời VM.

## VM bị thay mới
Systemd không tồn tại sau khi ổ đĩa bị hủy. Đăng ký quy trình clone/restore cấu hình/cài dependency/khôi phục adapter/start service trong startup hook, cloud-init, template VM hoặc automation chính thức lưu bên ngoài VM. Giữ bản adapter đã duyệt và cấu hình role trong kho bền vững; credential GitHub lấy qua secret store được cấp. Bootstrap chạy lặp an toàn, không tạo worker trùng, không ghi đè cấu hình hiện có. Nếu Muse không cung cấp cơ chế này, báo rõ giới hạn và yêu cầu chủ hệ thống cấu hình; không tuyên bố tự khởi động trên VM mới khi chưa kiểm chứng.
Kiểm thử bằng task vô hại, restart service, reboot nếu được phép, và tạo VM thay thế nếu được phép. Báo kết quả thật và log đã bỏ bí mật. Hub có cơ chế reclaim lease khi claim/list task, nên task có thể được giao lại; không đảm bảo exactly-once.

## API Worker và Lead
Worker gửi presence mỗi 30 giây độc lập với task; Hub đánh dấu Offline sau 120 giây. Task heartbeat gia hạn lease riêng. Cấu hình role lead để bật callback delegate(role, prompt, target_worker_id=None). Callback tự gắn assigned_by bằng Worker ID và parent_job_id bằng task hiện tại. Target phải có role phù hợp. Lead theo dõi kết quả qua GET /api/tasks; không báo hoàn thành task cha trước khi tổng hợp kết quả nếu yêu cầu cần kết quả con. Tránh chờ task con do chính Lead phải thực hiện.
Adapter local được cấu hình qua MUSE_ADAPTER_MODULE, cung cấp execute(task, lost_event, delegate). Adapter phải thực thi thật, kiểm tra lost_event và dừng an toàn khi mất lease, không thực thi prompt như shell. delegate là None với worker thường. Không có adapter thì worker từ chối khởi động. ID/role tự khai báo, không phải cơ chế xác thực; chỉ sử dụng mạng tin cậy.

## Cài đặt nhanh bằng script đi kèm (Worker v2)

Repo đã kèm adapter Muse thật và script vận hành, để Muse khác cài
mà không phải viết lại:

- `muse_adapter.py`: adapter `execute(task, lost_event, delegate)`
  theo `MUSE_ADAPTER_MODULE`. Đặt `MUSE_ADAPTER_MODULE=muse_adapter`
  trong `worker.env` (bootstrap tự thêm nếu thiếu).
- `bootstrap.sh`: idempotent — tạo venv, cài `requirements.txt`,
  `cp -n worker.env` (không ghi đè cấu hình cũ), ghi unit systemd user.
- `supervisor.sh`: khởi động lại worker nếu chưa chạy; `supervisor.sh
  restart` dừng worker cũ rồi khởi động lại (đổi pid thật).
- `EXECUTOR_PROTOCOL.md`: luồng claim → queue → runtime Muse thực thi
  → result file → complete/fail, presence 30 giây, task heartbeat,
  delegate Lead, hook tức thì + cron fallback.
- `.gitignore` đã loại `worker.env`, `state/`, `.venv/` — không commit
  Hub URL / Worker ID thật hay log của instance đang chạy.
