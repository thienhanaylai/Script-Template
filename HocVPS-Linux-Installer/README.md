# HocVPS Linux Installer — No Firewall

Script cài đặt HocVPS/LEMP đã được chỉnh sửa để:

- Không tự động cài hoặc cấu hình Firewalld.
- Không tự động cài hoặc cấu hình Fail2ban.
- Giữ nguyên các firewall rule đang tồn tại.
- Bỏ qua các tag `wordpress`, `firewall` và `fail2ban` trong Ansible.

## Yêu cầu

- Chạy bằng `root` trên máy chủ Linux mới.
- Hỗ trợ các hệ điều hành được khai báo trong payload HocVPS, gồm các dòng
  Ubuntu, Rocky Linux, AlmaLinux và CentOS tương thích.
- Có kết nối Internet để cài Python, Ansible và các package hệ thống.

## Chạy trực tiếp từ GitHub

Tải vào thư mục tạm rồi chạy:

```bash
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/HocVPS-Linux-Installer/hocvps-install-no-fw.sh \
  -o /tmp/hocvps-install-no-fw.sh

chmod +x /tmp/hocvps-install-no-fw.sh
sudo /tmp/hocvps-install-no-fw.sh
```

## Cảnh báo

- Script thay đổi sâu cấu hình máy chủ và cài LEMP stack. Nên sao lưu hoặc dùng
  snapshot trước khi chạy.
- Script chứa payload HocVPS được mã hóa/obfuscate. Chỉ chạy khi bạn tin tưởng
  nguồn tạo file.
- Script **tự xóa chính nó** sau khi chạy hoặc khi nhận `INT`/`TERM`. Không chạy
  trực tiếp file trong Git working tree nếu bạn muốn giữ working tree sạch.
- Bộ đếm tiến độ dưới 1 giây hiển thị theo mili-giây (`ms`); từ 1 giây trở
  lên được làm tròn một chữ số, dạng `x.xs`.
- Việc bỏ qua Firewalld/Fail2ban không đồng nghĩa máy chủ đã an toàn. Bạn phải tự
  quản lý firewall và cơ chế chống brute-force bên ngoài script.

## Kiểm tra tính toàn vẹn

SHA-256 của file khi được thêm vào repository:

```text
C05A3AD1BE7BDB1F4FC5E390F1927D1A5264C1FBDC76B1F8C00FD31FBD9B4DC3
```

Kiểm tra:

```bash
sha256sum /tmp/hocvps-install-no-fw.sh
```
