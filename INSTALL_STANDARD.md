# Chuẩn cài đặt Muse Worker — v1.3

Mọi Muse cài worker theo đúng tài liệu này, nguyên văn. Không tự chọn
kiến trúc, cấu hình hay cơ chế phục hồi khác. Lệch chuẩn = chưa cài xong.
Chủ hệ thống cấp 3 thứ: Hub URL, Worker ID (duy nhất trên Hub), roles.
Token MCP chủ hệ thống nhập qua form bảo mật vào secret store.

## 1. Kiến trúc duy nhất

```
Hub (MCP Streamable HTTP, /mcp)
  ^  poll 5s / presence 30s / heartbeat 60s        (process Python, 0 token)
Worker Python: ~/al-muse-worker/muse_worker.py
  |  claim task -> state/queue/<job_id>.json
Hook muse-worker-task-ready: quét queue mỗi 5s     (script bash, 0 token khi im lặng)
  |  có task mới / worker chết không tự dậy được -> wake
Muse (agent): thực thi task thật -> state/results/<job_id>.result.json
  |  worker báo finish_task lên Hub
```

Cấm biến thể:
- Không chạy poller MCP native song song với worker Python cùng Worker ID.
- Không dùng cron agent định kỳ để giám sát/khởi động lại worker (tốn token);
  hook lo việc đó. Cron duy nhất được phép là space-action đồng bộ trạng thái
  lên Space quản trị nếu có (không chạy agent).
- Không systemd, không supervisor tự chế: phục hồi bằng hook gọi
  `supervisor.sh` (idempotent, tôn trọng desired_state).
- Không sửa tay `worker.env` hay script hook; lệch thì chạy lại `install.sh`.

## 2. Hợp đồng cấu hình (ghim cứng)

`~/al-muse-worker/worker.env`, mode 600, đúng 7 khóa:

| Khóa | Giá trị |
|---|---|
| `MUSE_HUB_URL` | HTTPS origin do chủ hệ thống cấp, không kèm `/mcp` |
| `MUSE_WORKER_ID` | Duy nhất trên Hub; chữ thường/số/gạch ngang, 3–32 ký tự; ID mới đặt `muse-<tên>` |
| `MUSE_ROLES` | Chỉ thuộc: `general,lead,coder,researcher,writer,reviewer,video` |
| `MUSE_LEASE_SECONDS` | `300` |
| `MUSE_HEARTBEAT_SECONDS` | `60` |
| `MUSE_POLLING_SECONDS` | `5` |
| `MUSE_ADAPTER_MODULE` | `muse_adapter` |

Presence 30s ghim trong code. Token MCP **chỉ** nằm trong secret store,
kết nối tên `custom.muse-hub`; không bao giờ ghi token vào file, env,
Git hay log. Hub URL thật và token không commit vào repo (tài liệu dùng
`https://hub.example.com` làm mẫu).

## 3. Hook chuẩn

- id: `muse-worker-task-ready`, `poll_interval_secs: 5` (mức tối thiểu).
- script: `~/hooks/scripts/muse-worker-task-ready.sh` — bản chuẩn trong
  repo tại `hook/muse-worker-task-ready.sh`, cài bằng `install.sh`.
- prompt: nguyên văn `hook/HOOK_PROMPT.md`.
- delivery: chat điều phối của chủ hệ thống.
- Hành vi: quét `state/queue` mỗi 5s; worker chết mà desired=running thì
  tự chạy `supervisor.sh` (tối đa 1 lần/60s); worker còn sống nhưng
  presence cũ quá 180s thì `supervisor.sh restart` (Hub coi offline sau
  120s, kiểm tra pid thôi không thấy lỗi này); chỉ wake agent khi thất bại
  ≥3 lần liên tiếp (tối đa 1 wake/30 phút); ghi nhớ task đã xong để file
  kết quả bị dọn mất cũng không làm lại việc cũ; chỉ wake khi có task mới thật.
- Tạo/cập nhật hook xong phải dry-run trước, đúng mới enable. Sau khi
  enable, đối chiếu `hooks.view`: enabled, `poll_interval_secs=5`,
  `script_path` đúng `~/hooks/scripts/muse-worker-task-ready.sh`
  (không dán nội dung script trực tiếp vào định nghĩa hook, để cập nhật
  file là hook chạy bản mới). Báo cáo cài đặt phải kèm kết quả đối chiếu này.
- Mỗi lượt poll thật, script hook ghi heartbeat vào
  `~/hooks/state/muse-worker-hook-heartbeat` (dry-run không ghi).
  Đây là bằng chứng hook đã tạo + đã enable + trỏ đúng script;
  doctor bắt buộc heartbeat tươi dưới 30s mới PASS (mục 5).

### Hook watchdog (lớp dự phòng, v1.3)

- id: `muse-worker-watchdog`, `poll_interval_secs: 60`, script chuẩn
  `hook/muse-worker-watchdog.sh` cài vào
  `~/hooks/scripts/muse-worker-watchdog.sh`, delivery chat điều phối.
