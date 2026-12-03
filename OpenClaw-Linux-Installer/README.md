# OpenClaw + Node.js — Linux Quick Installer

Script tự động chuẩn bị hệ thống, cài Node.js LTS và OpenClaw, sau đó kiểm tra
kết quả. Thời gian của từng bước được đo và ghi vào log tự động.

Script chỉ cài `openclaw@latest` theo phương thức npm. Installer chính thức luôn
được gọi với `--no-prompt --no-onboard`, nên không hiện màn hình lựa chọn,
không chạy onboarding và không cài Gateway daemon.

## Hệ điều hành

Installer chính thức hỗ trợ Debian, Ubuntu, Fedora, Arch, Raspberry Pi OS và các bản Linux tương thích. Script cũng có thể bootstrap `curl` bằng:

- `apt-get`
- `dnf` / `yum`
- `pacman`
- `apk`
- `zypper`

OpenClaw hiện hỗ trợ Node.js 24.16.0+ hoặc 26.1.0+; nên dùng ít nhất 24.22.1 hoặc 26.12.1 để có các bản vá bảo mật.

Script bắt buộc mức vá `24.22.1+` hoặc `26.12.1+`. Nếu phiên bản hiện tại thấp
hơn, script sẽ nâng cùng dòng LTS bằng NVM hoặc package manager hệ thống trước
khi cài OpenClaw.

## Chạy

Nên chạy bằng user sẽ sử dụng OpenClaw, **không chạy toàn bộ script bằng `sudo`**. Script sẽ tự gọi `sudo` nếu cần cài package hệ thống.

```bash
chmod +x install-openclaw.sh
./install-openclaw.sh
```

Hoặc chạy trực tiếp phiên bản mới nhất từ GitHub:

```bash
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer/install-openclaw.sh | bash
```

## Tùy chọn

```bash
# Xem trước, không thay đổi hệ thống
./install-openclaw.sh --dry-run

# Cài một phiên bản cụ thể
./install-openclaw.sh --version 2026.12.1

# Chỉ định nơi lưu log
./install-openclaw.sh --log-dir /path/to/logs

# Log chi tiết
./install-openclaw.sh --verbose
```

Có thể cấu hình bằng biến môi trường:

```bash
OPENCLAW_VERSION=latest \
OPENCLAW_LOG_DIR="$HOME/logs/openclaw" \
./install-openclaw.sh
```

Ngưỡng kiểm tra tài nguyên có thể thay đổi khi cần:

```bash
OPENCLAW_MIN_FREE_MB=1024 \
OPENCLAW_WARN_MEMORY_MB=1024 \
./install-openclaw.sh
```

## Kiểm tra lỗi cài đặt

Trước khi tải gói, script kiểm tra:

- `HOME`, thư mục state và thư mục tạm có tồn tại và ghi được.
- Kiến trúc CPU; Linux ARM 32-bit bị từ chối, x64 và ARM64 được hỗ trợ.
- Dung lượng trống tại `HOME` và `TMPDIR` (mặc định yêu cầu ít nhất `768 MB`).
- RAM khả dụng cộng swap (cảnh báo nếu thấp hơn `768 MB`).
- Quyền ghi npm global prefix.
- Linux musl/Alpine để cảnh báo về kiểm tra Node.js/SQLite bổ sung.

Khi cài thất bại, script đọc log và in cách xử lý phù hợp cho các nhóm lỗi:

- Quyền truy cập npm/state (`EACCES`, `EPERM`).
- Hết dung lượng (`ENOSPC`) hoặc thiếu RAM/OOM.
- DNS, mất kết nối, timeout, proxy, TLS và chứng chỉ.
- Phiên bản không tồn tại (`ETARGET`, `E404`) hoặc checksum (`EINTEGRITY`).
- Package manager đang bị khóa.
- Thiếu build tool cho native dependency.
- `openclaw` chưa có trong `PATH`.
- Node.js liên kết phiên bản SQLite không tương thích.

Nếu chưa nhận diện được nguyên nhân, script yêu cầu xem log và chạy lại với
`--verbose`.

## Log và mã thoát

- User thường: `~/.local/state/openclaw-installer/`
- Root: `/var/log/openclaw-installer/`
- Thành công: exit code `0`
- Lỗi tham số: exit code `2`
- Lỗi tải/cài/xác minh: exit code khác `0`, giữ nguyên mã lỗi của lệnh gây lỗi

Cuối mỗi lần chạy, script luôn in:

- Trạng thái
- Phiên bản Node.js, npm và OpenClaw
- Tổng thời gian
- Thời gian từng bước trong log
- Bước lỗi và lệnh lỗi (nếu có)
- Đường dẫn file log

## Nguồn cài đặt

Script tải installer qua HTTPS từ:

```text
https://openclaw.ai/install.sh
```

Installer được lưu tạm, ghi SHA-256 vào log để truy vết, sau đó bị xóa khi kết thúc.

## Gỡ cài đặt

Script `uninstall-openclaw.sh` mặc định:

1. Chạy `openclaw doctor --fix`.
2. Gỡ Gateway service.
3. Xóa state, cấu hình và workspace.
4. Gỡ OpenClaw CLI bằng npm.
5. Giữ lại Node.js để tránh ảnh hưởng ứng dụng khác.

Chạy từ thư mục repository:

```bash
chmod +x uninstall-openclaw.sh
./uninstall-openclaw.sh
```

Hoặc chạy trực tiếp từ GitHub:

```bash
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer/uninstall-openclaw.sh | bash
```

Script yêu cầu nhập chính xác `UNINSTALL` trước khi xóa. Các chế độ khác:

```bash
# Chỉ xem kế hoạch, không xóa
./uninstall-openclaw.sh --dry-run

# Gỡ service và CLI nhưng giữ state/workspace
./uninstall-openclaw.sh --keep-data

# Không hỏi xác nhận
./uninstall-openclaw.sh --yes

# Gỡ cả Node.js (có thể ảnh hưởng ứng dụng khác)
./uninstall-openclaw.sh --remove-node
```

Log gỡ cài đặt:

- User thường: `~/.local/state/openclaw-uninstaller/`
- Root: `/var/log/openclaw-uninstaller/`
