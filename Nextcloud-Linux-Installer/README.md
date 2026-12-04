# Nextcloud Snap — Ubuntu Quick Installer

Script cài **Nextcloud** theo cách đơn giản nhất trên Ubuntu bằng Snap chính
thức. Mặc định script không hỏi gì, tạo tài khoản quản trị với mật khẩu ngẫu
nhiên, chạy HTTP trên cổng 80 và để các cấu hình khác làm sau.

## Yêu cầu

- Ubuntu **22.04 / 24.04 / 26.04** (64-bit).
- Quyền `root` hoặc user có `sudo`.
- RAM tối thiểu khoảng **1 GB** (nên 2 GB nếu dùng nhiều app).
- Trống cổng **80** (và 443 nếu bật HTTPS).
- Dung lượng trống trên `/var` tối thiểu **2 GB** (nên 10 GB trở lên).

Script tự cài `snapd` nếu máy chưa có.

## Chạy một lệnh

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud.sh | bash
```

## Script làm gì

1. Kiểm tra Ubuntu, kiến trúc, dung lượng, RAM và cổng 80.
2. Cài `snapd` nếu thiếu và chờ snapd sẵn sàng.
3. Cài snap `nextcloud` và hiển thị tiến độ tải/cài trực tiếp trên màn hình.
4. Tạo admin `admin` với mật khẩu ngẫu nhiên (nếu chưa cài trước đó).
5. Thêm `localhost` và IP máy chủ vào `trusted_domains`.
6. Đặt `overwrite.cli.url` theo IP.
7. Lưu thông tin đăng nhập vào `~/nextcloud-credentials.txt` (quyền `600`).
8. Xác minh bằng `nextcloud.occ status` và `status.php`.

## Kết quả

Sau khi chạy xong, script in:

- Địa chỉ truy cập: `http://<IP-máy-chủ>`
- Tài khoản admin và mật khẩu (chỉ hiện một lần)
- Đường dẫn file lưu thông tin đăng nhập
- Thư mục dữ liệu: `/var/snap/nextcloud/common/nextcloud/data`
- Tổng thời gian và thời gian của từng bước
- Lệnh xem lại log cài đặt
- Bước lỗi, mã thoát và gợi ý khắc phục nếu cài thất bại

Tiến độ cài Snap được hiển thị trực tiếp trong lúc chạy và đồng thời ghi vào
file log.

## Cấu hình sau

### Bật HTTPS

Trỏ domain về IP máy chủ trước, sau đó:

```bash
sudo nextcloud.enable-https lets-encrypt
```

Hoặc dùng chứng chỉ tự ký để thử:

```bash
sudo nextcloud.enable-https self-signed
```

### Thêm domain

```bash
sudo nextcloud.occ config:system:set trusted_domains 2 --value=cloud.example.com
sudo nextcloud.occ config:system:set overwrite.cli.url --value=https://cloud.example.com
```

### Cấu hình khác

```bash
# Xem trạng thái
sudo nextcloud.occ status

# Cập nhật Nextcloud
sudo snap refresh nextcloud

# Xem dịch vụ của snap
snap services nextcloud
```

Các phần như SMTP, app, Office, Talk, LDAP, tăng giới hạn upload… thực hiện
trong giao diện quản trị sau khi đăng nhập. Cảnh báo cấu hình nằm ở
**Administration settings → Overview**.

### Gỡ cài đặt

Dùng script (khuyến nghị):

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh | bash
```

Mặc định script sẽ gỡ snap, **xóa dữ liệu** và file thông tin đăng nhập; nhập
`UNINSTALL` để xác nhận.

```bash
# Giữ dữ liệu và file thông tin đăng nhập, chỉ gỡ snap
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh |
  bash -s -- --keep-data

# Không hỏi xác nhận
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh |
  bash -s -- --yes

# Chỉ xem kế hoạch, không thay đổi hệ thống
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh |
  bash -s -- --dry-run
```

Hoặc gỡ trực tiếp bằng Snap:

```bash
sudo snap remove nextcloud --purge   # xóa cả dữ liệu
sudo snap remove nextcloud           # giữ dữ liệu
```

> Nếu cần sao lưu trước khi xóa, chạy `sudo nextcloud.export` khi Nextcloud còn
> hoạt động.

## Tùy chọn qua biến môi trường

Không bắt buộc, chỉ dùng khi muốn đổi mặc định:

```bash
export NEXTCLOUD_ADMIN_USER=admin
export NEXTCLOUD_ADMIN_PASS='mat-khau-tu-chon'
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud.sh | bash
```

> Với `curl | bash`, phải `export` biến trước khi chạy; đặt trước `curl` sẽ
> không truyền được sang `bash`. Mật khẩu tự chọn phải có ít nhất 8 ký tự.

## Lưu ý

- Nextcloud Snap tự động cập nhật theo kênh stable.
- Dữ liệu và cấu hình nằm trong `/var/snap/nextcloud/`.
- Nên backup cả database lẫn thư mục dữ liệu. Snap có sẵn
  `sudo nextcloud.export` và `sudo nextcloud.import` để hỗ trợ.
- Script có thể chạy lại: nếu Nextcloud đã cài, script giữ nguyên tài khoản và
  chỉ bổ sung trusted domain còn thiếu.

## Log

- Cài đặt, user thường: `~/.local/state/nextcloud-installer/`
- Cài đặt, root: `/var/log/nextcloud-installer/`
- Gỡ cài đặt, user thường: `~/.local/state/nextcloud-uninstaller/`
- Gỡ cài đặt, root: `/var/log/nextcloud-uninstaller/`

Khi lỗi, script in bước thất bại, mã thoát, đường dẫn log và gợi ý khắc phục
cho các lỗi thường gặp (snapd chưa seed, cổng 80 bận, hết dung lượng, DNS,
thiếu RAM).