- Heartbeat hook chính tươi ≤120s: watchdog im lặng. Cũ >120s:
  watchdog tự restart worker (chết → `supervisor.sh`; presence cũ
  >180s → `supervisor.sh restart`), backoff 1 lần/60s, chỉ wake agent
  khi restart hỏng ≥3 lần (tối đa 1 wake/30 phút) hoặc hook chính chết
  mà worker vẫn ổn. `desired != running`: im lặng tuyệt đối.
- Mỗi lượt poll thật ghi `~/hooks/state/muse-worker-watchdog-heartbeat`
  (dry-run không ghi). Tạo xong dry-run, đúng mới enable, đối chiếu
  `hooks.view`: enabled, poll 60, `script_path` đúng, không dán script
  trực tiếp vào định nghĩa.
- Dòng kiểm tra worker trong `HEARTBEAT.md` (nhịp agent 30 phút):
  "Muse Worker: kiểm tra hook chính muse-worker-task-ready còn
  enabled/poll 5s và heartbeat tươi (<120s), worker sống và presence
  tươi trong ~/al-muse-worker/state/status.json. Bình thường thì im
  lặng. Hỏng thì sửa (enable lại hook, chạy supervisor.sh), xác minh
  thật rồi báo chủ hệ thống."
- Nghiệm thu watchdog: tắt hook chính + kill worker, watchdog tự
  khởi động lại worker trong tối đa ~3 phút; bật lại hook chính,
  doctor PASS toàn bộ. Báo cáo kèm mốc thời gian.
- Giới hạn: cả hai hook cùng không được khôi phục sau thay VM thì chỉ
  còn heartbeat agent 30 phút; không cơ chế trong máy nào giữ online
  100% qua thay VM. Watchdog không tự enable lại hook chính được.

## 4. Cài đặt (một lệnh + checklist)

```bash
bash install.sh --hub-url https://hub.example.com --worker-id muse-ten --roles general
```

`install.sh` idempotent: chạy lại để sửa lệch cấu hình, không đụng
`state/queue`, `state/results`, không ghi đè `desired_state.txt`.
Sau đó Muse làm đúng checklist script in ra: kết nối secret store
`custom.muse-hub`, tạo hook chuẩn (mục 3), `bash supervisor.sh`,
`bash doctor.sh --full`, nghiệm thu (mục 6).

## 5. Kiểm tra (một lệnh)

```bash
bash doctor.sh          # local
bash doctor.sh --full   # thêm --check-hub gọi MCP thật
```

In PASS/FAIL từng mục; exit 0 chỉ khi không có FAIL. Mục heartbeat hook
tươi dưới 30s là điều kiện PASS bắt buộc: chỉ có file script trên đĩa
là chưa đủ, hook chưa tạo/chưa enable/trỏ sai đường dẫn đều FAIL.
Sau khi enable cả hai hook, chờ ít nhất 70 giây rồi mới chạy doctor.
Doctor còn bắt buộc heartbeat watchdog tươi dưới 90 giây và script
watchdog khớp bản chuẩn (tổng 30 mục).
Muse báo nguyên văn kết quả, kèm đối chiếu `hooks.list`
`poll_interval_secs=5`.

## 6. Nghiệm thu bắt buộc (giống nhau cho mọi Muse)

1. `doctor.sh --full` PASS toàn bộ.
2. `list_workers` trên Hub thấy Worker ID của mình online, đúng roles,
   không trùng ID với Muse khác.
3. Giao 1 task test đúng Worker ID của mình qua Hub: worker claim,
   hook đánh thức agent, agent thực thi thật, kết quả về Hub qua
   `finish_task`. Ghi lại job_id và thời gian hoàn thành.
4. Báo cáo theo mẫu: chuẩn v1.3, Worker ID, roles, kết quả doctor,
   đối chiếu hooks.view,
   job_id task test, thời gian. Chưa qua đủ 4 mục thì không được báo
   "đã cài xong".

## 7. Phiên bản và nâng cấp

Chuẩn này là v1.3, worker v3.1. (v1.1 thêm heartbeat hook + mục doctor
bắt buộc heartbeat tươi. v1.2: hook khởi động lại cả khi presence cũ
quá 180s dù tiến trình còn sống, và bắt buộc đối chiếu hooks.view.
v1.3: thêm hook watchdog 60 giây + dòng HEARTBEAT.md, doctor 30 mục,
nghiệm thu tắt hook chính thật — sau khi watchdog test thật trên máy
lead 2026-12-17: tắt hook chính + kill worker, tự dậy trong ~3 phút.) Mọi Muse cài cùng một bản repo đã ghim
(tag/commit do chủ hệ thống chỉ định), không tự lấy bản mới hơn.
Nâng cấp: lấy đúng bản mới, chạy lại `install.sh` (giữ hub/id/roles),
`doctor.sh --full`, nghiệm thu lại mục 6. Không tự sửa code worker/hook
tại chỗ; lỗi thì báo chủ hệ thống kèm log đã ẩn bí mật.
