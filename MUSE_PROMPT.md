# Yêu cầu Muse cài Muse Worker theo chuẩn v1.3

Đọc `INSTALL_STANDARD.md` trong repo này và làm đúng nguyên văn.
Không tự chọn kiến trúc, cấu hình hay cơ chế phục hồi khác; lệch chuẩn
là chưa cài xong.

Chủ hệ thống cấp: Hub URL, Worker ID (duy nhất trên Hub), roles.
Token MCP nhập qua form bảo mật vào secret store kết nối
`custom.muse-hub` — không ghi token vào file, env, Git hay log,
không commit Hub URL thật.

Các bước:
1. Lấy đúng bản repo đã ghim vào `~/al-muse-worker`.
2. `bash install.sh --hub-url <hub> --worker-id <id> --roles <roles>`
3. Làm đúng checklist `install.sh` in ra: secret store `custom.muse-hub`,
   hook `muse-worker-task-ready` poll 5s với prompt nguyên văn
   `hook/HOOK_PROMPT.md` (dry-run trước, đúng mới enable),
   `bash supervisor.sh`.
4. `bash doctor.sh --full` phải PASS toàn bộ; đối chiếu `hooks.list`
   hook enabled và poll_interval_secs=5.
5. Nghiệm thu theo INSTALL_STANDARD.md mục 6: task test đúng Worker ID
   hoàn thành đầu-cuối qua Hub, hook đánh thức được agent.

Báo cáo theo mẫu mục 6: chuẩn v1.3, Worker ID, roles, kết quả doctor,
job_id task test, thời gian. Không tuyên bố thành công nếu chưa
nghiệm thu thật. Không chạy poller MCP native song song, không cron
agent giám sát, không systemd, không sửa tay worker.env/script hook.

Prompt copy-paste đầy đủ để chủ hệ thống gửi cho Muse mới: `SETUP_PROMPT.md`.
