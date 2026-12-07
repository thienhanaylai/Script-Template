# Nextcloud Snap — Ubuntu Quick Installer

Script cài **Nextcloud** theo cách đơn giản nhất trên Ubuntu bằng Snap chính
thức. Có hai kiểu lưu trữ S3 riêng biệt; hãy chọn đúng file bên dưới.

## Chọn đúng loại S3

| File cài | Loại lưu trữ | Dữ liệu chính | Cách Nextcloud dùng S3 |
|---|---|---|---|
| `install-nextcloud.sh` | **S3 External Storage** (tùy chọn) | Local: `/var/snap/nextcloud/common/nextcloud/data` | S3 xuất hiện như một mount ngoài, qua app `files_external` |
| `install-nextcloud-s3.sh` | **S3 Primary Storage** | S3 | S3 được ghi vào `objectstore` trước khi tạo admin; không phải mount ngoài |
| `migrate-s3-external-to-primary.sh` | **Chuyển đổi** | S3 Primary | Chuyển instance local + S3 External hiện có sang `objectstore` |

> Không dùng `install-nextcloud-s3.sh` cho instance đã có dữ liệu. Primary
> Storage phải được chọn ngay từ lúc cài mới.

## Yêu cầu

- Ubuntu **22.04 / 24.04 / 26.04** (64-bit).
- Quyền `root` hoặc user có `sudo`.
- RAM tối thiểu khoảng **1 GB** (nên 2 GB nếu dùng nhiều app).
- Cổng HTTP ngẫu nhiên chưa bị chiếm; cổng 80 chỉ dùng khi đặt
  `NEXTCLOUD_RANDOM_PORT=0`; 443 nếu bật HTTPS.
- Dung lượng trống trên `/var` tối thiểu **2 GB** (nên 10 GB trở lên).

Script tự cài `snapd` nếu máy chưa có.

### Ma trận tương thích Linux — kiểm tra ngày 2026-12-07

Hai file `install-nextcloud.sh` và `install-nextcloud-s3.sh` **không phải
installer cho mọi Linux image**. Cả hai script hiện:

- chỉ chấp nhận chính xác `ID=ubuntu` trong `/etc/os-release`;
- cài `snapd` thiếu bằng `apt-get`;
- yêu cầu hệ thống đang boot với `systemd`;
- chỉ chấp nhận `x86_64`/`amd64` hoặc `aarch64`/`arm64`;
- dùng các đường dẫn và service của Nextcloud Snap.

| Linux image / phiên bản | Trạng thái với hai installer Nextcloud | Ghi chú |
|---|---|---|
| Ubuntu 22.04 / 24.04 / 26.04 64-bit | Có thể dùng theo thiết kế; chỉ Ubuntu image hiện tại đã được test | Cần `systemd`, `sudo`/root, `/var` đủ chỗ và snapd hoạt động |
| Ubuntu 20.04 trở xuống | Không ghi nhận hỗ trợ cho repository này | Snap Store có thể còn hỗ trợ một số bản cũ, nhưng script không kiểm tra/không test các bản đó |
| Debian 12 / 13 | Không dùng trực tiếp | Script dừng vì `ID=debian`, dù Debian có thể cài snapd thủ công |
| Fedora, RHEL, Rocky, AlmaLinux | Không dùng trực tiếp | Script dừng vì không phải Ubuntu; không có nhánh cài snapd bằng `dnf`/`yum` |
| Arch, Manjaro, openSUSE | Không dùng trực tiếp | Script dừng trước khi cài; Snap Store có tài liệu riêng nhưng wrapper này không hỗ trợ |
| Linux Mint, Pop!_OS, elementary, KDE neon và Ubuntu derivative khác | Không dùng trực tiếp | Nhiều bản dùng `ID` riêng, không vượt qua kiểm tra `ID=ubuntu` |
| Raspberry Pi OS 64-bit | Không dùng trực tiếp | Snap có thể có hướng dẫn riêng, nhưng script hiện không nhận `ID=raspbian` |
| Alpine, container, WSL không có systemd đầy đủ | Không dùng | Không đáp ứng đồng thời kiểm tra distro/systemd của script |
| ARM 32-bit, i386 và kiến trúc khác | Không hỗ trợ | Script tự từ chối; chỉ giữ x86_64/ARM64 |

Đây là ma trận theo mã script và tài liệu upstream, **không phải test thật trên
từng image**. Hiện mới có kiểm thử thực tế trên Ubuntu; chưa được phép gọi
Debian/Fedora/Arch/Raspberry Pi OS là “đã hỗ trợ” cho hai installer này.

Trang Snap Store của Nextcloud có hướng dẫn cho nhiều distro hơn, nhưng điều đó
chỉ xác nhận Snap có thể được cài theo cách riêng. Nó không làm cho hai script
này tương thích với các distro đó, vì script còn có guard Ubuntu, `apt-get`,
`systemd` và đường dẫn Snap riêng. Nếu cần Debian/Fedora/Arch/openSUSE, hãy
cài `snapd` theo tài liệu distro, cài `nextcloud` thủ công rồi cấu hình theo
tài liệu Snap; không chạy hai installer này như thể chúng đã được hỗ trợ.

