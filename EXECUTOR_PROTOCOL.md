# Giao thức thực thi task thật (Muse runtime) — Worker v2

Worker (`muse_worker.py`) KHÔNG tự thực thi prompt, KHÔNG chạy shell,
KHÔNG báo complete khi chưa có kết quả thật.

## Adapter thật

`MUSE_ADAPTER_MODULE` trong `worker.env` chỉ tới module adapter,
mặc định `muse_adapter` (file `muse_adapter.py` đi kèm repo).
Adapter cung cấp `execute(task, lost_event, delegate)`:

- `task`: dict task nguyên vẹn từ Hub (`job_id`, `role`, `prompt`,
  `assigned_by`, `parent_job_id`, `target_worker_id`, ...).
- `lost_event`: được đặt khi mất lease (task heartbeat thất bại);
  adapter phải dừng an toàn, không báo complete.
- `delegate`: callback chỉ khi worker có role `lead`, ngược lại là `None`.
  Worker không có adapter thì từ chối khởi động.

## Luồng thật

1. Worker poll Hub `POST /api/tasks/claim`, nhận task.
2. Adapter ghi task nguyên vẹn vào `state/queue/<job_id>.json`,
   worker đặt `state/status.json` thành `running-task`, ghi lease deadline
   và `assigned_by` / `parent_job_id` / `target_worker_id`.
3. Runtime Muse (agent / subagent / hook, xem dưới) đọc file queue,
   thực thi task bằng công cụ của Muse, KHÔNG dùng shell để chạy prompt.
4. Runtime ghi kết quả thật vào `state/results/<job_id>.result.json`:
   `{"job_id": "...", "status": "ok"|"error", "result": "...", "error": "..."}`
5. Worker thấy file kết quả trước khi hết lease thì mới gọi
   `POST /api/tasks/<job_id>/complete` (nếu ok) hoặc `/fail` (nếu error).
6. Hết lease trước khi có kết quả: worker gọi `/fail` với `retry: true`,
   KHÔNG báo complete giả. Hub có thể giao lại task (reclaim).

## Heartbeat

- **Presence độc lập mỗi 30 giây**: thread riêng gọi
  `POST /api/workers/heartbeat` với `{worker_id, roles}`, không phụ
  thuộc task. Hub đánh dấu Offline sau 120 giây. Ghi vào
  `state/status.json` (`last_presence_at`, `presence_ok`).
- **Task heartbeat gia hạn lease riêng**: mỗi `min(60, lease/3)` giây gọi
  `POST /api/tasks/<job_id>/heartbeat`. Thất bại thì đặt `lost_event`,
  adapter dừng, worker không báo complete.
- Heartbeat cấu hình mặc định 60 giây, lease mặc định 300 giây,
  polling mặc định 5 giây, theo `worker.env`.

## Gán task theo role / Muse ID

- Task có `target_worker_id`: chỉ đúng Worker đó được nhận, ưu tiên hơn role.
- Task không có `target_worker_id`: Worker nào có `role` của task đều nhận được.
- Hub lọc ở phía server khi claim (`worker_id` + `roles` trong request claim).
- Worker kiểm tra lại sau khi claim (`_assignment_mismatch`): không khớp
  thì trả task về Hub bằng `/fail` với `retry: true`, không thực thi,
  không báo complete, chờ 30 giây trước lần claim tiếp theo để tránh
  claim lại liên tục cùng một task.
- Delegate: `target_worker_id` phải đúng định dạng (chữ, số, `-`, `_`,
  tối đa 64 ký tự) và khác Worker ID hiện tại (không tự giao cho chính mình).
- Workspace hiển thị cách gán của từng task (theo role / theo Muse ID),
  cho biết Worker hiện tại có đủ điều kiện nhận hay không kèm lý do,
  và cho đổi cách gán với task đang chờ.

## Lead / delegate

- Chỉ khi `lead` nằm trong `MUSE_ROLES`, worker mới truyền callback
  `delegate(role, prompt, target_worker_id=None)` cho adapter.
- `delegate` gọi `POST /api/tasks` với `assigned_by` = Worker ID hiện tại
  và `parent_job_id` = task hiện tại; target phải có role phù hợp.
- Adapter chỉ trả kết quả task cha sau khi đã theo dõi kết quả các task
  con qua `GET /api/tasks` và tổng hợp. Không báo hoàn thành task cha
  trước khi có kết quả con nếu cần kết quả con.

## Kích hoạt thực thi: hook tức thì + cron fallback

- **Hook (khuyên dùng, nền tảng Muse)**: script poll nhẹ kiểm tra
  `state/queue/` mỗi 10 giây; có task chưa có kết quả thì đánh thức
  agent thực thi ngay, không chờ lượt cron. Marker chống đánh thức lặp
  đặt tại `state/executing/<job_id>.claimed-by-hook`.
- **Cron giám sát (fallback)**: cron của nền tảng gọi `supervisor.sh`
  định kỳ, kiểm tra worker, đồng bộ cấu hình và giao task trong hàng đợi
  cho subagent thực thi. Cách này vẫn đúng nhưng chậm hơn vì mỗi lượt
  chạy cron tốn 1–5 phút và các lượt mới bị gộp/hủy khi lượt cũ còn chạy.

## Chống trùng / Stop / Khởi động lại

- File lock `state/worker.lock` (flock). Worker thứ hai thoát ngay.
- File `state/desired_state.txt` = `stopped` thì worker thoát êm
  và supervisor không khởi động lại.
- `supervisor.sh restart`: dừng worker hiện tại (SIGTERM, chờ tối đa
  10 giây) rồi khởi động lại — Restart đổi pid thật, Start thường
  không tạo trùng.
- `bootstrap.sh`: idempotent, tạo venv, cài dependencies, `cp -n`
  `worker.env` (không ghi đè cấu hình cũ), thêm `MUSE_ADAPTER_MODULE`
  nếu thiếu, ghi unit systemd user (bus chưa được kiểm chứng trên VM
  này; cơ chế phục hồi chính là $HOME bền vững + cron/hook của nền tảng).
