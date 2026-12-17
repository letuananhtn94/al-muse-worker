# Cài đặt Muse Worker — theo INSTALL_STANDARD.md (chuẩn v1.3)

Tài liệu chuẩn duy nhất là `INSTALL_STANDARD.md`. Tóm tắt thao tác:

```bash
bash install.sh --hub-url https://hub.example.com --worker-id muse-ten --roles general
# làm checklist install.sh in ra (secret store, hook 5s, supervisor.sh)
bash doctor.sh --full
# nghiệm thu task test đúng Worker ID (INSTALL_STANDARD.md mục 6)
```

`install.sh` idempotent: chạy lại để sửa lệch cấu hình; giữ hub/id/roles
hiện có khi không truyền tham số; không đụng state/queue, state/results,
desired_state. `doctor.sh` in PASS/FAIL từng mục, exit 0 chỉ khi không
có FAIL.

## Ghi chú nền tảng Muse (đã kiểm chứng)

- Token MCP nằm trong secret store (kết nối `custom.muse-hub`), không đọc
  từ `worker.env`. Mỗi lần gọi MCP, `hub_mcp_client.py` lấy surrogate mới
  từ authd; lớp egress thay bằng token thật khi gửi tới host đã đăng ký.
- Hub sau Cloudflare chặn User-Agent Python-urllib (Error 1010): gọi MCP
  phải dùng httpx. Không có Bearer thì Hub trả 401 "MCP API key required".
- `status.json` ghi qua khóa + file tạm + `os.replace` (v3.1) để presence
  thread và main loop không ghi rách nhau.
- VM bị nền tảng thay định kỳ (~2 giờ/lần): worker chết theo VM, hook
  quét 5s tự gọi `supervisor.sh` khởi động lại, không cần cron agent.
  systemd user bus không kết nối được trên VM này — không dùng systemd.
- Presence 30s ghim trong code; Hub coi worker offline sau 120s không
  presence. Lease task 300s, heartbeat 60s, polling nhận task 5s.
