# Nextcloud Snap — Ubuntu Quick Installer

Script cài **Nextcloud** theo cách đơn giản nhất trên Ubuntu bằng Snap chính
thức. Có hai kiểu lưu trữ S3 riêng biệt; hãy chọn đúng file bên dưới.

# Mục lục

## Cài đặt

- [Chọn đúng loại S3](#chon-loai-s3)
- [So sánh hai phương án cài đặt](#so-sanh-phuong-an)
- [Yêu cầu](#yeu-cau)
- [Cổng HTTP (tùy chọn hoặc ngẫu nhiên)](#cong-http)
- [Cài mặc định — S3 External Storage tùy chọn](#cai-mac-dinh)
- [Cài với S3 làm Primary Storage](#cai-s3-primary)
  - [Đã có bucket Primary cũ thì sao?](#s3-primary-cu)
  - [Cách 1 — nhập cấu hình khi cài](#cai-s3-primary-cach-1)
  - [Đối chiếu S3 Browser](#doi-chieu-s3-browser)
  - [Non-Amazon hosted S3](#non-amazon-s3)
  - [Cách 2 — cài hoàn toàn tự động](#cai-s3-primary-cach-2)
  - [Cách 3 — cấu hình sau](#cai-s3-primary-cach-3)
- [Cài bằng LEMP (Ubuntu/Debian/CentOS/AlmaLinux)](#cai-lemp)
  - [Gắn S3 làm External storage](#s3-external-lemp)
- [Cài LEMP với S3 Primary Storage](#cai-lemp-s3)
  - [Biến môi trường S3 Primary](#bien-s3-primary-lemp)
- [Script `install-nextcloud-lemp.sh` làm gì](#script-lemp)
- [Sơ đồ quy trình cài đặt](#so-do-quy-trinh)
- [Script `install-nextcloud.sh` làm gì](#script-external)
- [Kết quả của `install-nextcloud.sh`](#ket-qua-external)

## Cấu hình

- [Cấu hình sau](#cau-hinh-sau)
  - [Bật HTTPS](#bat-https)
  - [Thêm domain](#them-domain)
  - [Kết nối S3 External Storage](#ket-noi-s3-external)
  - [S3 Primary Storage khác gì?](#s3-primary-khac-gi)
  - [Cấu hình khác](#cau-hinh-khac)
- [Chuyển Nextcloud sang máy chủ khác](#chuyen-may-khac)
- [Tùy chọn qua biến môi trường](#bien-moi-truong)
- [Lưu ý](#luu-y)
- [Log](#log)

## Gỡ cài đặt

- [Gỡ cài đặt (Snap)](#go-cai-dat)
- [Gỡ cài đặt LEMP](#go-cai-dat-lemp)

<a id="chon-loai-s3"></a>

## Chọn đúng loại S3

| File cài | Loại lưu trữ | Dữ liệu chính | Cách Nextcloud dùng S3 |
|---|---|---|---|
| `install-nextcloud.sh` | **S3 External Storage** (tùy chọn) | Local: `/var/snap/nextcloud/common/nextcloud/data` | S3 xuất hiện như một mount ngoài, qua app `files_external` |
| `install-nextcloud-s3.sh` | **S3 Primary Storage** | S3 | S3 được ghi vào `objectstore` trước khi tạo admin; không phải mount ngoài |
| `install-nextcloud-lemp.sh` | **LEMP, local** | Local: `/var/www/nextcloud/data` | Không dùng snap; Nginx + PHP-FPM + MariaDB + Redis; bật sẵn S3 External |
| `install-nextcloud-lemp-s3.sh` | **LEMP, S3 Primary** | S3 | Không dùng snap; ghi `objectstore` vào `config.php` trước `occ maintenance:install` |

> `install-nextcloud-s3.sh` và `install-nextcloud-lemp-s3.sh` chỉ dùng cho
> **instance mới** và **bucket S3 mới, hoàn toàn trống**. Không dùng bucket đã có
> bất kỳ file nào, kể cả dữ liệu của ứng dụng khác, file backup hoặc instance
> Nextcloud khác.

<a id="so-sanh-phuong-an"></a>

## So sánh hai phương án cài đặt

### S3 External Storage — `install-nextcloud.sh`

**Ưu điểm**

- Giữ local primary; Nextcloud chạy như bản cài chuẩn, dễ hiểu và dễ gỡ.
- Dùng được **bucket đã có dữ liệu** với tên file thật; có thể quét bằng
  `files_external:scan`.
- Không cần bucket độc quyền — có thể dùng chung với ứng dụng khác hoặc file
  backup nếu đặt prefix riêng.
- Thêm, bớt hoặc đổi mount bất cứ lúc nào mà không phải cài lại.
- Có thể mount nhiều bucket và gán theo user/nhóm.
- Dữ liệu vẫn đọc được bằng công cụ S3 bên ngoài nếu có quyền.
- Mất database không mất toàn bộ tên file; vẫn còn đường dẫn thật trên bucket.

**Nhược điểm**

- Mỗi lần duyệt/stat phụ thuộc S3 nên chậm hơn, tốn request hơn.
- Quét bucket lớn tốn thời gian và chi phí API.
- Phụ thuộc access key; đổi key phải sửa lại mount.
- Dữ liệu chính vẫn nằm local nên không giải phóng dung lượng VM.
- Một số tính năng hạn chế: background scan, share với session credentials,
  đồng bộ thay đổi phải chờ quét.
- Cấu hình S3 nằm trong `files_external`; nâng cấp/gỡ cài cần kiểm tra lại mount.

### S3 Primary Storage — `install-nextcloud-s3.sh`

**Ưu điểm**

- Hiệu năng tốt hơn: metadata nằm trong database, duyệt thư mục không gọi S3.
- Toàn bộ file người dùng trên S3; VM chỉ còn code, database và cache.
- Upload lớn/multipart ổn định, phù hợp kho dữ liệu tăng liên tục.
- Một bucket cho mọi user, vận hành đơn giản hơn nhiều mount.
- Object key dạng `urn:oid:<fileid>` nên không lộ tên file ra ngoài.
- Không cần quét lại bucket khi khởi động.

**Nhược điểm**

- Bắt buộc **bucket mới, hoàn toàn trống**; không dùng lại bucket có dữ liệu.
- Bucket phải **độc quyền**, không chia sẻ với ứng dụng hay instance khác.
- Database là bắt buộc: mất database thì object chỉ còn là blob vô danh.
- Không có chuyển đổi tại chỗ; phải cài mới rồi copy dữ liệu qua Nextcloud.
- Backup phức tạp hơn: `nextcloud.export` không chứa object S3, phải backup cả
  database và bucket.
- Không đọc file trực tiếp ngoài Nextcloud.
- Không mount theo user/nhóm, không scan/import object có sẵn.
- Khôi phục cần đúng database + `config.php`; đổi bucket/credentials phải sửa
  cấu hình.

### Chọn khi nào

| Nhu cầu | Chọn |
|---|---|
| Dùng lại bucket đã có file, hoặc chia sẻ bucket với ứng dụng khác | S3 External |
| Cần đọc file trực tiếp bằng S3 tool/rclone | S3 External |
| Muốn thêm/bớt kho ngoài mà không cài lại | S3 External |
| Dữ liệu lớn, cần hiệu năng và mở rộng dung lượng | S3 Primary |
| Muốn toàn bộ file nằm ngoài VM, không tăng dung lượng local | S3 Primary |
| Chấp nhận quản lý database + bucket như một cặp backup | S3 Primary |

<a id="yeu-cau"></a>

## Yêu cầu

- **Ubuntu 22.04 / 24.04 / 26.04** (64-bit) — được Nextcloud Snap hỗ trợ chính thức.
- **Debian 12/13, CentOS Stream 9/10, AlmaLinux 9/10, Rocky 9/10** — chạy được
  nhưng **không được Nextcloud Snap hỗ trợ chính thức**. Script cảnh báo rõ và
  cài `snapd` từ APT (Debian) hoặc EPEL (RHEL family).
- Quyền `root` hoặc user có `sudo`.
- RAM tối thiểu khoảng **1 GB** (nên 2 GB nếu dùng nhiều app).
- Cổng HTTP ngẫu nhiên chưa bị chiếm; cổng 80 chỉ dùng khi đặt
  `NEXTCLOUD_RANDOM_PORT=0`; 443 nếu bật HTTPS.
- Dung lượng trống trên `/var` tối thiểu **2 GB** (nên 10 GB trở lên).

Script tự cài `snapd` nếu máy chưa có:

| Distro | Cách cài snapd |
|---|---|
| Ubuntu / Debian | `apt-get install snapd` |
| CentOS Stream / AlmaLinux / Rocky | `dnf install epel-release snapd` + symlink `/snap`, thêm `squashfuse` khi thiếu module squashfs |

> Snap trên RHEL family chạy dưới SELinux, không phải AppArmor như Ubuntu. Cơ
> chế confinement khác và một số tính năng có thể không hoạt động như trên
> Ubuntu; hãy kiểm thử trước khi dùng cho dữ liệu thật.

Firewall được xử lý theo backend đang bật:

| Distro | Firewall |
|---|---|
| Ubuntu / Debian | UFW (nếu đang active) |
| CentOS Stream / AlmaLinux / Rocky | firewalld |

Script không tự bật firewall. Khi gỡ cài đặt, script đóng đúng cổng đã mở trên
backend tương ứng.

<a id="cong-http"></a>

## Cổng HTTP (tùy chọn hoặc ngẫu nhiên)

Cả hai installer mặc định tự chọn cổng HTTP ngẫu nhiên. Có thể chọn cổng cố định
hoặc dùng lại cổng 80:

```bash
# Cổng cố định
NEXTCLOUD_HTTP_PORT=8080 bash install-nextcloud.sh

# Cổng ngẫu nhiên an toàn (mặc định, tránh cổng dịch vụ và dải ephemeral)
bash install-nextcloud.sh

# Dùng cổng 80
NEXTCLOUD_RANDOM_PORT=0 bash install-nextcloud.sh
```

Cổng random được chọn trong khoảng an toàn (thường `20000-32767`, dưới dải
ephemeral của kernel) và tự động loại trừ:

- Cổng mặc định phổ biến: `80`, `443`, `3000`, `3306`, `5432`, `6379`, `8080`,
  `8443`, `9090`, `27017`, `25565`, `32400`...
- Cổng đã đăng ký cho dịch vụ TCP khác trong `/etc/services`.
- Cổng đang có tiến trình listen (kiểm tra bằng `ss`, dự phòng `netstat`).
- Dải ephemeral `/proc/sys/net/ipv4/ip_local_port_range`; nếu dải này chiếm
  khoảng ưu tiên, script chọn khoảng khác.

Nếu cổng 80 đang bận và chưa cài Nextcloud Snap, script vẫn chọn cổng ngẫu
nhiên. Cổng đã chọn được dùng trong URL tổng kết dạng
`http://IP:port`, `overwrite.cli.url`, file credentials và kiểm tra
`status.php`. Chạy lại script mà không đặt biến cổng sẽ giữ cổng hiện có trong
Snap; đặt `NEXTCLOUD_RANDOM_PORT=1` sẽ yêu cầu chọn lại cổng random.

Nếu bạn tự đặt `NEXTCLOUD_HTTP_PORT`, script vẫn cảnh báo khi cổng đó nằm trong
danh sách mặc định của dịch vụ khác hoặc đang bận.

| Biến | Mặc định | Ý nghĩa |
|---|---|---|
| `NEXTCLOUD_HTTP_PORT` | — | Cổng HTTP cố định (1-65535) |
| `NEXTCLOUD_RANDOM_PORT` | `1` | `0` để dùng cổng 80; `1` để chọn cổng trống ngẫu nhiên |

`NEXTCLOUD_HTTP_PORT` là cổng web của Nextcloud, không liên quan
`NEXTCLOUD_S3_PORT` (cổng endpoint S3).

Lưu ý:

- Script tự chạy `ufw allow <cổng>/tcp` sau khi cấu hình cổng HTTP nếu máy có
  UFW. Script không tự bật UFW để tránh mất kết nối SSH. Nếu bước này thất bại,
  mở thủ công, ví dụ `sudo ufw allow 8080/tcp`.
- `nextcloud.enable-https lets-encrypt` chỉ hoạt động với cổng 80/443; nếu dùng
  cổng khác, cần reverse proxy hoặc domain trỏ đúng cổng.
- Snap có thể vẫn cần cổng 80 trong lúc cài. Nếu bước cài Snap lỗi vì cổng 80
  bận, dừng dịch vụ đang giữ cổng 80 rồi chạy lại.
- Có thể đổi sau khi cài:

```bash
sudo snap set nextcloud ports.http=8080
sudo snap restart nextcloud.apache
```

<a id="cai-mac-dinh"></a>

## Cài mặc định — S3 External Storage tùy chọn

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud.sh | bash
```

<a id="cai-s3-primary"></a>

## Cài với S3 làm Primary Storage

Dùng file riêng `install-nextcloud-s3.sh`. Toàn bộ file người dùng chính được
lưu trên S3 thay vì ổ đĩa local. Đây là **Primary Storage**, không phải
`files_external`.

> Chỉ dùng cho instance **mới**. Không thêm primary storage vào instance đã có
> dữ liệu vì sẽ làm file cũ không truy cập được.

> Bucket phải **mới và hoàn toàn trống**. Nextcloud Primary Storage yêu cầu
> quyền sử dụng độc quyền bucket, lưu file bằng object key nội bộ dạng
> `urn:oid:<fileid>` và giữ toàn bộ tên file/thư mục trong database. File có sẵn
> trong bucket (tên thật như `Documents/a.pdf`) **không thể** được scan, import
> hoặc nhận diện thành file Primary. Nếu bucket đã có dữ liệu, hãy tạo bucket
> khác hoặc dùng `install-nextcloud.sh` với S3 External Storage.

<a id="s3-primary-cu"></a>

#### Đã có bucket Primary cũ thì sao?

Nếu bucket đã từng là Primary của một instance Nextcloud, **không cài mới** để
trỏ vào bucket đó. Tên file, cây thư mục, share, version… chỉ nằm trong database
của instance cũ; bản thân bucket chỉ chứa các object `urn:oid:<fileid>` không
đọc được nếu thiếu database.

Khôi phục đúng cách là dùng bản backup của instance cũ.

> `nextcloud.export` **không** copy object trên S3. Nó chỉ đóng gói database,
> config, app và data local. Vì vậy phải giữ nguyên bucket; export/import chỉ
> khôi phục phần metadata còn thiếu.

Quy trình đầy đủ nằm ở mục
[Chuyển Nextcloud sang máy chủ khác](#chuyen-may-khac). Điểm cần nhớ:

- Giữ nguyên bucket; không cài mới rồi trỏ vào bucket đã có object.
- Export bằng `sudo nextcloud.export` trước khi gỡ.
- Copy bản export ra ngoài `/var/snap/nextcloud` trước khi purge.
- Import bằng `nextcloud.import` với **thư mục** export, không phải file nén.

##### Nếu không còn backup

Nếu chỉ còn bucket mà không còn database hoặc bản export, dữ liệu **không thể**
khôi phục thành tên file/thư mục. Khi đó giữ bucket làm lưu trữ và cài instance
mới với bucket khác, trống.

##### Khôi phục dữ liệu khi đã mất database

Nếu không còn database/backup, vẫn có thể cứu **một phần** dữ liệu nhờ metadata
mà Nextcloud ghi kèm mỗi object:

```text
x-amz-meta-original-path    : files/Documents/a.pdf
x-amz-meta-original-storage : object::user:admin
x-amz-meta-mimetype         : application/pdf
```

Dùng script `recover-s3-primary.sh` (chỉ đọc bucket, không sửa/xoá):

```bash
export NEXTCLOUD_S3_BUCKET='ngobao-nextcloud-s3-primary'
export NEXTCLOUD_S3_ACCESS_KEY='...'
export NEXTCLOUD_S3_SECRET_KEY='...'
export NEXTCLOUD_S3_HOSTNAME='s3-hn1-api.longvan.vn'
export NEXTCLOUD_S3_PATH_STYLE='true'

# 1. Liệt kê trước, tạo manifest.csv
bash recover-s3-primary.sh --inventory

# 2. Tải thật, dựng lại cây thư mục
bash recover-s3-primary.sh --download --output ~/nextcloud-recovered
```

Kết quả:

```text
nextcloud-recovered/
├── admin/Documents/a.pdf          # có metadata
├── admin/files_versions/...       # version cũ (nếu còn)
├── _unnamed/123.pdf               # không có metadata, đặt tên theo urn:oid
└── manifest.csv
```

Giới hạn cần biết:

- File bị đổi tên sau khi upload có thể vẫn mang đường dẫn cũ.
- Object không có metadata chỉ còn dạng `_unnamed/<fileid>`; phân loại dựa vào
  `ContentType` hoặc nội dung.
- Share, quyền, lịch sử sửa đổi và trash không khôi phục được.
- Nếu bucket dùng mã hoá phía server (SSE-C) hoặc mã hoá đầu cuối, cần đúng key
  mới đọc được nội dung.
- Object ở `GLACIER`/`DEEP_ARCHIVE` phải restore trước khi tải.

Script cần `aws` CLI v2 và `python3`; mặc định chỉ liệt kê, phải truyền
`--download` mới ghi file.

Nếu lúc gỡ dùng `--keep-data` (không purge), kiểm tra dữ liệu còn lại trước khi
cài lại:

```bash
sudo ls -la /var/snap/nextcloud/common/nextcloud
sudo snap saved
```

<a id="cai-s3-primary-cach-1"></a>

### Cách 1 — nhập cấu hình khi cài (mặc định)

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-s3.sh | bash
```

Khi chưa có đủ biến `NEXTCLOUD_S3_*`, script mở terminal và hỏi từng phần:

1. **Loại S3 trước**: Amazon S3 hoặc S3 compatible (MinIO/Ceph/R2/khác).
2. Amazon: region. S3 compatible: API endpoint, region tùy chọn, HTTPS, port.
3. Bucket S3.
4. Access key.
5. Secret key (hiển thị khi nhập trên terminal, không ghi vào log).
6. Addressing model: path-style hoặc virtual-hosted, kèm ví dụ URL thật.
7. Signature version: v4 (khuyến nghị) hoặc v2 (legacy).
8. Tự tạo bucket nếu chưa có.

Với S3 compatible, API endpoint có thể nhập đầy đủ như
`https://s3.example.com:9000`; script tự tách host, port và HTTPS. Nhập hostname
gốc, không gồm tên bucket.

<a id="doi-chieu-s3-browser"></a>

### Đối chiếu S3 Browser

Các trường trong script tương ứng với S3 Browser:

| S3 Browser | Script |
|---|---|
| API Endpoint | API endpoint |
| Access Key ID | Access key |
| Secret Access Key | Secret key |
| Use secure transfer (SSL/TLS) | Dùng HTTPS |
| Signature version | Kiểu chữ ký S3 (v4/v2) |
| Addressing model | Path-style / Virtual-hosted |

S3 Browser mặc định dùng **Path-style** và **Signature V4**. Tài khoản S3
Browser vẫn có thể được chỉnh sang **Signature V2**; khi đó Nextcloud dùng
`legacy_auth => true`. Cả v2 và v4 đều có thể đúng nếu provider hỗ trợ.

Ví dụ với endpoint `https://s3-hn1-api.longvan.vn` và bucket `nextcloud-primary`:

```text
Path-style (Y):
  https://s3-hn1-api.longvan.vn/nextcloud-primary/<object>

Virtual-hosted (N):
  https://nextcloud-primary.s3-hn1-api.longvan.vn/<object>
```

Với Long Vân, chọn:

```text
API endpoint : https://s3-hn1-api.longvan.vn
Bucket       : nextcloud-primary   # bucket mới, hoàn toàn trống
Region       : HN (hoặc để trống)
Port         : 443
HTTPS        : Y
Path-style   : Y
Signature    : v4 (hoặc v2 nếu S3 Browser/provider đang dùng v2)
```

<a id="non-amazon-s3"></a>

### Non-Amazon hosted S3 (theo tài liệu Nextcloud)

Tham khảo:
<https://docs.nextcloud.com/server/stable/admin_manual/configuration_files/primary_storage.html>

Với S3 không phải Amazon:

- Bắt buộc: `bucket`, `key`, `secret`.
- Thêm `hostname` là endpoint gốc, **không gồm tên bucket**.
- `region` có thể bỏ qua.
- `port` mặc định `443`, `use_ssl` mặc định `true`.
- Đặt `use_path_style` nếu provider không hỗ trợ `https://bucket.hostname/...`.
- Tên bucket vẫn phải theo chuẩn AWS: 3-63 ký tự, chữ thường, số, dấu chấm/gạch
  ngang, không dùng dấu `_`.

Ví dụ:

```php
'objectstore' => [
    'class' => '\\OC\\Files\\ObjectStore\\S3',
    'arguments' => [
        'bucket' => 'nextcloud-primary', // bucket mới, hoàn toàn trống
        'hostname' => 's3-hn1-api.longvan.vn',
        'port' => 443,
        'use_ssl' => true,
        'use_path_style' => true,
        // 'region' => 'HN', // tùy chọn với non-Amazon
    ],
],
```

Sau khi nhập, script ghi `objectstore` vào `config.php`, rồi kiểm tra kết nối
S3 thật bằng AWS SDK có sẵn trong Nextcloud Snap: `HeadBucket` và ghi/xoá một
object test nhỏ. Nếu sai endpoint, key, bucket, quyền ghi hoặc chữ ký, script
dừng và không tạo admin.

Sau đó script tự:

- mở cổng HTTP trên UFW nếu UFW đã được cài (không tự bật UFW);
- tạo admin với mật khẩu ngẫu nhiên;
- thêm `localhost` và IP máy chủ vào `trusted_domains`;
- đặt `overwrite.cli.url`;
- lưu thông tin vào `~/nextcloud-credentials.txt` (quyền `600`);
- in admin và mật khẩu trong phần kết quả.

Có thể đặt trước một phần biến để bỏ qua câu hỏi tương ứng:

```bash
export NEXTCLOUD_S3_BUCKET='my-bucket'
export NEXTCLOUD_S3_ACCESS_KEY='ACCESS_KEY_ID'
# script vẫn hỏi secret key và các phần còn lại
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-s3.sh | bash
```

> Cần chạy trong terminal thật. Nếu chạy qua CI/SSH không có TTY, dùng Cách 2
> hoặc Cách 3.

<a id="cai-s3-primary-cach-2"></a>

### Cách 2 — cài hoàn toàn tự động bằng biến môi trường

```bash
export NEXTCLOUD_S3_BUCKET='my-bucket'
export NEXTCLOUD_S3_ACCESS_KEY='ACCESS_KEY_ID'
export NEXTCLOUD_S3_SECRET_KEY='SECRET_ACCESS_KEY'
export NEXTCLOUD_S3_REGION='ap-southeast-1'
# export NEXTCLOUD_S3_SIGNATURE='v2'   # chỉ khi provider cần chữ ký v2

curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-s3.sh | bash
```

Script tạo admin `admin` với mật khẩu ngẫu nhiên, lưu vào
`~/nextcloud-credentials.txt` và in mật khẩu ở phần kết quả.

| Biến | Mặc định | Ý nghĩa |
|---|---|---|
| `NEXTCLOUD_S3_BUCKET` | — | Tên bucket |
| `NEXTCLOUD_S3_ACCESS_KEY` | — | Access key ID |
| `NEXTCLOUD_S3_SECRET_KEY` | — | Secret access key |
| `NEXTCLOUD_S3_REGION` | — | Region Amazon (mặc định backend: `eu-west-1`) |
| `NEXTCLOUD_S3_HOSTNAME` | — | Hostname endpoint S3 compatible (không kèm scheme) |
| `NEXTCLOUD_S3_PORT` | — | Cổng endpoint |
| `NEXTCLOUD_S3_USE_SSL` | `true` | Dùng HTTPS |
| `NEXTCLOUD_S3_PATH_STYLE` | `false` | Bật cho MinIO/Ceph nếu cần |
| `NEXTCLOUD_S3_AUTOCREATE` | `true` | Tự tạo bucket nếu chưa có |
| `NEXTCLOUD_S3_SIGNATURE` | `v4` | Kiểu chữ ký S3: `v4` hoặc `v2` |
| `NEXTCLOUD_S3_NONINTERACTIVE` | `0` | Đặt `1` để không hỏi tương tác |

Khi hỏi tương tác và chọn S3 compatible (MinIO/Ceph/R2), script mặc định bật
path-style; chọn `n` nếu provider của bạn không cần. Chọn chữ ký `v2` sẽ thêm
`'legacy_auth' => true` vào `config.php`; dùng `v2` khi provider hoặc S3 Browser
đang dùng v2, nếu không rõ thì chọn v4.

Script sẽ **từ chối** chạy nếu Nextcloud đã được cài, để tránh làm hỏng dữ liệu.

<a id="cai-s3-primary-cach-3"></a>

### Cách 3 — cấu hình sau (không tương tác)

Dùng khi không có terminal hoặc muốn tự sửa `config.php`:

```bash
export NEXTCLOUD_S3_NONINTERACTIVE=1
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-s3.sh | bash
```

Script ghi `objectstore` mẫu với `CHANGE_ME_BUCKET`, `CHANGE_ME_ACCESS_KEY`,
`CHANGE_ME_SECRET_KEY`, `CHANGE_ME_REGION` rồi dừng **trước** bước tạo admin.

Sửa file cấu hình:

```bash
sudo nano /var/snap/nextcloud/current/nextcloud/config/config.php
# thay bucket/key/secret/region (và thêm hostname/port nếu không dùng Amazon)
```

Rồi chạy lại cùng lệnh cài. Script nhận ra `objectstore` đã có cấu hình thật và
tự tạo admin với mật khẩu ngẫu nhiên, thêm `trusted_domains`, lưu credentials
và in mật khẩu. Không cần tự chạy `nextcloud.manual-install` hay
`config:system:set trusted_domains`.

Muốn tự chọn mật khẩu, export trước khi chạy lại:

```bash
export NEXTCLOUD_ADMIN_PASS='MatKhauManh'
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-s3.sh | bash
```

Nếu `config.php` vẫn còn `CHANGE_ME`, script dừng ở trạng thái chờ cấu hình và
không tạo admin.

<a id="so-do-quy-trinh"></a>

## Sơ đồ quy trình cài đặt

### Sơ đồ LEMP — `install-nextcloud-lemp.sh`

Đúng theo thứ tự `run_step` trong script:

```mermaid
flowchart TD
    A["Kiểm tra môi trường"] --> B["Chọn mirror + tải Nextcloud (nền)"]
    B --> C["Chuẩn bị repo PHP"]
    C --> D["Cài Nginx, PHP-FPM, MariaDB, Redis"]
    D --> E["Kiểm tra phiên bản PHP"]
    E --> F["Bật dịch vụ"]
    F --> G["Cấu hình PHP + thư mục session"]
    G --> H["Cấu hình MariaDB"]
    H --> I["Tải Nextcloud: chờ, SHA-256, giải nén"]
    I --> J["Cấu hình Nginx"]
    J --> K["Cài Nextcloud (occ maintenance:install)"]
    K --> L["Cấu hình Nextcloud: domain, cache, cron"]
    L --> M{"Đủ biến NEXTCLOUD_S3_*?"}
    M -->|Có| N["Tạo mount S3 External"]
    M -->|Không| O["Chỉ bật files_external"]
    N --> P["Cấu hình SELinux"]
    O --> P
    P --> Q["Mở cổng firewall"]
    Q --> R["Xác minh Nextcloud"]
    R --> S["Tổng kết + ghi credentials"]
```

Bản `install-nextcloud-lemp-s3.sh` dùng đúng thứ tự trên nhưng **bỏ bước S3
External** và chèn **Tạo config S3 Primary** ngay sau "Cấu hình Nginx", trước
"Cài Nextcloud" — vì `objectstore` phải có trong `config.php` trước khi chạy
`occ maintenance:install`.

### Sơ đồ Snap — `install-nextcloud.sh`, `install-nextcloud-s3.sh`

```mermaid
flowchart TD
    A["Kiểm tra môi trường"] --> B["Cài snapd nếu thiếu"]
    B --> C["Cài Nextcloud Snap"]
    C --> D["Cấu hình cổng HTTP"]
    D --> E["Mở cổng trên UFW"]
    E --> F{"Chọn lưu trữ"}
    F -->|External| G["Bật files_external<br/>và tạo mount S3"]
    F -->|Primary| H["Ghi objectstore S3"]
    G --> I["Tạo admin"]
    H --> I
    I --> J["Kiểm tra Nextcloud"]
    J --> K["In tổng kết"]
```

<a id="cai-lemp"></a>

## Cài bằng LEMP (Ubuntu/Debian/CentOS/AlmaLinux)

`install-nextcloud-lemp.sh` không dùng Snap. Script cài trực tiếp từ tarball
chính thức với **Nginx + PHP-FPM + MariaDB + Redis**, dùng được trên cả 4 OS.
External storage (S3-compatible) được bật sẵn — xem
[Gắn S3 làm External storage](#s3-external-lemp).

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-lemp.sh | bash
```

> Máy tối giản (Debian netinst, Alma/CentOS minimal) có thể chưa có `curl`:
>
> ```bash
> # Debian/Ubuntu
> sudo apt-get update && sudo apt-get install -y curl ca-certificates
> # CentOS/Alma/Rocky
> sudo dnf install -y curl ca-certificates
> ```
>
> Sau đó chạy lại lệnh cài.

### Luồng kiểm tra

1. **OS**: đọc `/etc/os-release`, chỉ nhận Ubuntu, Debian, CentOS Stream,
   AlmaLinux, Rocky; kiểm tra systemd, kiến trúc, RAM, dung lượng, cổng.
2. **PHP**: cần 8.3–8.5. Nếu distro cũ hơn, tự thêm repo.
3. **Database**: MariaDB; EL9 dùng module 10.11 nếu có.
4. **Nginx + PHP-FPM + Redis**: cài, bật service, cấu hình PHP; bật APCu +
   Redis cache cho Nextcloud khi có extension và dịch vụ đang chạy.
5. **Nextcloud**: đọc phiên bản mới nhất từ download.nextcloud.com, tải
   `latest.tar.bz2`, xác minh SHA-256, giải nén, in phiên bản vừa cài,
   `occ maintenance:install`, trusted domain, cron, firewall, SELinux.
6. **External storage**: bật sẵn `files_external`; nếu có đủ biến `NEXTCLOUD_S3_*`
   thì gắn bucket S3-compatible ngay (mặc định bật).
7. **Tổng kết**: phiên bản OS, Nginx, PHP, MariaDB, Redis, Nextcloud, trạng thái S3.

### Repo PHP theo OS

| OS | PHP mặc định | Repo thêm khi cần |
|---|---|---|
| Ubuntu 26.04 | 8.5 | Không cần |
| Ubuntu 24.04 | 8.3 | Không cần |
| Ubuntu 22.04 | 8.1 | PPA `ondrej/php` → 8.4 |
| Debian 13 | 8.4 | Không cần |
| Debian 12 | 8.2 | `packages.sury.org/php` → 8.4 |
| AlmaLinux 10.x | 8.3 | Không cần |
| CentOS Stream 9 / AlmaLinux 9.x | 8.0 | EPEL + Remi `php:remi-8.4` |

### Biến môi trường

| Biến | Mặc định | Ý nghĩa |
|---|---|---|
| `NEXTCLOUD_ADMIN_USER` | `admin` | Tài khoản quản trị |
| `NEXTCLOUD_ADMIN_PASS` | ngẫu nhiên | Mật khẩu admin |
| `NEXTCLOUD_HTTP_PORT` | — | Cổng HTTP cố định |
| `NEXTCLOUD_RANDOM_PORT` | `1` | `0` để dùng cổng 80 |
| `NEXTCLOUD_LEMP_DIR` | `/var/www/nextcloud` | Thư mục cài đặt |
| `NEXTCLOUD_LEMP_DATA_DIR` | `<dir>/data` | Thư mục dữ liệu |
| `NEXTCLOUD_LEMP_DB_NAME` | `nextcloud` | Tên database |
| `NEXTCLOUD_LEMP_DB_USER` | `nextcloud` | User database |
| `NEXTCLOUD_LEMP_DB_PASS` | ngẫu nhiên | Mật khẩu database |
| `NEXTCLOUD_S3_EXTERNAL` | `1` | `0` để tắt External storage |
| `NEXTCLOUD_S3_MOUNT` | `S3` | Tên mount point trong Files |
| `NEXTCLOUD_S3_BUCKET` | — | Tên bucket |
| `NEXTCLOUD_S3_ENDPOINT` | — | Hostname endpoint, không kèm `https://` |
| `NEXTCLOUD_S3_PORT` | `443`/`80` | Cổng endpoint (theo `USE_SSL`) |
| `NEXTCLOUD_S3_REGION` | — | Region, AWS bắt buộc (vd `ap-southeast-1`) |
| `NEXTCLOUD_S3_KEY` | — | Access key |
| `NEXTCLOUD_S3_SECRET` | — | Secret key |
| `NEXTCLOUD_S3_USE_SSL` | `1` | `0` nếu endpoint chỉ HTTP |
| `NEXTCLOUD_S3_PATH_STYLE` | `0` | `1` cho MinIO/Ceph và phần lớn S3 self-host |
| `NEXTCLOUD_TARBALL_URL` | — | Ép URL tarball cụ thể, bỏ qua bench mirror |
| `NEXTCLOUD_MIRRORS` | — | Danh sách URL ứng viên, cách nhau dấu cách |
| `NEXTCLOUD_MIRROR_TEST` | `1` | `0` để tắt bench, dùng ứng viên đầu tiên |

Script tự đo 2 MB đầu của tarball từ `download.nextcloud.com` và GitHub release
(`nextcloud-releases/server`), in `Mirror <MB/s>: <url>` cho từng nguồn rồi tải từ
nguồn nhanh nhất. SHA-256 vẫn đối chiếu với file `.sha256` của mirror đã chọn,
fallback về server gốc. Bỏ qua bước đo bằng `NEXTCLOUD_MIRROR_TEST=0`, hoặc ép
một URL bằng `NEXTCLOUD_TARBALL_URL` (ví dụ mirror nội bộ/CDN riêng).

Ví dụ chọn cổng và mật khẩu:

```bash
export NEXTCLOUD_HTTP_PORT=24081
export NEXTCLOUD_ADMIN_PASS='MatKhauManh123'
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-lemp.sh | bash
```

<a id="s3-external-lemp"></a>

### Gắn S3 làm External storage

`files_external` được **bật mặc định**. Nếu không truyền biến `NEXTCLOUD_S3_*`,
Nextcloud vẫn cài bình thường và bạn gắn bucket sau trong
**Settings → External storages** (hoặc bằng `occ files_external:create`).

Khi truyền đủ `BUCKET`, `ENDPOINT`, `KEY`, `SECRET`, script tạo mount ngay:

```bash
export NEXTCLOUD_S3_BUCKET='my-bucket'
export NEXTCLOUD_S3_ENDPOINT='s3.ap-southeast-1.amazonaws.com'
export NEXTCLOUD_S3_REGION='ap-southeast-1'
export NEXTCLOUD_S3_KEY='AKIA...'
export NEXTCLOUD_S3_SECRET='...'
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-lemp.sh | bash
```

MinIO/Ceph (HTTP, path-style):

```bash
export NEXTCLOUD_S3_BUCKET='nextcloud'
export NEXTCLOUD_S3_ENDPOINT='minio.example.com'
export NEXTCLOUD_S3_PORT='9000'
export NEXTCLOUD_S3_USE_SSL='0'
export NEXTCLOUD_S3_PATH_STYLE='1'
export NEXTCLOUD_S3_KEY='minioadmin'
export NEXTCLOUD_S3_SECRET='minioadmin'
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-lemp.sh | bash
```

Lệnh `occ` mà script chạy (tương đương nếu làm tay):

```bash
sudo -u www-data php /var/www/nextcloud/occ files_external:create S3 \
  amazons3 amazons3::accesskey \
  --config bucket=my-bucket \
  --config hostname=s3.ap-southeast-1.amazonaws.com \
  --config port=443 \
  --config region=ap-southeast-1 \
  --config use_ssl=true \
  --config use_path_style=false \
  --config key=AKIA... \
  --config secret=...
```

Kiểm tra sau khi cài:

```bash
sudo -u www-data php /var/www/nextcloud/occ files_external:list
```

Lưu ý:

- Không truyền biến `NEXTCLOUD_S3_*` nào → chỉ bật `files_external`, log ghi
  **INFO** (không phải WARN). Truyền thiếu một phần → WARN kèm đúng tên biến
  còn thiếu, và không tạo mount.
- Đây là **External storage**: dữ liệu chính (tài khoản, cache, app data) vẫn nằm
  ở `/var/www/nextcloud/data`; bucket chỉ là thư mục gắn thêm tại `/S3`.
- Script chỉ dùng cho cài mới. Muốn đổi bucket sau khi cài, sửa trong GUI hoặc
  `occ files_external:config <id> ...`.
- Access key/secret được lưu trong database Nextcloud và trong
  `~/nextcloud-credentials.txt` (quyền `600`); không in ra màn hình tổng kết.
- Endpoint phải truy cập được từ server; kiểm tra nhanh bằng
  `curl -I https://<endpoint>` trước khi cài.

### Lưu ý

- Dữ liệu chính vẫn là **local storage**; S3 chỉ gắn dạng External storage,
  chưa hỗ trợ S3 Primary như bộ Snap.
- Script tự bật `memcache.local` = APCu và `memcache.distributed`/`memcache.locking`
  = Redis khi có extension + service đang chạy; thiếu thì vẫn cài được nhưng chậm hơn.
- Module PHP đã có sẵn (ví dụ OPcache built-in trên Ubuntu 26.04) được bỏ qua,
  không còn cảnh báo "không cài được module" thừa.
- Gỡ bằng `uninstall-nextcloud-lemp.sh`; xem
  [Gỡ cài đặt LEMP](#go-cai-dat-lemp).
- Nginx được cấu hình trả `.mjs` với `Content-Type: application/javascript`
  (nhiều bản nginx không map sẵn). Thiếu bước này Nextcloud 30+ tải được trang
  nhưng **Settings/Files trắng** vì trình duyệt chặn ES module; script kiểm tra
  MIME sau khi cài và dừng kèm hướng dẫn nếu sai.
- Không tự cập nhật Nextcloud; nâng cấp bằng updater/tarball.
- Bước tải in `Phiên bản Nextcloud mới nhất: X` và `Đã cài Nextcloud X`; tổng kết
  ghi `Nextcloud : X (mới nhất)` nếu trùng, ngược lại `(mới nhất: Y)`. Nguồn bản
  mới nhất là danh sách `download.nextcloud.com/server/releases/`; nếu không đọc
  được, script vẫn cài bình thường và chỉ in phiên bản thực tế từ `version.php`.
- Mặc định chỉ HTTP. Cần HTTPS thì dùng reverse proxy hoặc certbot.
- Khi dùng cổng khác 80, script tự đặt `overwritehost` = `<IP>:<cổng>` để
  Nextcloud giữ nguyên cổng trong URL tuyệt đối (Location, link trong mail).
  Nếu sau này gắn domain riêng, gỡ giá trị này:
  `sudo -u www-data php /var/www/nextcloud/occ config:system:delete overwritehost`.
- Truy cập `/` khi chưa đăng nhập sẽ chuyển sang `/login`; đây là hành vi chuẩn
  của Nextcloud, không phải lỗi cài đặt. Đăng nhập xong `/` mới là trang Files.
- Đăng nhập xong quay lại `/login` mà **không báo sai mật khẩu** thường do PHP
  không ghi được session (hay gặp trên EL sau khi PHP-FPM đổi sang user `nginx`).
  Script tự `chown` thư mục session (`/var/lib/php/session` trên EL,
  `/var/lib/php/sessions` trên Debian/Ubuntu), đặt `session.save_path` và kiểm
  tra quyền trước khi kết thúc.
- Trên EL, script cấu hình SELinux context cho `/var/www/nextcloud`; nếu vẫn bị
  chặn, kiểm tra `audit2allow`/`/var/log/audit/audit.log`.
- Nên chạy thử trên từng VM (Ubuntu, Debian, CentOS, Alma) trước khi dùng thật;
  bản LEMP này mới hơn bộ Snap và cần kiểm thử thực tế.

<a id="cai-lemp-s3"></a>

## Cài LEMP với S3 Primary Storage

`install-nextcloud-lemp-s3.sh` dùng **cùng stack LEMP** (Nginx + PHP-FPM +
MariaDB + Redis) nhưng đặt S3 làm **primary storage**: script ghi khối
`objectstore` vào `config/config.php` **trước** khi chạy `occ maintenance:install`,
nên toàn bộ file của người dùng nằm trên bucket ngay từ đầu.

Chạy một lệnh và nhập cấu hình S3 từng phần (giống `install-nextcloud-s3.sh`):

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-lemp-s3.sh | bash
```

Script sẽ hỏi lần lượt: loại S3 (Amazon hoặc S3 compatible), API endpoint /
region / HTTPS / port (với S3 compatible), bucket, access key, secret key,
addressing model (path-style, có ví dụ URL theo bucket thật), signature version
(v4/v2), tự tạo bucket. Sau đó script test kết nối và quyền ghi S3 bằng AWS SDK
có sẵn trong Nextcloud; sai thì cho nhập lại, chỉ tạo config/admin khi test đạt.

Hoặc truyền biến môi trường (bỏ qua câu hỏi tương ứng):

```bash
export NEXTCLOUD_S3_BUCKET='my-bucket'
export NEXTCLOUD_S3_ACCESS_KEY='AKIA...'
export NEXTCLOUD_S3_SECRET_KEY='...'
export NEXTCLOUD_S3_HOSTNAME='s3.ap-southeast-1.amazonaws.com'
export NEXTCLOUD_S3_REGION='ap-southeast-1'
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-lemp-s3.sh | bash
```

MinIO/Ceph (HTTP, path-style):

```bash
export NEXTCLOUD_S3_BUCKET='nextcloud'
export NEXTCLOUD_S3_ACCESS_KEY='minioadmin'
export NEXTCLOUD_S3_SECRET_KEY='minioadmin'
export NEXTCLOUD_S3_HOSTNAME='minio.example.com'
export NEXTCLOUD_S3_PORT='9000'
export NEXTCLOUD_S3_USE_SSL='0'
export NEXTCLOUD_S3_PATH_STYLE='1'
export NEXTCLOUD_S3_REGION='us-east-1'
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-lemp-s3.sh | bash
```

> Chỉ dùng cho **instance mới** và **bucket S3 trống hoàn toàn**. Không dùng
> bucket đã có dữ liệu của Nextcloud/ứng dụng khác. Không có chức năng chuyển
> instance LEMP đang chạy từ local sang S3 Primary.

### Biến môi trường S3 Primary

<a id="bien-s3-primary-lemp"></a>

| Biến | Bắt buộc | Mặc định | Ý nghĩa |
|---|---|---|---|
| `NEXTCLOUD_S3_BUCKET` | khi không tương tác | — | Tên bucket (3-63 ký tự, chữ thường, số, `.`, `-`; không dùng `_`) |
| `NEXTCLOUD_S3_ACCESS_KEY` | khi không tương tác | — | Access key (nhận thêm `NEXTCLOUD_S3_KEY`) |
| `NEXTCLOUD_S3_SECRET_KEY` | khi không tương tác | — | Secret key (nhận thêm `NEXTCLOUD_S3_SECRET`) |
| `NEXTCLOUD_S3_HOSTNAME` | không | `s3.amazonaws.com` | Endpoint, **không** kèm `https://` (nhận thêm `NEXTCLOUD_S3_ENDPOINT`) |
| `NEXTCLOUD_S3_REGION` | không | `eu-west-1` | Region của bucket |
| `NEXTCLOUD_S3_PORT` | không | theo `USE_SSL` | Cổng endpoint |
| `NEXTCLOUD_S3_USE_SSL` | không | `true` | `0/false` nếu endpoint chỉ HTTP |
| `NEXTCLOUD_S3_PATH_STYLE` | không | `false` | `1/true` cho MinIO, Ceph và phần lớn S3 self-host |
| `NEXTCLOUD_S3_AUTOCREATE` | không | `true` | Cho Nextcloud tự tạo bucket nếu chưa có |
| `NEXTCLOUD_S3_SIGNATURE` | không | `v4` | `v2` cho storage cũ chỉ hỗ trợ signature v2 |
| `NEXTCLOUD_S3_NONINTERACTIVE` | không | `0` | `1` để không hỏi; khi đó phải truyền đủ bucket/access/secret |

Khi chỉ truyền một phần biến, script vẫn hỏi các giá trị còn thiếu và hiển thị
giá trị đã lấy từ biến môi trường. Chạy không có terminal (CI/SSH không TTY) hoặc
đặt `NEXTCLOUD_S3_NONINTERACTIVE=1` mà thiếu biến bắt buộc thì script dừng với
thông báo rõ.

Các biến LEMP khác (`NEXTCLOUD_ADMIN_USER`, `NEXTCLOUD_ADMIN_PASS`,
`NEXTCLOUD_HTTP_PORT`, `NEXTCLOUD_LEMP_DIR`, `NEXTCLOUD_LEMP_DB_*`) dùng giống
[bản LEMP local](#cai-lemp).

### Script làm gì khác bản local

Thêm một bước **“Tạo config S3 Primary”** giữa bước Nginx và bước cài Nextcloud:

1. Kiểm tra `config/config.php` chưa tồn tại (không ghi đè instance đang chạy).
2. Chuẩn bị cấu hình S3: đọc biến môi trường hoặc hỏi tương tác từng phần.
3. Test kết nối S3 bằng AWS SDK có sẵn trong Nextcloud (`HeadBucket`, kiểm tra
   bucket trống, region nếu có, ghi/xoá object test). Test lỗi thì hỏi lại cấu
   hình (khi có terminal) thay vì dừng ngay.
4. Tạo `config/config.php` tối thiểu với `instanceid`, `passwordsalt`, `secret`,
   `trusted_domains`, `datadirectory` và khối `objectstore`:

```php
'objectstore' => [
    'class' => '\\OC\\Files\\ObjectStore\\S3',
    'arguments' => [
        'bucket' => 'my-bucket',
        'key' => '...',
        'secret' => '...',
        'hostname' => 's3.ap-southeast-1.amazonaws.com',
        'region' => 'ap-southeast-1',
        'use_ssl' => true,
        'use_path_style' => false,
        'autocreate' => true,
        'verify_bucket_exists' => true,
        'request_checksum_calculation' => 'when_required',
        'response_checksum_validation' => 'when_required',
    ],
],
```

5. `php -l` kiểm tra cú pháp, đặt chủ sở hữu web user, quyền `0640`.
6. Chạy `occ maintenance:install` như bản local, sau đó xác minh lại
   `objectstore.class` và `bucket` bằng cách include `config.php` — lệch thì dừng
   ngay kèm output.

Lúc kết thúc, tổng kết in `S3 Primary : bucket <tên> @ <endpoint> (region ...)`
và credentials file (`~/nextcloud-credentials.txt`, quyền `600`) có thêm bucket,
access key, secret key. Secret không in ra màn hình.

### Kiểm tra sau khi cài

```bash
sudo -u www-data php /var/www/nextcloud/occ status
sudo -u www-data php /var/www/nextcloud/occ config:system:get objectstore
```

Nếu dữ liệu không lên bucket, kiểm tra:

```bash
sudo -u www-data php /var/www/nextcloud/occ files:scan admin
sudo tail -n 100 /var/www/nextcloud/data/nextcloud.log
```

Lưu ý:

- Bucket phải trống; script test và từ chối bucket đã có object, không dọn dữ liệu cũ.
- Tên bucket theo chuẩn AWS: 3-63 ký tự, chữ thường, số, `.`, `-`; không dùng `_`.
- `NEXTCLOUD_S3_REGION` nên đặt đúng; Nextcloud mặc định `eu-west-1` nếu bỏ trống.
- Với MinIO/Ceph thường phải bật `NEXTCLOUD_S3_PATH_STYLE=1`, nếu không sẽ lỗi
  `SignatureDoesNotMatch` hoặc `NoSuchBucket`.
- Script **không** gắn S3 External; nếu vẫn muốn mount thêm bucket khác, cài xong
  rồi bật `files_external` và tạo mount như bản local.
- Gỡ bằng `uninstall-nextcloud-lemp.sh` vẫn chạy được (export DB + `config.php`),
  nhưng **dữ liệu file nằm trên bucket** nên phải backup bucket riêng; export
  không chứa object S3.

<a id="script-lemp"></a>

## Script `install-nextcloud-lemp.sh` làm gì

Mỗi mục dưới đây tương ứng một bước trong `main()`; một vài bước được gộp cho dễ
đọc. Mỗi bước được ghi log kèm thời gian riêng; bước nào lỗi thì script dừng, in
đúng output/lỗi của bước đó và tổng kết có `Bước lỗi`.

### 1. Kiểm tra môi trường

- **OS**: đọc `/etc/os-release`, chỉ nhận `ubuntu`, `debian`, `rhel`
  (CentOS Stream, AlmaLinux, Rocky). OS khác thì dừng ngay, không cài nửa vời.
- **Nền tảng**: bắt buộc Linux + systemd (từ chối container/WSL thiếu systemd),
  kiến trúc `x86_64`/`aarch64`, `HOME` ghi được, có `root` hoặc `sudo`.
- **Tài nguyên**: cảnh báo nếu RAM + swap < 1024 MB; dừng nếu `/var` còn
  < 2048 MB.
- **Cổng HTTP**: nếu không đặt `NEXTCLOUD_HTTP_PORT` thì tự chọn cổng ngẫu nhiên
  còn trống, bỏ qua các cổng hệ thống/dịch vụ phổ biến (80, 443, 3306, 6379…).
- **Cấu hình đầu vào**: kiểm tra tên admin, độ dài mật khẩu (≥ 8), các biến
  `NEXTCLOUD_S3_*` (kiểu boolean, cổng, endpoint, tên mount).
- **Cài trùng**: dừng nếu đã có `config/config.php` — script chỉ dùng cho cài mới.

### 2. Bắt đầu tải Nextcloud (nền)

Ngay sau kiểm tra môi trường, script chọn mirror nhanh nhất (đo 2 MB đầu của
`download.nextcloud.com` và GitHub release) rồi khởi động `curl` ở nền. Tải chạy
song song với bước cài package; bước "Tải Nextcloud" sau đó chỉ chờ phần còn lại,
xác minh SHA-256 và giải nén.

### 3. Chọn và thêm repo PHP

- Đọc PHP đang có (nếu có) và so sánh theo `major.minor`: chỉ chấp nhận **8.3–8.5**.
  Nhờ vậy `8.5.4` được coi là `8.5`, không bị từ chối nhầm.
- PHP đạt yêu cầu → giữ nguyên, không thêm repo.
- PHP cũ/không có → thêm repo theo OS: Ubuntu dùng PPA `ondrej/php`,
  Debian dùng keyring + repo `packages.sury.org`, EL dùng EPEL + Remi
  (`php:remi-8.4`) và bật CRB.

### 4. Cài Nginx, PHP-FPM, MariaDB, Redis

- Ubuntu/Debian: cài `nginx`, `mariadb-server`, `redis-server`, `cron`, công cụ
  giải nén và bộ extension PHP bắt buộc (`mysql`, `mbstring`, `xml`, `curl`,
  `gd`, `zip`, `intl`, `bcmath`, `gmp`).
- EL: bật MariaDB 10.11 nếu có module; cài Redis hoặc Valkey (thiếu vẫn tiếp
  tục, chỉ cảnh báo); cài PHP + `php-opcache` + `policycoreutils-python-utils`.
- Module tùy chọn (`opcache`, `bz2`, `redis`, `apcu`) được cài **từng gói một**:
  gói nào đã có thì bỏ qua, gói nào không tồn tại chỉ cảnh báo — không làm hỏng
  cả lô như khi cài gộp.

### 5. Bật dịch vụ

`mariadb`, `nginx`, `php-fpm` (đúng phiên bản, vd `php8.4-fpm`), `redis`/`valkey`,
`crond`/`cron`. Dịch vụ bắt buộc lỗi thì dừng; Redis lỗi chỉ cảnh báo.

### 6. Cấu hình PHP

- Ghi `php.ini`/`conf.d`: `memory_limit 512M`, upload/post `10G`,
  `max_execution_time`/`max_input_time` 3600, OPcache bật.
- Trên EL: đặt pool `www.conf` chạy bằng user `nginx`, socket
  `/run/php-fpm/www.sock`.
- **Thư mục session**: đặt `session.save_path` đúng (`/var/lib/php/sessions` cho
  Debian/Ubuntu, `/var/lib/php/session` cho EL), `chown` cho web user, `chmod 1733`
  và gán SELinux context. Thiếu bước này, đăng nhập xong sẽ bị đá về `/login`
  mà không báo sai mật khẩu.
- Kiểm tra lại phiên bản PHP thực tế sau khi cài; ngoài 8.3–8.5 thì dừng.

### 7. Tạo database

Tạo database `utf8mb4` + user riêng cho Nextcloud với mật khẩu ngẫu nhiên
(hoặc `NEXTCLOUD_LEMP_DB_PASS`). Không dùng user `root` cho Nextcloud.

### 8. Tải Nextcloud và đối chiếu phiên bản

- Hỏi `download.nextcloud.com` xem bản `latest` là bao nhiêu, in ra trước khi tải.
- Tải `latest.tar.bz2`, **xác minh SHA-256** với file `.sha256` chính thức.
- Giải nén, đọc `version.php` để biết bản vừa giải nén, cảnh báo nếu lệch bản mới
  nhất (ví dụ mirror trả bản cũ).

### 9. Cấu hình Nginx

- Tạo `/etc/nginx/conf.d/nextcloud.conf` với `upstream php-handler` trỏ đúng
  socket PHP-FPM của OS, `root` là thư mục cài, `index index.php`,
  `client_max_body_size 10G`, timeout 3600.
- Thêm rule cho `.mjs` (ES module của Nextcloud 30+): nhiều bản Nginx trả
  `application/octet-stream` khiến Settings/External storage trắng trang.
- Chặn truy cập `data/`, `config/`, `lib/`, `3rdparty/`, file/thư mục ẩn và
  `occ`, thêm redirect `.well-known` cho CardDAV/CalDAV.
- Nếu dùng cổng 80 thì tắt site mặc định của Nginx; chạy `nginx -t` trước khi reload.

### 10. Cài Nextcloud bằng `occ`

`occ maintenance:install` với MariaDB, admin, thư mục dữ liệu; log phiên bản vừa
cài và so với bản mới nhất.

### 11. Cấu hình Nextcloud

- `trusted_domains`: `localhost` + IP máy chủ.
- `overwrite.cli.url`, `overwriteprotocol`, và `overwritehost = <IP>:<cổng>` khi
  không dùng cổng 80 (nếu thiếu, Nextcloud bỏ cổng trong URL → sai link/redirect).
- Cache: `memcache.local` = APCu, `memcache.distributed`/`memcache.locking` =
  Redis (host `127.0.0.1:6379`). Trước khi bật, script thử 3 lần: chờ extension
  `redis`, tự start service, `phpenmod redis` + restart PHP-FPM nếu cần.
- `background:cron` + file `/etc/cron.d/nextcloud` chạy `cron.php` mỗi 5 phút.

### 12. External storage (S3)

Bật `files_external`. Nếu có đủ `NEXTCLOUD_S3_BUCKET/ENDPOINT/KEY/SECRET` thì tạo
mount `amazons3` ngay (`occ files_external:create`), kiểm tra lại mount đã xuất
hiện; thiếu biến thì chỉ bật và ghi chú, không làm hỏng cài đặt.

### 13. SELinux và firewall

- EL đang Enforcing: bật `httpd_can_network_connect`, gán context
  `httpd_sys_rw_content_t` cho thư mục Nextcloud (fallback `chcon`).
- Mở đúng cổng HTTP trên UFW hoặc firewalld (không tự bật firewall, không tắt
  firewall). Không có firewall thì ghi chú rõ.

### 14. Xác minh

- `occ status`: `installed: true`, `maintenance: false`, in phiên bản.
- `status.php` qua `127.0.0.1:<port>` phải trả 200.
- File `.mjs` phải trả `Content-Type: application/javascript`.
- Web user phải ghi được thư mục session PHP (nếu không, đăng nhập sẽ thất bại).
- Thu thập phiên bản OS, Nginx, PHP, MariaDB, Redis, Nextcloud để in tổng kết.

### 15. Tổng kết và lưu thông tin

In trạng thái, địa chỉ truy cập, admin + mật khẩu, thư mục, cổng, firewall,
cache, S3, thời gian từng bước, đường dẫn log; đồng thời ghi
`~/nextcloud-credentials.txt` (quyền `600`) gồm URL, admin, DB, cache, S3.
Khi lỗi: in bước lỗi, thông điệp lỗi và 20 dòng log cuối.

<a id="script-external"></a>

## Script `install-nextcloud.sh` làm gì (S3 External)

1. Kiểm tra Ubuntu, kiến trúc, dung lượng, RAM và cổng HTTP.
2. Cài `snapd` nếu thiếu và chờ snapd sẵn sàng.
3. Cài snap `nextcloud` và hiển thị tiến độ tải/cài trực tiếp trên màn hình.
4. Áp dụng cổng HTTP cố định/ngẫu nhiên nếu khác 80.
5. Mở cổng HTTP trên UFW nếu UFW đã được cài (không tự bật UFW).
6. Tạo admin `admin` với mật khẩu ngẫu nhiên (nếu chưa cài trước đó).
7. Thêm `localhost` và IP máy chủ vào `trusted_domains`.
8. Đặt `overwrite.cli.url` theo IP và cổng đang dùng.
9. Bật sẵn **External Storage** (`files_external`).
10. Tạo mount **S3 external** nếu có đủ biến môi trường S3.
11. Lưu thông tin đăng nhập vào `~/nextcloud-credentials.txt` (quyền `600`).
12. Xác minh bằng `nextcloud.occ status` và `status.php`.

<a id="ket-qua-external"></a>

## Kết quả của `install-nextcloud.sh` (S3 External)

Sau khi chạy xong, script in:

- Địa chỉ truy cập: `http://<IP-máy-chủ>` hoặc kèm `:port` nếu không dùng cổng 80
- Tài khoản admin và mật khẩu (chỉ hiện một lần)
- Đường dẫn file lưu thông tin đăng nhập
- Thư mục dữ liệu: `/var/snap/nextcloud/common/nextcloud/data`
- Phiên bản để đối chiếu: hệ điều hành + kiến trúc, Nextcloud, Snap (kèm kênh),
  bản `latest/stable`, PHP, MySQL, Redis, Apache
- Tổng thời gian và thời gian của từng bước: dưới 1 giây là `ms`, dưới 1 phút
  là `x.xs`, từ 1 phút là `Xm YYs`, từ 1 giờ là `Xh Ym Zs`
- Trạng thái External Storage và mount S3 (nếu có)
- Lệnh xem lại log cài đặt
- Bước lỗi, mã thoát và gợi ý khắc phục nếu cài thất bại

Tiến độ cài Snap được hiển thị trực tiếp trong lúc chạy và đồng thời ghi vào
file log.

Với `install-nextcloud-s3.sh`, phần tổng kết sẽ ghi rõ `S3 primary
(objectstore)` và bucket S3; không có dòng `S3 external` vì script này không
dùng `files_external`.

<a id="cau-hinh-sau"></a>

## Cấu hình sau

<a id="bat-https"></a>

### Bật HTTPS

Trỏ domain về IP máy chủ trước, sau đó:

```bash
sudo nextcloud.enable-https lets-encrypt
```

Lệnh trên cần Nextcloud đang dùng cổng 80/443. Nếu đã đổi cổng HTTP, hãy dùng
reverse proxy hoặc trả cổng về 80 trước khi xin chứng chỉ.

Hoặc dùng chứng chỉ tự ký để thử:

```bash
sudo nextcloud.enable-https self-signed
```

<a id="them-domain"></a>

### Thêm domain

```bash
sudo nextcloud.occ config:system:set trusted_domains 2 --value=cloud.example.com
sudo nextcloud.occ config:system:set overwrite.cli.url --value=https://cloud.example.com
```

<a id="ket-noi-s3-external"></a>

### Kết nối S3 External Storage

Phần này chỉ áp dụng cho `install-nextcloud.sh`. Script đã bật sẵn app
**External storage** (`files_external`). Có hai cách thêm S3:

**Cách 1 — trong giao diện:** Settings → External storage → Add storage →
Amazon S3 → Access key → điền Bucket, Hostname/Region, Access key, Secret key.

**Cách 2 — tự tạo mount khi cài** bằng biến môi trường:

```bash
export NEXTCLOUD_S3_BUCKET='my-bucket'
export NEXTCLOUD_S3_ACCESS_KEY='ACCESS_KEY_ID'
export NEXTCLOUD_S3_SECRET_KEY='SECRET_ACCESS_KEY'
export NEXTCLOUD_S3_MOUNT='/S3'

# Amazon S3: dùng region, không cần hostname
export NEXTCLOUD_S3_REGION='ap-southeast-1'

# S3 khác (MinIO, R2, Ceph...): dùng hostname, có thể cần path style
# export NEXTCLOUD_S3_HOSTNAME='s3.example.com'
# export NEXTCLOUD_S3_PORT='443'
# export NEXTCLOUD_S3_USE_SSL='true'
# export NEXTCLOUD_S3_PATH_STYLE='true'

curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud.sh | bash
```

| Biến | Mặc định | Ý nghĩa |
|---|---|---|
| `NEXTCLOUD_S3_BUCKET` | — | Tên bucket (bắt buộc để tự tạo mount) |
| `NEXTCLOUD_S3_ACCESS_KEY` | — | Access key ID |
| `NEXTCLOUD_S3_SECRET_KEY` | — | Secret access key |
| `NEXTCLOUD_S3_MOUNT` | `/S3` | Điểm mount trong Nextcloud |
| `NEXTCLOUD_S3_REGION` | — | Region khi dùng Amazon S3 |
| `NEXTCLOUD_S3_HOSTNAME` | — | Endpoint khi dùng S3 không phải Amazon |
| `NEXTCLOUD_S3_PORT` | — | Cổng endpoint |
| `NEXTCLOUD_S3_USE_SSL` | `true` | Dùng HTTPS |
| `NEXTCLOUD_S3_PATH_STYLE` | `false` | Bật cho MinIO/R2 nếu cần `https://host/bucket` |

Lưu ý với S3 External:

- Bucket phải theo quy tắc AWS S3 (không dùng dấu `_`).
- Nếu không đặt biến S3, script vẫn bật app và bạn cấu hình trong giao diện sau.
- Chạy lại script với biến S3 sẽ tạo mount nếu mount point chưa tồn tại; mount
  đã có sẽ được giữ nguyên.

<a id="s3-primary-khac-gi"></a>

### S3 Primary Storage khác gì?

`install-nextcloud-s3.sh` không bật hoặc tạo mount qua `files_external`. Nó ghi
khối sau vào `config.php` trước khi chạy `nextcloud.manual-install`:

```php
'objectstore' => [
  'class' => '\\OC\\Files\\ObjectStore\\S3',
  // thông tin bucket, key, secret, region/hostname...
],
```

Vì vậy:

- **External**: dữ liệu Nextcloud chính vẫn ở local; S3 là thư mục ngoài,
  nhìn thấy trong `Files` theo mount point như `/S3`.
- **Primary**: dữ liệu file chính nằm trên S3; bucket phải **mới, hoàn toàn
  trống** và dành riêng cho instance Nextcloud đó.
- Không có chuyển đổi tại chỗ từ local hoặc S3 External sang S3 Primary. Cách
  duy nhất là cài instance mới với một bucket mới, rồi copy dữ liệu qua
  Nextcloud sang instance mới nếu cần.
- Bucket đã có file không thể dùng làm Primary. `files:scan` không tạo được
  metadata cho Primary, và `files_external:scan` chỉ dành cho External Storage.
  File có sẵn trong bucket phải được xử lý bằng quy trình khác (ví dụ mount
  External rồi copy qua Nextcloud), không phải bằng cách trỏ Primary vào bucket
  đó.

<a id="cau-hinh-khac"></a>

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

<a id="go-cai-dat"></a>

## Gỡ cài đặt (Snap)

Dùng script (khuyến nghị):

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh | bash
```

Mặc định script sẽ **export database + config trước khi gỡ**, sau đó gỡ snap,
xóa dữ liệu, xóa file thông tin đăng nhập và **đóng cổng HTTP đã mở lúc cài**;
nhập `UNINSTALL` để xác nhận.

Khi chạy tương tác, script hỏi chọn cách gỡ:

```text
1) Export database/config, gỡ snap, XÓA dữ liệu (mặc định)
2) Export database/config, gỡ snap, GIỮ dữ liệu
3) Không export, gỡ snap, XÓA dữ liệu
4) Hủy
```

Sau khi chọn, vẫn phải nhập `UNINSTALL`. Khi dùng `--yes` hoặc các flag bên dưới,
script bỏ qua menu và dùng đúng lựa chọn đã chỉ định.

Bản export được copy ra ngoài `/var/snap/nextcloud` để không bị purge xoá:

```text
~/nextcloud-backup-<timestamp>/
├── database.sql
├── config.php
└── apps/
```

Có thể chọn chỗ khác bằng `--export-dir`, miễn là **ngoài**
`/var/snap/nextcloud`. Script từ chối nếu thư mục đích nằm trong Snap:

```bash
--export-dir /mnt/backup/nextcloud
--export-dir /root/nc-backup
```

Mặc định script chạy `nextcloud.export` (app + database + config + data local),
rồi copy bản export ra ngoài. Bước này có thể lâu nếu data local lớn; log được
ghi đồng thời. Nếu export bị gián đoạn (Ctrl+C), script dừng trước khi gỡ và
in cảnh báo kiểm tra maintenance mode.

Với **S3 Primary**, object trên S3 không nằm trong export; bucket vẫn giữ
nguyên và có thể dùng lại bằng `nextcloud.import` (xem
[Đã có bucket Primary cũ thì sao?](#s3-primary-cu)).

Script tự đọc cổng HTTP từ Snap (`snap get nextcloud ports.http`) **trước khi
gỡ**, sau đó kiểm tra UFW và chỉ xoá đúng rule `ALLOW` của cổng đó, ví dụ
`sudo ufw delete allow 24081/tcp`. Script không tắt UFW và không đụng tới rule
SSH hay các rule khác.

```bash
# Giữ dữ liệu và file thông tin đăng nhập, chỉ gỡ snap (vẫn đóng cổng HTTP)
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh |
  bash -s -- --keep-data

# Bỏ qua export database/config (mặc định là có export)
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh |
  bash -s -- --no-export --yes

# Chọn thư mục nhận bản export
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh |
  bash -s -- --export-dir /mnt/backup --yes

# Không hỏi xác nhận
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh |
  bash -s -- --yes

# Chỉ xem kế hoạch, không thay đổi hệ thống
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh |
  bash -s -- --dry-run
```

Nếu Snap không còn để đọc cổng, chỉ định cổng cần đóng bằng biến môi trường:

```bash
NEXTCLOUD_UNINSTALL_HTTP_PORT=24081 \
  bash uninstall-nextcloud.sh --yes
```

Kiểm tra lại sau khi gỡ:

```bash
sudo ufw status numbered
```

Tổng kết của script luôn in dòng `Firewall` cho biết đã đóng cổng hay chưa. Nếu
chưa đóng được, script in lệnh cần chạy thủ công, và dòng `Export DB` cho biết
đường dẫn bản export.

> Export **không** chứa object trên S3. Nếu cần
> mang sang VM khác, xem
> [Chuyển Nextcloud sang máy chủ khác](#chuyen-may-khac) và dùng
> `nextcloud.import <thư-mục-export>`. Nếu export thất bại, script dừng trước khi
> gỡ; dùng `--no-export` nếu vẫn muốn bỏ qua.

<a id="go-cai-dat-lemp"></a>

## Gỡ cài đặt LEMP

Dùng `uninstall-nextcloud-lemp.sh` cho bản cài bằng `install-nextcloud-lemp.sh`:

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud-lemp.sh | bash
```

Script đọc `config.php` để lấy database, user database và thư mục dữ liệu, đọc
cổng từ `/etc/nginx/conf.d/nextcloud.conf`. Mặc định script sẽ:

- Export **database + config + cấu hình Nginx** trước khi gỡ.
- Xoá server block `/etc/nginx/conf.d/nextcloud.conf` và reload Nginx.
- Xoá cron `/etc/cron.d/nextcloud`.
- Xoá database và user database của Nextcloud.
- Xoá thư mục cài đặt (và thư mục dữ liệu nếu nằm ngoài).
- Xoá `~/nextcloud-credentials.txt`.
- Đóng cổng HTTP đã mở lúc cài trên UFW/firewalld.
- **Giữ** gói Nginx/PHP/MariaDB/Redis để không ảnh hưởng site khác.

Khi chạy tương tác, script hỏi chọn:

```text
1) Export database/config, gỡ Nextcloud, XÓA dữ liệu (mặc định)
2) Export database/config, gỡ Nextcloud, GIỮ dữ liệu
3) Không export, gỡ Nextcloud, XÓA dữ liệu
4) Hủy
```

Sau khi chọn, vẫn phải nhập `UNINSTALL`. Khi dùng `--yes` hoặc các flag bên dưới,
script bỏ qua menu và dùng đúng lựa chọn đã chỉ định.

Bản export mặc định nằm tại `~/nextcloud-backup-<timestamp>/`:

```text
database.sql          # dump database
config.php            # cấu hình Nextcloud
nginx-nextcloud.conf  # server block cũ
status.txt            # occ status
apps.txt              # danh sách app
RESTORE.txt           # hướng dẫn khôi phục
```

Chọn chỗ khác bằng `--export-dir`, miễn là **ngoài** thư mục cài đặt và thư mục
dữ liệu. Script từ chối nếu đích export nằm trong vùng sẽ bị xoá:

```bash
--export-dir /mnt/backup/nextcloud
--export-dir /root/nc-backup
```

```bash
# Giữ dữ liệu và file thông tin đăng nhập
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud-lemp.sh |
  bash -s -- --keep-data

# Bỏ qua export database/config
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud-lemp.sh |
  bash -s -- --no-export --yes

# Gỡ thêm gói Nginx + PHP-FPM (MariaDB/Redis vẫn giữ)
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud-lemp.sh |
  bash -s -- --remove-packages --yes

# Chỉ xem kế hoạch, không thay đổi hệ thống
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud-lemp.sh |
  bash -s -- --dry-run
```

Nếu cấu hình Nginx đã mất trước khi gỡ, chỉ định cổng cần đóng:

```bash
NEXTCLOUD_UNINSTALL_HTTP_PORT=21981 bash uninstall-nextcloud-lemp.sh --yes
```

Biến môi trường tương đương:

| Biến | Mặc định | Ý nghĩa |
|---|---|---|
| `NEXTCLOUD_UNINSTALL_KEEP_DATA` | `0` | `1` để giữ dữ liệu và credentials |
| `NEXTCLOUD_UNINSTALL_EXPORT` | `1` | `0` để bỏ qua export |
| `NEXTCLOUD_UNINSTALL_EXPORT_DIR` | `~/nextcloud-backup-<timestamp>` | Thư mục nhận export |
| `NEXTCLOUD_UNINSTALL_REMOVE_PACKAGES` | `0` | `1` để gỡ Nginx + PHP-FPM |
| `NEXTCLOUD_UNINSTALL_YES` | `0` | `1` để không hỏi xác nhận |
| `NEXTCLOUD_UNINSTALL_DRY_RUN` | `0` | `1` để chỉ xem kế hoạch |
| `NEXTCLOUD_UNINSTALL_HTTP_PORT` | đọc từ Nginx | Cổng cần đóng trên firewall |
| `NEXTCLOUD_LEMP_DIR` | `/var/www/nextcloud` | Thư mục cài đặt |
| `NEXTCLOUD_LEMP_DATA_DIR` | `<dir>/data` | Thư mục dữ liệu |
| `NEXTCLOUD_LEMP_DB_NAME` | đọc từ `config.php` | Tên database |
| `NEXTCLOUD_LEMP_DB_USER` | đọc từ `config.php` | User database |

Khi export thất bại, script dừng **trước khi gỡ** và in nguyên output lỗi của
`mariadb-dump`/`mysqldump`; dùng `--no-export` nếu vẫn muốn bỏ qua export.
Nếu export bị gián đoạn, script cảnh báo kiểm tra maintenance mode:

```bash
sudo -u www-data php /var/www/nextcloud/occ maintenance:mode --off
```

> `--remove-packages` không gỡ MariaDB/Redis vì hai dịch vụ này có thể đang chứa
> database của ứng dụng khác. Muốn gỡ hoàn toàn, chạy thủ công:
>
> ```bash
> # Debian/Ubuntu
> sudo apt-get purge -y mariadb-server redis-server
> # CentOS/Alma/Rocky
> sudo dnf remove -y mariadb-server redis
> ```

<a id="chuyen-may-khac"></a>

## Chuyển Nextcloud sang máy chủ khác

Quy trình dùng `nextcloud.export` / `nextcloud.import` của Snap với tùy chọn mặc
định. Với S3 Primary, object nằm trên S3 nên không nằm trong bản export.

### 1. Chuẩn bị

- Cùng channel/phiên bản Snap ở máy cũ và máy mới.
- Máy mới truy cập được endpoint S3 (nếu dùng S3 Primary).
- Đủ dung lượng cho bản export.

### 2. Trên máy cũ: export

```bash
sudo nextcloud.export
```

Lấy thư mục vừa tạo:

```bash
sudo ls -1dt /var/snap/nextcloud/common/backups/* | head -n 1
```

Đóng gói và chuyển sang máy mới:

```bash
LATEST="$(sudo ls -1dt /var/snap/nextcloud/common/backups/* | head -n 1)"
sudo tar -C /var/snap/nextcloud/common/backups \
  -czf /tmp/nextcloud-export.tar.gz "$(basename "$LATEST")"
scp /tmp/nextcloud-export.tar.gz user@may-moi:/tmp/
```

Ngay sau khi export xong, dừng instance cũ:

```bash
sudo snap stop nextcloud
```

Với S3 Primary, việc này tránh hai máy cùng ghi vào một bucket.

### 3. Trên máy mới: cài Snap

```bash
sudo snap install nextcloud
```

Không chạy installer, không mở trang setup, không tạo admin mới.

### 4. Import

```bash
sudo mkdir -p /var/snap/nextcloud/common/restore
sudo tar -C /var/snap/nextcloud/common/restore \
  --strip-components=1 -xzf /tmp/nextcloud-export.tar.gz
sudo chown -R root:root /var/snap/nextcloud/common/restore
sudo chmod 750 /var/snap/nextcloud/common/restore

sudo ls -la /var/snap/nextcloud/common/restore   # phải có database.sql, config.php
```

Import:

```bash
sudo nextcloud.import /var/snap/nextcloud/common/restore
```

`nextcloud.import` nhận **thư mục**, không nhận file nén, và đường dẫn phải nằm
trong `/var/snap/nextcloud/common` hoặc `current`.

### 5. Cấu hình lại phần ngoài bản export

```bash
sudo snap set nextcloud ports.http=24081
sudo snap restart nextcloud.apache
sudo ufw allow 24081/tcp

# Thay bằng IP/domain THẬT của máy mới, không kèm http:// hay :port
sudo nextcloud.occ config:system:set trusted_domains 2 --value=203.0.113.10
sudo nextcloud.occ config:system:get trusted_domains

sudo nextcloud.occ config:system:set overwrite.cli.url \
  --value=http://203.0.113.10:24081
```

Nếu chưa rõ index nào trống, xem danh sách trước rồi chọn index lớn hơn:

```bash
sudo nextcloud.occ config:system:get trusted_domains
```

### 6. Kiểm tra

```bash
sudo nextcloud.occ status
sudo nextcloud.occ user:list
sudo nextcloud.occ files:object:list
```

Với S3 Primary, `occ files:scan --all` báo `0` là bình thường (scanner rỗng).
Kiểm tra database thật sự có file:

```bash
sudo nextcloud.mysql-client -e \
  "SELECT COUNT(*) AS files FROM nextcloud.oc_filecache WHERE path LIKE 'files/%';"
```

Mở `http://203.0.113.10:24081` (thay bằng IP thật) và đăng nhập bằng tài khoản cũ.

### 7. Nếu quên mật khẩu admin

```bash
sudo nextcloud.occ user:list
sudo nextcloud.occ user:resetpassword admin
```

Không tương tác:

```bash
OC_PASS='MatKhauMoiManh123' \
  sudo -E nextcloud.occ user:resetpassword --password-from-env admin
```

### 8. Chỉ gỡ máy cũ sau khi xác nhận

Chạy vài ngày trên máy mới, kiểm tra file/share, rồi mới gỡ máy cũ. Giữ bản
export ở nơi khác cho tới khi chắc chắn.

### Lỗi thường gặp

| Hiện tượng | Nguyên nhân / cách xử lý |
|---|---|
| `Truy cập qua tên miền không đáng tin` | `trusted_domains` còn IP cũ hoặc bị đặt thành placeholder `IP-MOI`. Đặt lại bằng IP thật, không kèm cổng |
| `files:scan --all` báo 0 với S3 | Bình thường; kiểm tra `oc_filecache` hoặc đăng nhập web |
| `Missing parameter <backup dir>` | Truyền thư mục export, không truyền file `.tar.gz` |
| `Unable to import database` | `database.sql` rỗng/hỏng hoặc thiếu dung lượng |
| Import xong nhưng không thấy file | Bản export thiếu `-b`, hoặc import nhầm thư mục; kiểm tra `oc_filecache` |
| Không đăng nhập được | Dùng `occ user:list`, sau đó `occ user:resetpassword` |
| Máy mới không mở được file S3 | Sai endpoint/quyền S3; kiểm tra `config.php` và kết nối mạng |

### Lưu ý

- `nextcloud.export` không chứa object S3, không chứa `snap set` (cổng HTTP),
  rule UFW hay chứng chỉ HTTPS.
- `nextcloud.import` thay database và `config.php` hiện có bằng bản backup.
- Chỉ một máy được dùng bucket S3 tại một thời điểm.
- Nếu không có SSH, dùng web console của nhà cung cấp cho cả hai máy.

## Truy cập qua Cloudflare: trang đăng nhập không hiện đầy đủ

Nếu tên miền Nextcloud được proxy qua Cloudflare và trang chỉ hiện logo, hình nền
nhưng không hiện form đăng nhập, **Rocket Loader** có thể đang can thiệp vào
JavaScript và xung đột với Content Security Policy (CSP) của Nextcloud. Đây là
một nguyên nhân cần kiểm tra, không phải kết luận cho mọi lỗi tương tự.

1. Mở Developer Tools của trình duyệt, xem **Console** và **Network** để tìm lỗi
   CSP hoặc JavaScript bị chặn, tải lỗi.
2. Trong Cloudflare Dashboard, chọn website → **Speed** → **Optimization** →
   **Content Optimization**, tắt **Rocket Loader**. Vị trí mục có thể khác tùy
   giao diện Cloudflare.
3. Tải lại trang bằng cửa sổ riêng tư hoặc xóa cache trình duyệt và Cloudflare
   nếu cần, rồi kiểm tra lại form đăng nhập.
4. Nếu vẫn lỗi, kiểm tra các thông báo Console/Network khác, cấu hình HTTPS,
   reverse proxy và `trusted_domains` của Nextcloud. Không nên nới lỏng hoặc tắt
   CSP chỉ để khắc phục hiện tượng này.

<a id="bien-moi-truong"></a>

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

Biến S3 được liệt kê trong mục **Kết nối S3** ở trên.

<a id="luu-y"></a>

## Lưu ý

- Nextcloud Snap tự động cập nhật theo kênh stable.
- Dữ liệu và cấu hình nằm trong `/var/snap/nextcloud/`.
- Nên backup cả database lẫn thư mục dữ liệu. Snap có sẵn
  `sudo nextcloud.export` và `sudo nextcloud.import` để hỗ trợ. Với S3 Primary,
  export chỉ chứa database/config chứ không chứa object trên S3; xem
  [Đã có bucket Primary cũ thì sao?](#s3-primary-cu).
- Script có thể chạy lại: nếu Nextcloud đã cài, script giữ nguyên tài khoản và
  chỉ bổ sung trusted domain còn thiếu.
- App `files_external` được bật sẵn; nếu không dùng, tắt bằng
  `sudo nextcloud.occ app:disable files_external`.
- Thông tin S3 chỉ dùng khi tạo mount, không được ghi vào file credentials.
- Biến S3 (`bucket`, `key`, `secret`, `port`, `hostname`, `mount`) được kiểm
  tra trước khi cài snap để tránh cài xong mới báo lỗi.
- Cả hai installer tự mở cổng HTTP trên UFW nếu UFW đã được cài. Script không
  tự bật UFW và không làm gián đoạn SSH; nếu chưa mở được, tổng kết in lệnh
  `sudo ufw allow <cổng>/tcp` để chạy thủ công.
- Với S3 primary, script sao lưu `config.php` thành
  `config.php.bak.<timestamp>` trước khi thêm `objectstore`, và đọc/ghi file
  qua `sudo` nên vẫn chạy được bằng user thường.
- S3 primary được test kết nối và quyền ghi (`HeadBucket`, `PutObject`,
  `DeleteObject`) trước khi tạo admin. Nếu test thất bại, `config.php` vẫn được
  giữ để sửa và chạy lại.
- Tài khoản S3 cần quyền `HeadBucket`, `PutObject`, `DeleteObject`; nếu bật
  autocreate thì cần thêm quyền tạo bucket.
- Primary Storage **chỉ dùng bucket mới, hoàn toàn trống**. Script kiểm tra bucket
  bằng `ListObjectsV2` và từ chối nếu đã có bất kỳ object nào. Tên file/thư mục
  của Primary chỉ nằm trong database Nextcloud, nên file có sẵn trong bucket
  không thể được import.
- Region có thể để trống; khi đó Nextcloud dùng mặc định `eu-west-1`. Nếu bạn
  nhập region, script dùng `GetBucketLocation` để kiểm tra và báo nếu lệch.
- Script thêm `request_checksum_calculation` và `response_checksum_validation`
  bằng `when_required` để tương thích Ceph RGW/Long Vân.
- Nextcloud Snap cần systemd; script từ chối chạy trong container/WSL không có
  systemd.

<a id="log"></a>

## Log

- Cài đặt S3 external, user thường: `~/.local/state/nextcloud-installer/`
- Cài đặt S3 external, root: `/var/log/nextcloud-installer/`
- Cài đặt S3 primary, user thường: `~/.local/state/nextcloud-s3-installer/`
- Cài đặt S3 primary, root: `/var/log/nextcloud-s3-installer/`
- Cài đặt LEMP, user thường: `~/.local/state/nextcloud-lemp-installer/`
- Cài đặt LEMP, root: `/var/log/nextcloud-lemp-installer/`
- Gỡ cài đặt Snap, user thường: `~/.local/state/nextcloud-uninstaller/`
- Gỡ cài đặt Snap, root: `/var/log/nextcloud-uninstaller/`
- Gỡ cài đặt LEMP, user thường: `~/.local/state/nextcloud-lemp-uninstaller/`
- Gỡ cài đặt LEMP, root: `/var/log/nextcloud-lemp-uninstaller/`

`uninstall-nextcloud.sh` tự đóng cổng HTTP của Nextcloud trên UFW nếu installer
đã mở lúc cài. Script chỉ xoá rule khớp đúng cổng đọc từ Snap (hoặc từ
`NEXTCLOUD_UNINSTALL_HTTP_PORT`), không tắt UFW và không đụng rule SSH.
`uninstall-nextcloud-lemp.sh` làm tương tự với UFW/firewalld cho bản LEMP và
đọc cổng từ `/etc/nginx/conf.d/nextcloud.conf`.

Mỗi lần chạy tạo một file log mới. Mỗi thư mục cũng có `latest.log` trỏ tới
lần chạy gần nhất, nên dùng `tail -F` để luôn thấy log mới thay vì mở lại file
cũ:

```bash
# User thường
tail -F ~/.local/state/nextcloud-uninstaller/latest.log

# Root
sudo tail -F /var/log/nextcloud-uninstaller/latest.log
```

Khi lỗi, script in bước thất bại, mã thoát, đường dẫn log và gợi ý khắc phục
cho các lỗi thường gặp (snapd chưa seed, cổng HTTP bận, hết dung lượng, DNS,
thiếu RAM).
