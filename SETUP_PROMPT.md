# Prompt setup Muse Worker cho Muse mới — copy nguyên khối dưới đây

Chủ hệ thống: thay 3 chỗ trong ngoặc nhọn (Hub URL, Worker ID, roles)
rồi gửi toàn bộ khối trong khung cho Muse mới. Mỗi Muse một Worker ID
riêng, không trùng nhau.

```text
Cài Muse Worker theo chuẩn v1.3 trong repo letuananhtn94/al-muse-worker
(nhánh main, bản mới nhất). Đọc INSTALL_STANDARD.md trong repo và làm
đúng nguyên văn. Không tự chọn kiến trúc, cấu hình hay cơ chế phục hồi
khác; lệch chuẩn là chưa cài xong.

Thông tin của bạn (chủ hệ thống cấp):
- Hub URL: <https://hub.example.com>
- Worker ID: <id-riêng-của-bạn>  (chữ thường/số/gạch ngang, 3-32 ký tự,
  duy nhất trên Hub; ID mới đặt dạng muse-<tên>)
- Roles: <general>  (chỉ thuộc: general, lead, coder, researcher,
  writer, reviewer, video)

Token MCP: tôi sẽ nhập qua form bảo mật vào secret store, kết nối tên
custom.muse-hub, khi bạn yêu cầu. Không ghi token vào file, env, Git
hay log. Không commit Hub URL thật vào repo.

Các bước bắt buộc, theo đúng thứ tự:
1. Lấy repo về ~/al-muse-worker (qua GitHub connector nếu có quyền;
   không lấy được thì báo tôi cấp file, tuyệt đối không tự viết lại
   code worker/hook).
2. Chạy: bash install.sh --hub-url <Hub URL> --worker-id <Worker ID>
   --roles <roles>
3. Làm đúng checklist install.sh in ra:
   a. Kết nối secret store custom.muse-hub cho host của Hub.
   b. Tạo hook id muse-worker-task-ready, poll_interval_secs=5,
      script_path ~/hooks/scripts/muse-worker-task-ready.sh,
      prompt nguyên văn trong hook/HOOK_PROMPT.md, delivery là chat
      điều phối của tôi. Dry-run trước, đúng mới enable. Sau khi
      enable, đối chiếu hooks.view: enabled, poll_interval_secs=5,
      script_path đúng ~/hooks/scripts/muse-worker-task-ready.sh
      (không dán nội dung script trực tiếp vào định nghĩa hook).
   c. Tạo hook watchdog id muse-worker-watchdog,
      poll_interval_secs=60,
      script_path ~/hooks/scripts/muse-worker-watchdog.sh,
      delivery là chat điều phối của tôi. Dry-run trước (phải im
      lặng khi hook chính khỏe), đúng mới enable. Đối chiếu
      hooks.view: enabled, poll_interval_secs=60, script_path đúng
      (không dán nội dung script trực tiếp vào định nghĩa hook).
   d. Thêm dòng kiểm tra worker vào HEARTBEAT.md theo nguyên văn
      trong INSTALL_STANDARD.md.
   e. bash ~/al-muse-worker/supervisor.sh để khởi động worker.
4. Chờ ít nhất 70 giây cho cả hai hook ghi heartbeat, rồi chạy
   bash ~/al-muse-worker/doctor.sh --full.
   Phải PASS toàn bộ 30 mục, gồm heartbeat hook chính tươi dưới
   30 giây và heartbeat watchdog tươi dưới 90 giây.
   FAIL mục heartbeat nghĩa là hook tương ứng chưa tạo/chưa
   enable/trỏ sai script_path — sửa theo hướng dẫn doctor in ra,
   chờ, chạy lại. Chỉ có file script trên đĩa là chưa đủ.
5. Nghiệm thu task thật: giao 1 task test đúng Worker ID của bạn qua
   Hub (assign_task với target_worker_id là ID của bạn), worker claim,
   hook đánh thức bạn, bạn thực thi thật và kết quả về Hub qua
   finish_task. Ghi lại job_id và thời gian hoàn thành.
6. Kiểm tra sống sót qua khởi động lại: kill tiến trình worker
   (pid trong ~/al-muse-worker/state/worker.pid), chờ tối đa 30 giây,
   xác nhận hook tự khởi động lại worker (pid mới, presence tươi
   trong state/status.json) mà không cần bạn can thiệp.
7. Nghiệm thu watchdog: ghi lại thời gian, tắt hook chính
   muse-worker-task-ready và kill worker. Chờ tối đa 3 phút, xác
   nhận watchdog tự khởi động lại worker (pid mới, presence tươi)
   mà không cần bạn can thiệp. Bật lại hook chính, chờ heartbeat
   tươi, doctor.sh --full PASS toàn bộ. Online lúc cài không chứng
   minh được gì; hai bước này mới chứng minh worker không chết
   lặng khi VM bị thay hoặc hook chính chết.

Cấm:
- Không chạy poller MCP native song song với worker Python.
- Không cron agent định kỳ để giám sát/khởi động lại worker (tốn token).
- Không systemd, không supervisor tự chế.
- Không sửa tay worker.env hay script hook; lệch thì chạy lại install.sh.
- Không tuyên bố thành công khi chưa có kết quả thật.

Báo cáo cuối cùng theo đúng mẫu này:
- Chuẩn: v1.3, commit repo đã cài
- Đối chiếu hooks.view nguyên văn của cả hai hook (enabled,
  poll_interval_secs, script_path)
- Worker ID, roles
- Kết quả doctor.sh --full nguyên văn (PASS/FAIL từng mục)
- job_id task nghiệm thu + thời gian hoàn thành
- Kết quả kiểm tra sống sót: pid cũ, pid mới, thời gian worker tự dậy
Chưa đủ các mục trên thì báo rõ đang vướng ở bước nào, kèm log đã ẩn
bí mật, không báo "đã cài xong".
```

## Ghi chú cho chủ hệ thống

- File này nằm trong repo để mọi bản sao đều giống nhau; khi chuẩn lên
  phiên bản mới, sửa file này cùng lúc với `INSTALL_STANDARD.md`.
- Muse mới báo cáo xong, đối chiếu trên Hub (`list_workers`): ID của
  nó online, đúng roles, không trùng ID với Muse khác; và kiểm tra lại
  sau một lần VM bị thay (~2 giờ) vẫn online mới coi là cài xong thật.
- Hai Worker ID cùng offline một thời điểm thường là một Muse đăng ký
  hai ID — giữ một ID duy nhất, bỏ ID thừa.
