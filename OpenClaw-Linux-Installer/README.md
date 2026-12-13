# OpenClaw + Node.js — Linux Quick Installer

Script tự động chuẩn bị hệ thống, cài Node.js LTS và OpenClaw, cấu hình Gateway
Control UI, cài service chạy nền và kiểm tra kết quả. Thời gian được đo theo
mili-giây; dưới 1 giây hiển thị `ms`, từ 1 giây trở lên được làm tròn dạng
`x.xs` và ghi vào log tự động.

Script chỉ cài `openclaw@latest` theo phương thức npm. Installer chính thức luôn
được gọi với `--no-prompt --no-onboard`, nên không hiện màn hình lựa chọn và
không chạy onboarding. Script này tự cấu hình Gateway và cài Control UI service
sau bước cài CLI.

# Mục lục

## Cài đặt

- [Sơ đồ quy trình cài đặt](#so-do-quy-trinh)
- [Hệ điều hành](#he-dieu-hanh)
- [Chạy một lệnh](#chay-mot-lenh)
- [Nguồn cài đặt](#nguon-cai-dat)

## Cấu hình

- [Cấu hình Control UI](#cau-hinh-control-ui)
- [Kiểm tra lỗi cài đặt](#kiem-tra-loi)
- [Log và mã thoát](#log-va-ma-thoat)

## Gỡ cài đặt

- [Gỡ cài đặt](#go-cai-dat)

<a id="so-do-quy-trinh"></a>

## Sơ đồ quy trình cài đặt

```mermaid
flowchart LR
    A["1. Kiểm tra môi trường"] --> B["2. curl + Node.js<br/>tải install.sh ở nền"]
    B --> C["3. Cài OpenClaw<br/>npm trực tiếp, fallback install.sh"]
    C --> D["4. Cấu hình Gateway<br/>port, secret, allowedOrigins"]
    D --> E["5. Service + firewall<br/>chạy song song, systemctl --user"]
    E --> F["6. Xác minh + tổng kết<br/>Control UI, URL, mật khẩu"]
```

Mỗi mục là một nhóm `run_step` trong `main()`; bước nào lỗi thì script dừng, in
`Bước lỗi`, gợi ý khắc phục và 20 dòng log cuối. Khối `Chi tiết` trong tổng kết
ghi thời gian từng bước, gồm cả thời gian npm tải/cài, cài Gateway service và
chờ Control UI.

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

Script bắt buộc mức vá `24.22.1+` hoặc `26.12.1+`:

- Node đúng dòng 24/26 nhưng thiếu bản vá: script nâng cùng dòng bằng NVM
  hoặc package manager.
- Node ngoài dòng 24/26 (Ubuntu 26.04, Debian 13, CentOS Stream 9, AlmaLinux 10
  mặc định cài Node 18–22): script để installer chính thức của OpenClaw cài
  Node 24 LTS từ NodeSource, sau đó kiểm tra lại và báo lỗi rõ nếu vẫn chưa đạt.

<a id="chay-mot-lenh"></a>

## Chạy một lệnh

Chạy bằng user sẽ sử dụng OpenClaw, **không thêm `sudo`**. Script sẽ tự gọi
`sudo` nếu cần cài package hệ thống.

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer/install-openclaw.sh | bash
```

Script không nhận tham số dòng lệnh; phần cài đặt dùng cấu hình cố định, riêng
Gateway có thể đổi bằng biến môi trường:

- OpenClaw `latest`.
- Cài bằng npm.
- Không hiện câu hỏi lựa chọn.
- Không chạy onboarding.
- Cài Gateway service bằng `openclaw gateway install`.
- Ghi cấu hình Gateway thẳng vào `~/.openclaw/openclaw.json` rồi
  `openclaw config validate` (thay cho 7 lệnh CLI, nhanh hơn ~30 giây).
- Khởi động Gateway bằng `systemctl --user` và chờ Control UI phản hồi, không
  chặn thêm thời gian chờ bên trong `openclaw gateway start`.
- Chạy lại trên máy đã có OpenClaw: tự dừng Gateway cũ và chạy `openclaw doctor --fix`
  trước khi cập nhật, vì doctor không đọc được SQLite khi Gateway còn giữ database.
- Dùng lại Gateway password đã lưu; nếu chưa có thì tạo mật khẩu ngẫu nhiên.
- In URL Control UI, thông tin operator và password sau khi cài.
- Tự lưu log vào thư mục mặc định.
- Tối ưu tốc độ: tải `install.sh` và hỏi bản npm ở nền, cài thẳng bằng npm khi
  Node đã đạt chuẩn, mở firewall song song với khởi động Gateway.

Biến môi trường hữu ích:

- `OPENCLAW_DIRECT_NPM=0` — luôn dùng installer chính thức thay vì `npm install`.
- `OPENCLAW_UPSTREAM_VERIFY=1` — bật lại `--verify` của installer chính thức.
- `OPENCLAW_SKIP_IF_CURRENT=1` — chạy lại trên máy đã đúng bản: bỏ npm install,
  dùng lại systemd unit và chỉ restart Gateway.
- `OPENCLAW_GATEWAY_PORT`, `OPENCLAW_GATEWAY_BIND`, `OPENCLAW_PUBLIC_HOST`,
  `OPENCLAW_ALLOWED_ORIGINS`, `OPENCLAW_OPEN_FIREWALL` — cấu hình Gateway.

> OpenClaw Control UI không có tài khoản admin/password như Nextcloud. Nó dùng
> Gateway token hoặc password; dòng `Tài khoản` trong kết quả chỉ giải thích
> rằng đây là quyền Gateway operator, không phải username để đăng nhập.

<a id="cau-hinh-control-ui"></a>

### Cấu hình Control UI

Mặc định script dùng:

- Port Gateway: `18789`.
- Bind: `lan` để có thể truy cập bằng IP máy chủ.
- Auth: password ngẫu nhiên 48 ký tự hex.
- Firewall: tự mở `TCP/<port>` trên UFW hoặc firewalld (tắt bằng
  `OPENCLAW_OPEN_FIREWALL=0`).

Có thể thay đổi trước khi chạy:

```bash
export OPENCLAW_GATEWAY_PORT=29443
export OPENCLAW_PUBLIC_HOST=cloud.example.com
export OPENCLAW_GATEWAY_BIND=lan
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer/install-openclaw.sh | bash
```

Hoặc dùng bind an toàn chỉ trên localhost:

```bash
export OPENCLAW_GATEWAY_BIND=loopback
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer/install-openclaw.sh | bash
```

Khi dùng `loopback`, mở Control UI qua SSH tunnel:

```bash
ssh -N -L 18789:127.0.0.1:18789 user@server
```

Sau đó mở `http://127.0.0.1:18789/` trên máy cá nhân và nhập Gateway password
được in trong tổng kết. Không mở port Gateway công khai nếu không cần; khi dùng
`lan`, chỉ cho phép port đã chọn từ mạng tin cậy.

Với `lan`, script tự thêm origin thật của Control UI
(`http://<ip-lan>:<port>`) vào `gateway.controlUi.allowedOrigins`, nên không còn
lỗi **“Nguồn gốc trình duyệt không được phép”** khi mở bằng IP máy chủ. Nếu dùng
thêm domain/reverse proxy, khai báo trước khi chạy:

```bash
export OPENCLAW_ALLOWED_ORIGINS="https://ui.example.com,https://claw.example.com"
```

Mỗi origin phải đầy đủ scheme + host + port (nếu khác 80/443), không có dấu `/`
ở cuối. Script giữ nguyên các origin bạn đã thêm tay trong `openclaw.json`.

Lần đầu mở Control UI từ máy khác, OpenClaw yêu cầu ghép nối thiết bị. Nếu trình
duyệt báo `pairing required` (hoặc `disconnected (1008)`), duyệt trên máy chủ:

```bash
openclaw devices list
openclaw devices approve --latest
```

Với phiên bản cũ chỉ chấp nhận HTTP LAN khi tắt kiểm tra device identity, có thể
bật chế độ tương thích (không khuyến nghị, chỉ dùng trong LAN tin cậy):

```bash
export OPENCLAW_ALLOW_INSECURE_UI=1
```

Cách an toàn nhất vẫn là HTTPS: Tailscale Serve (`openclaw gateway --tailscale serve`)
hoặc reverse proxy có TLS, rồi khai báo origin `https://...` tương ứng.

Với `lan`, script tự mở firewall (UFW hoặc firewalld) và kiểm tra lại bằng cách
gọi Control UI qua chính IP LAN. Nếu vẫn không truy cập được, log ghi
`WARN ... nhiều khả năng firewall ngoài đang chặn TCP/<port>` — thường là security
group của nhà cung cấp hoặc firewall ngoài chặn port. Muốn tự mở tay hoặc quản lý
riêng:

```bash
# Debian/Ubuntu
sudo ufw allow 18789/tcp

# CentOS Stream / AlmaLinux / Rocky
sudo firewall-cmd --permanent --add-port=18789/tcp && sudo firewall-cmd --reload
```

Tắt tự mở firewall:

```bash
export OPENCLAW_OPEN_FIREWALL=0
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer/install-openclaw.sh | bash
```

Control UI chạy HTTP không mã hóa; chỉ mở port trong LAN tin cậy hoặc đặt sau
reverse proxy HTTPS/Tailscale.

Khi chạy bằng `root`, Gateway service và file credentials thuộc tài khoản root.
Nên chạy installer bằng user thường sẽ dùng OpenClaw lâu dài.

Trước khi cài service, script đảm bảo systemd user manager và `XDG_RUNTIME_DIR`
(`/run/user/<uid>`) tồn tại, tự set `DBUS_SESSION_BUS_ADDRESS` khi thiếu, rồi bật
linger để Gateway chạy tiếp sau khi đóng SSH. Bước khởi động được thử lại 3 lần
(unit vừa ghi có thể cần một nhịp để systemd nhận); nếu cổng `18789` đã phản hồi
thì coi như thành công. Khi vẫn thất bại, log in thêm `openclaw gateway status`,
`systemctl --user status`, `journalctl --user` và danh sách unit để biết nguyên nhân.

<a id="kiem-tra-loi"></a>

## Kiểm tra lỗi cài đặt

Trước khi tải gói, script kiểm tra:

- `HOME`, thư mục state và thư mục tạm có tồn tại và ghi được.
- Kiến trúc CPU; Linux ARM 32-bit bị từ chối, x64 và ARM64 được hỗ trợ.
- Dung lượng trống tại `HOME` (tối thiểu `768 MB`); nếu `TMPDIR` nằm trên
  filesystem khác thì chỉ cần `256 MB`, tránh chặn nhầm khi `/tmp` là tmpfs nhỏ.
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
- Hệ điều hành + kiến trúc, Node.js, npm và phiên bản OpenClaw (kèm ghi chú `mới nhất`)
- Link Control UI, Gateway operator, Gateway password, file credentials, HTTP port
- Trạng thái firewall và kết quả kiểm tra Control UI qua IP LAN
- Hướng dẫn ghép nối thiết bị (LAN) hoặc SSH tunnel (loopback) và cảnh báo bảo mật
- Tổng thời gian (ms) và chi tiết thời gian từng bước
- Bước lỗi, lỗi, chẩn đoán và đường dẫn file log (nếu có)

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

1. Gỡ Gateway service.
2. Xóa state, cấu hình và workspace.
3. Gỡ OpenClaw CLI bằng npm.
4. Giữ lại Node.js để tránh ảnh hưởng ứng dụng khác.
5. Đóng cổng Gateway trên firewall (UFW/firewalld) — chỉ xoá rule
   `TCP/<port>` do installer mở, không tắt firewall.

Trước khi gỡ, script dừng Gateway cũ và đảm bảo `XDG_RUNTIME_DIR`/user bus để
`openclaw uninstall` không bị kẹt vì service còn giữ database. Nếu CLI vẫn từ chối
(`gateway service teardown failed`), script tự `systemctl --user disable --now`,
xoá unit `openclaw*.service`, xoá state rồi **vẫn gỡ CLI** — npm trước, sau đó xoá
nốt binary và thư mục `node_modules/openclaw` nếu npm bỏ sót.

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

# Giữ nguyên rule firewall (mặc định script đóng cổng Gateway)
./uninstall-openclaw.sh --keep-firewall

# Đổi cổng Gateway cần đóng (mặc định 18789)
OPENCLAW_GATEWAY_PORT=19000 ./uninstall-openclaw.sh --yes

# Không hỏi xác nhận
./uninstall-openclaw.sh --yes

# Gỡ cả Node.js (có thể ảnh hưởng ứng dụng khác)
./uninstall-openclaw.sh --remove-node
```

Log gỡ cài đặt:

- User thường: `~/.local/state/openclaw-uninstaller/`
- Root: `/var/log/openclaw-uninstaller/`