Nguồn đối chiếu:

- [Nextcloud Snap README](https://github.com/nextcloud-snap/nextcloud-snap)
- [Nextcloud Snap trên Snap Store](https://snapcraft.io/nextcloud)
- [Nextcloud Snap port configuration](https://github.com/nextcloud-snap/nextcloud-snap/wiki/Port-configuration)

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

## Cài mặc định — S3 External Storage tùy chọn

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud.sh | bash
```

## Cài với S3 làm Primary Storage

Dùng file riêng `install-nextcloud-s3.sh`. Toàn bộ file người dùng chính được
lưu trên S3 thay vì ổ đĩa local. Đây là **Primary Storage**, không phải
`files_external`.

> Chỉ dùng cho instance **mới**. Không thêm primary storage vào instance đã có
> dữ liệu vì sẽ làm file cũ không truy cập được.

> Có thể dùng bucket có sẵn nếu đặt **Object prefix** riêng, ví dụ
> `nextcloud/`. Dữ liệu Nextcloud sẽ nằm dưới prefix đó, không đụng Joomla,
> WordPress hoặc backup. Bucket mới/trống thì giữ mặc định `urn:oid:`.

### Cách 1 — nhập cấu hình khi cài (mặc định)

```bash
curl -fsSL --proto '=https' --tlsv1.2 https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-s3.sh | bash
```

Khi chưa có đủ biến `NEXTCLOUD_S3_*`, script mở terminal và hỏi từng phần:

1. **Loại S3 trước**: Amazon S3 hoặc S3 compatible (MinIO/Ceph/R2/khác).
2. Amazon: region. S3 compatible: API endpoint, region tùy chọn, HTTPS, port.
3. Bucket S3.
4. Object prefix: `urn:oid:` cho bucket mới/trống, hoặc prefix riêng như
   `nextcloud/` khi dùng bucket có sẵn.
5. Access key.
6. Secret key (hiển thị khi nhập trên terminal, không ghi vào log).
7. Addressing model: path-style hoặc virtual-hosted, kèm ví dụ URL thật.
8. Signature version: v4 (khuyến nghị) hoặc v2 (legacy).
9. Tự tạo bucket nếu chưa có.

Với S3 compatible, API endpoint có thể nhập đầy đủ như
`https://s3.example.com:9000`; script tự tách host, port và HTTPS. Nhập hostname
gốc, không gồm tên bucket.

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

Ví dụ với endpoint `https://s3-hn1-api.longvan.vn` và bucket `ngogiabao-test`:

```text
Path-style (Y):
  https://s3-hn1-api.longvan.vn/ngogiabao-test/<object>

Virtual-hosted (N):
  https://ngogiabao-test.s3-hn1-api.longvan.vn/<object>
```

Với Long Vân, chọn:

```text
API endpoint : https://s3-hn1-api.longvan.vn
Bucket       : ngogiabao-test   # bucket có sẵn
Object prefix: nextcloud/       # tách dữ liệu Nextcloud khỏi Joomla/WordPress
Region       : HN (hoặc để trống)
Port         : 443
HTTPS        : Y
Path-style   : Y
Signature    : v4 (hoặc v2 nếu S3 Browser/provider đang dùng v2)
```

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
        'bucket' => 'ngogiabao-test',
        'objectPrefix' => 'nextcloud/',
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
| `NEXTCLOUD_S3_OBJECT_PREFIX` | `urn:oid:` | Prefix object; dùng `nextcloud/` khi bucket có sẵn |
| `NEXTCLOUD_S3_SIGNATURE` | `v4` | Kiểu chữ ký S3: `v4` hoặc `v2` |
| `NEXTCLOUD_S3_NONINTERACTIVE` | `0` | Đặt `1` để không hỏi tương tác |

Khi hỏi tương tác và chọn S3 compatible (MinIO/Ceph/R2), script mặc định bật
path-style; chọn `n` nếu provider của bạn không cần. Chọn chữ ký `v2` sẽ thêm
`'legacy_auth' => true` vào `config.php`; dùng `v2` khi provider hoặc S3 Browser
đang dùng v2, nếu không rõ thì chọn v4.

Script sẽ **từ chối** chạy nếu Nextcloud đã được cài, để tránh làm hỏng dữ liệu.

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

## Kết quả của `install-nextcloud.sh` (S3 External)

Sau khi chạy xong, script in:

- Địa chỉ truy cập: `http://<IP-máy-chủ>` hoặc kèm `:port` nếu không dùng cổng 80
- Tài khoản admin và mật khẩu (chỉ hiện một lần)
- Đường dẫn file lưu thông tin đăng nhập
- Thư mục dữ liệu: `/var/snap/nextcloud/common/nextcloud/data`
- Tổng thời gian và thời gian của từng bước: dưới 1 giây là `ms`, từ 1 giây
  trở lên làm tròn dạng `x.xs`
- Trạng thái External Storage và mount S3 (nếu có)
- Lệnh xem lại log cài đặt
- Bước lỗi, mã thoát và gợi ý khắc phục nếu cài thất bại

Tiến độ cài Snap được hiển thị trực tiếp trong lúc chạy và đồng thời ghi vào
file log.

Với `install-nextcloud-s3.sh`, phần tổng kết sẽ ghi rõ `S3 primary
(objectstore)` và bucket S3; không có dòng `S3 external` vì script này không
dùng `files_external`.

## Cấu hình sau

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

### Thêm domain

```bash
sudo nextcloud.occ config:system:set trusted_domains 2 --value=cloud.example.com
sudo nextcloud.occ config:system:set overwrite.cli.url --value=https://cloud.example.com
```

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
- **Primary**: dữ liệu file chính nằm trên S3; bucket phải dành riêng cho
  instance Nextcloud đó và không được dùng chung với instance khác.
- Không chuyển một instance đang có dữ liệu sang Primary Storage bằng cách
  sửa `config.php` thủ công. Dùng script migration bên dưới để có backup,
  maintenance mode và chuyển cache/file theo đúng storage API.

### Chuyển từ S3 External sang S3 Primary

Dùng script riêng:

```bash
curl -fsSL --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/migrate-s3-external-to-primary.sh |
  bash -s -- --dry-run
```

Script này dành cho instance đã cài bằng `install-nextcloud.sh`, trong đó mount
S3 được tạo global tại `/S3`. Nó thực hiện:

1. Backup bằng `nextcloud.export` và sao lưu `config.php`.
2. Bật maintenance mode.
3. Chuyển các cây `files`, `files_versions`, `files_trashbin` và `uploads` từ
   local primary sang S3 primary.
4. Chép nội dung mount global `/S3` vào thư mục `/S3` của
   `NEXTCLOUD_MIGRATION_OWNER_USER` (mặc định `admin`).
5. Xóa cấu hình mount `files_external`, nhưng **không xóa object nguồn S3**.

Sau khi dry-run đạt, chạy với cấu hình S3 đích:

```bash
sudo env \
  NEXTCLOUD_S3_BUCKET='nextcloud-primary' \
  NEXTCLOUD_S3_ACCESS_KEY='ACCESS_KEY_ID' \
  NEXTCLOUD_S3_SECRET_KEY='SECRET_ACCESS_KEY' \
  NEXTCLOUD_S3_HOSTNAME='s3.example.com' \
  NEXTCLOUD_S3_REGION='HN' \
  NEXTCLOUD_S3_PORT='443' \
  NEXTCLOUD_S3_USE_SSL='true' \
  NEXTCLOUD_S3_PATH_STYLE='true' \
  NEXTCLOUD_S3_SIGNATURE='v2' \
  NEXTCLOUD_MIGRATION_OWNER_USER='admin' \
  bash migrate-s3-external-to-primary.sh --apply --yes
```

Có thể chỉ định thư mục backup riêng:

```bash
NEXTCLOUD_MIGRATION_BACKUP_DIR=/mnt/backup/nextcloud-migration
```

> Không chạy đồng thời người dùng upload/chỉnh sửa file. Nếu lỗi sau khi
> migration đã bắt đầu, script giữ maintenance mode để bảo vệ dữ liệu; khôi
> phục theo backup được in trong log. Object cũ của S3 External được giữ lại
> để kiểm tra và dọn thủ công sau khi xác nhận migration thành công.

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

Biến S3 được liệt kê trong mục **Kết nối S3** ở trên.

## Lưu ý

- Nextcloud Snap tự động cập nhật theo kênh stable.
- Dữ liệu và cấu hình nằm trong `/var/snap/nextcloud/`.
- Nên backup cả database lẫn thư mục dữ liệu. Snap có sẵn
  `sudo nextcloud.export` và `sudo nextcloud.import` để hỗ trợ.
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
- Primary Storage có thể dùng bucket có sẵn nếu đặt `objectPrefix` riêng, ví dụ
  `nextcloud/`. Script chỉ kiểm tra object dưới prefix đó; bucket mới/trống thì
  giữ mặc định `urn:oid:`.
- Region có thể để trống; khi đó Nextcloud dùng mặc định `eu-west-1`. Nếu bạn
  nhập region, script dùng `GetBucketLocation` để kiểm tra và báo nếu lệch.
- Script thêm `request_checksum_calculation` và `response_checksum_validation`
  bằng `when_required` để tương thích Ceph RGW/Long Vân.
- Nextcloud Snap cần systemd; script từ chối chạy trong container/WSL không có
  systemd.

## Log

- Cài đặt S3 external, user thường: `~/.local/state/nextcloud-installer/`
- Cài đặt S3 external, root: `/var/log/nextcloud-installer/`
- Cài đặt S3 primary, user thường: `~/.local/state/nextcloud-s3-installer/`
- Cài đặt S3 primary, root: `/var/log/nextcloud-s3-installer/`
- Gỡ cài đặt, user thường: `~/.local/state/nextcloud-uninstaller/`
- Gỡ cài đặt, root: `/var/log/nextcloud-uninstaller/`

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
