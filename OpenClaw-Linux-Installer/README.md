# OpenClaw + Node.js — Linux Quick Installer

Script tự động hóa các bước:

1. **B1:** Khởi tạo, đo thời gian và ghi toàn bộ output vào log.
2. **B2:** Cài Node.js LTS được OpenClaw hỗ trợ và cài OpenClaw bằng installer chính thức.
3. **B3:** Kiểm tra phiên bản, in kết quả; nếu lỗi sẽ hiện bước lỗi, mã thoát và đường dẫn log.

Mặc định script chỉ cài `openclaw@latest` theo phương thức npm và **không chạy
onboarding**. Vì vậy quá trình cài đặt không hiện màn hình chọn provider/model,
không yêu cầu xác nhận và không cài daemon.

Khi muốn tạo cấu hình và cài daemon ngay nhưng vẫn không phải trả lời wizard,
dùng `--auto-onboard`. Chế độ này tự chọn **Skip for now** ở phần model/provider
và dùng các giá trị mặc định:

```bash
openclaw onboard --non-interactive --accept-risk \
  --mode local \
  --agent-name main \
  --auth-choice skip \
  --gateway-bind loopback \
  --gateway-port 18789 \
  --install-daemon
```

Thiết lập tự động gồm agent `main`, Gateway local chỉ bind loopback, port
`18789`, daemon chạy bằng Node và npm làm package manager. Model/API key,
channel, skill, web search và UI được chọn **Skip for now** để cấu hình sau.

> `--auto-onboard` sử dụng `--accept-risk`, tương đương chọn **Yes** tại màn
> hình cảnh báo bảo mật. Lệnh cài mặc định không chạy onboarding nên không cần
> xác nhận này.

Để chọn provider/model sau:

```bash
openclaw onboard
```

Để chỉnh các phần cấu hình khác:

```bash
openclaw configure
```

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

# Tự chọn Skip for now, dùng giá trị mặc định và cài daemon
./install-openclaw.sh --auto-onboard

# Mở wizard onboarding để chọn thủ công
./install-openclaw.sh --interactive-onboard

# Chỉ cài OpenClaw, không onboarding (đây là mặc định)
./install-openclaw.sh --no-onboard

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
