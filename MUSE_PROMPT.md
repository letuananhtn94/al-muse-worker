# Prompt triển khai Muse Worker

Hãy thực hiện trực tiếp trên Linux VM của bạn, trong phạm vi quyền được cấp.

Repo: https://github.com/letuananhtn94/al-muse-worker (main).
Đọc README.md, MUSE_SETUP.md và muse_worker.py trước khi triển khai.

## 1. Tạo workspace quản trị riêng
Tạo workspace Muse Worker có màn hình cấu hình trực quan, sử dụng cơ chế workspace/app chính thức của nền tảng Muse nếu có. Nếu không có, tạo web UI nhẹ chạy localhost, chỉ mở qua cơ chế truy cập được nền tảng cho phép. Không công khai cổng quản trị. Giao diện tiếng Việt, responsive, dark mode.

Màn hình cấu hình gồm:
- Hub URL mặc định https://hub.example.com; không cần API Auth.
- Worker ID riêng cho mỗi instance; roles (lead, general, coder, researcher, tester, devops, designer), lease mặc định 300 giây, heartbeat 60 giây, polling interval.
- Nút Lưu cấu hình, Kiểm tra kết nối, Start, Stop, Restart; trạng thái thực tế của service, thời điểm kết nối cuối, task đang chạy, log gần nhất (ẩn bí mật).
- Hiển thị trạng thái auto-start khi reboot và khả năng phục hồi khi thay VM; không hiển thị thành công nếu chưa kiểm chứng.
- Lưu cấu hình bền vững, kiểm tra dữ liệu đầu vào, không ghi đè cấu hình cũ khi bootstrap. Các thao tác quản trị chỉ dành cho chủ workspace được phép; không cung cấp terminal tùy ý qua UI.

## 2. Worker thực tế
Cài Python venv và dependencies. Tích hợp adapter execute(task, lost_event, delegate) với runtime Muse được hỗ trợ, không dùng executor giả lập hoặc chạy prompt trực tiếp như shell. Bổ sung heartbeat, xử lý mất lease, retry an toàn, log và kiểm thử task vô hại. Không tự mở rộng quyền thực thi. Không báo complete khi chưa thực hiện xong.

## 3. Khởi động và phục hồi
Dùng systemd hoặc supervisor chính thức nếu được phép, chạy user thường, tự restart khi lỗi và tự start khi reboot. Stop do người dùng yêu cầu phải được tôn trọng. Không chạy trùng worker.
Đăng ký bootstrap bằng startup hook/cloud-init/template chính thức lưu bên ngoài VM để khôi phục workspace, cấu hình, adapter và service khi VM được thay mới. Chỉ dùng cơ chế nền tảng cho phép; không vượt giới hạn vòng đời VM. Nếu không có persistent startup hook, báo rõ không thể đảm bảo tự start khi thay VM và yêu cầu chủ hệ thống cấu hình. Credential repo private lấy từ secret store được cấp, không commit hoặc in ra log.

## 4. Nghiệm thu
Mở màn hình workspace cho chủ hệ thống, cung cấp đường dẫn truy cập thực tế. Kiểm tra lưu cấu hình, start/stop/restart, kết nối Hub, task thực tế, heartbeat, reboot và thay VM nếu được phép. Báo rõ phần nào chưa kiểm thử, vị trí cấu hình bền vững và cách truy cập workspace. Không chỉ trả lời lý thuyết.

## API Worker và Lead
Worker gửi presence mỗi 30 giây độc lập với task; Hub đánh dấu Offline sau 120 giây. Task heartbeat gia hạn lease riêng. Cấu hình role lead để bật callback delegate(role, prompt, target_worker_id=None). Callback tự gắn assigned_by bằng Worker ID và parent_job_id bằng task hiện tại. Target phải có role phù hợp. Lead theo dõi kết quả qua GET /api/tasks; không báo hoàn thành task cha trước khi tổng hợp kết quả nếu yêu cầu cần kết quả con. Tránh chờ task con do chính Lead phải thực hiện.
Adapter local được cấu hình qua MUSE_ADAPTER_MODULE, cung cấp execute(task, lost_event, delegate). Adapter phải thực thi thật, kiểm tra lost_event và dừng an toàn khi mất lease, không thực thi prompt như shell. delegate là None với worker thường. Không có adapter thì worker từ chối khởi động. ID/role tự khai báo, không phải cơ chế xác thực; chỉ sử dụng mạng tin cậy.

Gán task theo role hoặc Muse ID: task có `target_worker_id` thì chỉ đúng Worker đó được nhận (ưu tiên hơn role); task không có `target_worker_id` thì Worker nào có `role` đó đều nhận được. Hub lọc ở phía server khi claim; Worker kiểm tra lại sau khi claim và trả task về Hub (`/fail`, `retry: true`) nếu không khớp, không thực thi, không báo complete. Delegate không được giao cho chính mình; `target_worker_id` phải đúng định dạng ID hợp lệ.

Workspace phải có role lead, hiển thị task cha/con, người giao, Worker đích và trạng thái presence. Kiểm thử Lead giao task cho Worker khác và tổng hợp kết quả. Không ghi URL Hub thật vào repo public.
