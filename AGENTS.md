# Quy tắc làm việc trong repository

## Phạm vi chỉnh sửa

- Chỉ chỉnh sửa `OpenClaw-Linux-Installer/` và `Nextcloud-Linux-Installer/`
  khi người dùng yêu cầu.
- **Không chỉnh sửa `HocVPS-Linux-Installer/`** (script và README). Coi thư mục
  này là vendored/off-limits, trừ khi người dùng yêu cầu rõ ràng.
- Nếu một yêu cầu buộc phải thay đổi HocVPS, dừng lại và hỏi trước.

## Bảo mật

- Không commit mật khẩu, access key, secret key, file credentials hoặc log
  runtime.
- Chỉ ghi thông tin đăng nhập vào `~/nextcloud-credentials.txt` với quyền `600`.
- Các mẫu `*.log`, `nextcloud-credentials.txt`, `.env` đã nằm trong `.gitignore`.

## Quy ước script

- Giữ installer chạy một lệnh, không hỏi tương tác trừ khi được yêu cầu.
- Log ra màn hình và file; đo thời gian theo mili-giây.
- Thời gian hiển thị: dưới `1s` dùng `ms`, từ `1s` trở lên làm tròn dạng `x.xs`.
- Khi cài xong, in admin và mật khẩu (nếu vừa tạo) trong phần tổng kết.

## Kiểm tra trước khi commit

- Chạy `bash -n` và `shellcheck` cho mọi script Bash đã sửa.
- Thử luồng mocked nếu có thể; không chạy installer thật trên máy local.
- Chạy `git diff --check` trước khi commit.
