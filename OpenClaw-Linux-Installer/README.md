# OpenClaw + Node.js — Linux Quick Installer

Script tự động chuẩn bị hệ thống, cài Node.js LTS và OpenClaw, cấu hình Gateway
Control UI, cài service chạy nền và kiểm tra kết quả. Thời gian được đo theo
mili-giây; dưới 1 giây hiển thị `ms`, từ 1 giây trở lên được làm tròn dạng
`x.xs` và ghi vào log tự động.

Script chỉ cài `openclaw@latest` theo phương thức npm. Installer chính thức luôn
được gọi với `--no-prompt --no-onboard`, nên không hiện màn hình lựa chọn và
không chạy onboarding. Script này tự cấu hình Gateway và cài Control UI service
sau bước cài CLI.

## Mục lục

- [Cài nhanh (lệnh gọn)](#cai-nhanh)
- [Hệ điều hành](#he-dieu-hanh)
  - [Ma trận tương thích Linux](#ma-tran-tuong-thich)
- [Chạy một lệnh](#chay-mot-lenh)
  - [Cấu hình Control UI](#cau-hinh-control-ui)
- [Kiểm tra lỗi cài đặt](#kiem-tra-loi)
- [Log và mã thoát](#log-va-ma-thoat)
- [Nguồn cài đặt](#nguon-cai-dat)
- [Gỡ cài đặt](#go-cai-dat)

<a id="cai-nhanh"></a>

## Cài nhanh (lệnh gọn)

Đặt biến `OC` một lần, sau đó lệnh cài chỉ còn một dòng ngắn:

```bash
OC=https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer

# Cài OpenClaw + Gateway Control UI
curl -fsSL --proto '=https' --tlsv1.2 "$OC/install-openclaw.sh" | bash

# Gỡ cài đặt (hỏi xác nhận bằng chữ UNINSTALL)
curl -fsSL --proto '=https' --tlsv1.2 "$OC/uninstall-openclaw.sh" | bash
```

Nếu hay dùng lại, thêm hàm sau vào `~/.bashrc` để gõ `oc install` hoặc
`oc uninstall`:

```bash
oc() {
  local repo=https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer
  local name url
  case "${1:-}" in
    install) name=install-openclaw.sh; shift ;;
    uninstall) name=uninstall-openclaw.sh; shift ;;
    *) printf 'Dùng: oc install\n     oc uninstall [--keep-data|--yes|--dry-run|--remove-node]\n' >&2; return 2 ;;
  esac
  url="$repo/$name"
  if (($#)); then
    curl -fsSL --proto '=https' --tlsv1.2 "$url" | bash -s -- "$@"
  else
    curl -fsSL --proto '=https' --tlsv1.2 "$url" | bash
  fi
}
```

Sau đó chỉ cần:

```bash
oc install              # cài OpenClaw + Control UI
oc uninstall --dry-run   # xem kế hoạch gỡ cài đặt
```

> Chạy bằng user sẽ dùng OpenClaw, **không thêm `sudo`**. Script tự gọi `sudo`
> khi cần cài package hệ thống.

<a id="he-dieu-hanh"></a>

## Hệ điều hành

Installer chính thức hỗ trợ Linux nói chung, nhưng không có nghĩa mọi Linux
image đều chạy được toàn bộ script này. Script gọi installer chính thức của
OpenClaw, đồng thời tự bootstrap `curl`, kiểm tra Node.js và cài Gateway bằng
systemd user service.

Script cũng có thể bootstrap `curl` bằng:

- `apt-get`
- `dnf` / `yum`
- `pacman`
- `apk`
- `zypper`

OpenClaw hiện hỗ trợ Node.js 24.16.0+ hoặc 26.1.0+; nên dùng ít nhất 24.22.1 hoặc 26.12.1 để có các bản vá bảo mật.

Script bắt buộc mức vá `24.22.1+` hoặc `26.12.1+`. Nếu phiên bản hiện tại thấp
hơn, script sẽ nâng cùng dòng LTS bằng NVM hoặc package manager hệ thống trước
khi cài OpenClaw.

<a id="ma-tran-tuong-thich"></a>

### Ma trận tương thích Linux — kiểm tra ngày 2026-12-07

Đây là đánh giá theo mã script và yêu cầu upstream, **không phải kết quả test
thật trên từng image**. Hiện repository mới có test thực tế trên Ubuntu; các
dòng `Có điều kiện` phải test lại trên image cụ thể trước khi dùng production.

| Linux image / phiên bản | Trạng thái với `install-openclaw.sh` | Điều kiện chính |
|---|---|---|
| Ubuntu 22.04 / 24.04 / 26.04 | Có thể dùng theo thiết kế; chỉ Ubuntu image hiện tại đã được test | `apt`, x64/ARM64, Node đạt chuẩn, systemd user |
| Debian 12 / 13 | Có điều kiện, chưa test | `apt`, glibc, Node đạt chuẩn, systemd user |
| Fedora bản đang được hỗ trợ | Có điều kiện, chưa test | `dnf`, Node đạt chuẩn, systemd user |
| RHEL / Rocky / AlmaLinux 9 / 10 | Có điều kiện, chưa test | `dnf`/`yum`; có thể cần Node user-space vì SQLite của Node distro |
| Arch Linux và derivative rolling | Có điều kiện, chưa test | `pacman`, x64/ARM64, Node đạt chuẩn, systemd user |
| Raspberry Pi OS 64-bit Bookworm/Trixie | Có điều kiện, chưa test | ARM64 (`aarch64`), nên có ít nhất 1 GB RAM và swap |
| Alpine Linux 64-bit | Có điều kiện rủi ro cao, chưa test | musl, `apk`, Node phải vượt kiểm tra SQLite; nên dùng image Node Alpine chính thức |
| openSUSE / SLES | Không cam kết bởi script này | Có nhánh `zypper` để bootstrap package nhưng upstream Node bootstrap không được xác nhận |
| Linux 32-bit, ARMv6/ARMv7, ppc64el và kiến trúc khác | Không hỗ trợ | OpenClaw/Node không có đường cài Linux ARMv7 chính thức tương ứng |
| Container/distroless/WSL không có systemd user | Không phù hợp với script này | Bước `openclaw gateway install`/`start` cần service manager; dùng Docker hoặc chạy foreground riêng |

“Có điều kiện” không phải là bảo đảm tương thích. Package manager chỉ cho biết
script có thể cài một số dependency; nó không xác nhận glibc, SQLite, Node
binary, native dependency hoặc systemd của image. Với RPM distro, Node do distro
cung cấp có thể liên kết SQLite không an toàn; OpenClaw upstream có thể chuyển
sang Node user-space, nhưng wrapper này vẫn cần được kiểm thử trên image thật.

Không nên suy ra rằng một image có `apt`, `dnf`, `pacman`, `apk` hoặc `zypper`
là tự động được hỗ trợ. Các bản phát hành không nằm trong bảng, image tối giản,
image không có systemd, hoặc image dùng libc/kiến trúc khác cần cài thủ công
hoặc dùng image/container chính thức của OpenClaw.

Nguồn đối chiếu:

- [OpenClaw install requirements](https://docs.openclaw.ai/install)
- [Node.js compatibility](https://docs.openclaw.ai/install/node-compatibility)
- [OpenClaw Linux platform notes](https://docs.openclaw.ai/platforms/linux)

<a id="chay-mot-lenh"></a>

## Chạy một lệnh

Chạy bằng user sẽ sử dụng OpenClaw, **không thêm `sudo`**. Script sẽ tự gọi
`sudo` nếu cần cài package hệ thống.

```bash
OC=https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer
curl -fsSL --proto '=https' --tlsv1.2 "$OC/install-openclaw.sh" | bash
```

Hoặc dùng hàm `oc install` ở mục [Cài nhanh](#cai-nhanh) để chỉ gõ một lệnh.

Script không nhận tham số dòng lệnh; phần cài đặt dùng cấu hình cố định, riêng
Gateway có thể đổi bằng biến môi trường:

- OpenClaw `latest`.
- Cài bằng npm.
- Không hiện câu hỏi lựa chọn.
- Không chạy onboarding.
- Cài Gateway service bằng `openclaw gateway install`.
- Dùng lại Gateway password đã lưu; nếu chưa có thì tạo mật khẩu ngẫu nhiên.
- In URL Control UI, thông tin operator và password sau khi cài.
- Tự lưu log vào thư mục mặc định.

> OpenClaw Control UI không có tài khoản admin/password như Nextcloud. Nó dùng
> Gateway token hoặc password; dòng `Tài khoản` trong kết quả chỉ giải thích
> rằng đây là quyền Gateway operator, không phải username để đăng nhập.

<a id="cau-hinh-control-ui"></a>

### Cấu hình Control UI

Mặc định script dùng:

- Port Gateway: `18789`.
- Bind: `lan` để có thể truy cập bằng IP máy chủ.
- Auth: password ngẫu nhiên 48 ký tự hex.

Có thể thay đổi trước khi chạy:

```bash
export OC=https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer
export OPENCLAW_GATEWAY_PORT=29443
export OPENCLAW_PUBLIC_HOST=cloud.example.com
export OPENCLAW_GATEWAY_BIND=lan
curl -fsSL --proto '=https' --tlsv1.2 "$OC/install-openclaw.sh" | bash
```

Hoặc dùng bind an toàn chỉ trên localhost:

```bash
export OPENCLAW_GATEWAY_BIND=loopback
curl -fsSL --proto '=https' --tlsv1.2 "$OC/install-openclaw.sh" | bash
```

Khi dùng `loopback`, mở Control UI qua SSH tunnel:

```bash
ssh -N -L 18789:127.0.0.1:18789 user@server
```

Sau đó mở `http://127.0.0.1:18789/` trên máy cá nhân và nhập Gateway password
được in trong tổng kết. Không mở port Gateway công khai nếu không cần; khi dùng
`lan`, chỉ cho phép port đã chọn từ mạng tin cậy bằng firewall.

Script không tự mở firewall. Nếu thật sự cần truy cập từ máy khác và đã hiểu rủi
ro HTTP không mã hóa:

```bash
sudo ufw allow 18789/tcp
```

Khi chạy bằng `root`, Gateway service và file credentials thuộc tài khoản root.
Nên chạy installer bằng user thường sẽ dùng OpenClaw lâu dài.

<a id="kiem-tra-loi"></a>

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

Nếu chưa nhận diện được nguyên nhân, script yêu cầu xem 100 dòng cuối của log.

<a id="log-va-ma-thoat"></a>

## Log và mã thoát

- User thường: `~/.local/state/openclaw-installer/`
- Root: `/var/log/openclaw-installer/`
- Thành công: exit code `0`
- Lỗi tải/cài/xác minh: exit code khác `0`, giữ nguyên mã lỗi của lệnh gây lỗi

Cuối mỗi lần chạy, script luôn in:

- Trạng thái
- Phiên bản Node.js, npm và OpenClaw
- Link Control UI, Gateway operator và Gateway password
- Đường dẫn file credentials Control UI (`~/.openclaw/control-ui-credentials.txt`, quyền `600`)
- Tổng thời gian (ms)
- Thời gian từng bước trong log (ms)
- Bước lỗi và lệnh lỗi (nếu có)
- Đường dẫn file log

<a id="nguon-cai-dat"></a>

## Nguồn cài đặt

Script tải installer qua HTTPS từ:

```text
https://openclaw.ai/install.sh
```

Installer được lưu tạm, ghi SHA-256 vào log để truy vết, sau đó bị xóa khi kết thúc.

<a id="go-cai-dat"></a>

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
OC=https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer
curl -fsSL --proto '=https' --tlsv1.2 "$OC/uninstall-openclaw.sh" | bash
```

Hoặc dùng hàm `oc uninstall` ở mục [Cài nhanh](#cai-nhanh).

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

# Chạy trực tiếp từ GitHub với cùng tùy chọn
curl -fsSL --proto '=https' --tlsv1.2 "$OC/uninstall-openclaw.sh" |
  bash -s -- --keep-data
```

Log gỡ cài đặt:

- User thường: `~/.local/state/openclaw-uninstaller/`
- Root: `/var/log/openclaw-uninstaller/`
