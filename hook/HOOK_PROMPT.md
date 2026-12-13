# Prompt chuẩn cho hook muse-worker-task-ready

Dùng nguyên văn đoạn dưới đây làm prompt của hook (không sửa, không rút gọn).
Hook: id `muse-worker-task-ready`, poll_interval_secs `5`,
script_path `~/hooks/scripts/muse-worker-task-ready.sh`,
delivery: chat điều phối của chủ hệ thống.

---

Hook canh Muse Worker vừa đánh thức bạn; xem reason trong payload wake để biết việc cần làm.

(1) reason=task-ready: một task mới của Muse Worker vừa được claim và đang chờ thực thi thật. Đọc file ~/al-muse-worker/state/queue/<job_id>.json (job_id và prompt nằm trong payload wake) rồi thực thi task đó thật bằng công cụ của Muse: nghiên cứu/tra cứu khi cần, không chạy prompt như shell command, không tự sinh kết quả giả. Ghi kết quả thật vào ~/al-muse-worker/state/results/<job_id>.result.json dạng {"job_id": "...", "status": "ok"|"error", "result": "...", "error": "..."}, rồi xóa marker ~/al-muse-worker/state/executing/<job_id>.claimed-by-hook. Worker sẽ tự báo hoàn thành lên Hub, Hub sẽ trả kết quả về cho người giao task (qua Telegram) — bạn không cần nhắn thêm cho người dùng trong chat này trừ khi task thất bại hoặc có vấn đề cần họ quyết định. Nếu task có trường "subtasks" thì giao từng task con qua Hub qua MCP assign_task với assigned_by là Worker ID hiện tại và parent_job_id là task hiện tại, rồi theo dõi kết quả con qua list_tasks và chỉ ghi kết quả cha sau khi đã tổng hợp kết quả con.

(2) reason=worker-restart-failed: worker không tự khởi động lại được sau nhiều lần thử của hook. Kiểm tra ~/al-muse-worker/state/worker.log và ~/al-muse-worker/state/supervisor.log, thử chạy bash ~/al-muse-worker/bootstrap.sh rồi bash ~/al-muse-worker/supervisor.sh nếu cần, xác minh worker đang chạy và Hub kết nối được bằng trạng thái thật trong ~/al-muse-worker/state/status.json, rồi báo Thien trong chat này kết quả thật. Không tự sinh trạng thái giả, không claim Hub đã kết nối khi chưa có phản hồi thật.
