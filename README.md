# al-muse-worker

Worker kết nối Muse Task Hub.

[Xem hướng dẫn cài đặt Linux VM và phục hồi khi thay VM](MUSE_SETUP.md).

Lưu ý: worker đã có heartbeat và delegation; cần adapter Muse thực tế trước khi chạy production.

## Prompt dành cho Muse AI

Đọc và thực hiện [MUSE_PROMPT.md](MUSE_PROMPT.md) để tạo workspace quản trị có màn hình cấu hình và triển khai worker.

## API Worker và Lead
Worker gửi presence mỗi 30 giây độc lập với task; Hub đánh dấu Offline sau 120 giây. Task heartbeat gia hạn lease riêng. Cấu hình role lead để bật callback delegate(role, prompt, target_worker_id=None). Callback tự gắn assigned_by bằng Worker ID và parent_job_id bằng task hiện tại. Target phải có role phù hợp. Lead theo dõi kết quả qua GET /api/tasks; không báo hoàn thành task cha trước khi tổng hợp kết quả nếu yêu cầu cần kết quả con. Tránh chờ task con do chính Lead phải thực hiện.
Adapter local được cấu hình qua MUSE_ADAPTER_MODULE, cung cấp execute(task, lost_event, delegate). Adapter phải thực thi thật, kiểm tra lost_event và dừng an toàn khi mất lease, không thực thi prompt như shell. delegate là None với worker thường. Không có adapter thì worker từ chối khởi động. ID/role tự khai báo, không phải cơ chế xác thực; chỉ sử dụng mạng tin cậy.

## Worker v2 — adapter thật đi kèm

- `muse_adapter.py` là adapter Muse thật (`MUSE_ADAPTER_MODULE=muse_adapter`):
  worker chờ kết quả thật từ runtime Muse mới báo complete cho Hub.
- `bootstrap.sh` / `supervisor.sh`: cài đặt và giám sát idempotent.
- Presence độc lập mỗi 30 giây; task heartbeat gia hạn lease; role `lead`
  giao task cho worker khác (xem `MUSE_PROMPT.md` mục API Worker và Lead).
- Không commit `worker.env` hay `state/` — xem `.gitignore`.
