#!/usr/bin/env bash
#
# Cài Nextcloud Snap với S3 làm PRIMARY STORAGE (objectstore).
# Đây không phải External Storage: toàn bộ file người dùng chính được lưu trên S3.
# Không truyền thông tin S3: script ghi cấu hình mẫu và chờ cấu hình sau.
# Truyền đủ biến S3: script ghi cấu hình, tạo admin và hoàn tất luôn.
# Chạy lại sau khi sửa config.php mẫu: tự tạo admin với mật khẩu ngẫu nhiên.
#
#   curl -fsSL --proto '=https' --tlsv1.2 \
#     https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-s3.sh | bash
#

# Dừng khi lệnh lỗi, biến trống hoặc pipeline lỗi; ERR trap áp dụng cả trong hàm.
set -Eeuo pipefail

# ===== 1. Cấu hình mặc định =====
# Lấy epoch theo mili-giây để các bước nhanh không còn hiển thị 0s.
now_ms() {
  local value
  value="$(date +%s%3N 2>/dev/null || true)"
  if [[ "$value" =~ ^[0-9]+$ ]]; then
    printf '%s' "$value"
  else
    printf '%s000' "$(date +%s)"
  fi
}

# Hiển thị ms dưới 1 giây; từ 1 giây trở lên làm tròn thành x.xs.
format_duration() {
  local ms="$1" tenths
  if ((ms < 1000)); then
    printf '%sms' "$ms"
    return
  fi
  tenths=$(( (ms + 50) / 100 ))
  printf '%d.%ds' "$((tenths / 10))" "$((tenths % 10))"
}

STARTED_AT="$(now_ms)"
ADMIN_USER="${NEXTCLOUD_ADMIN_USER:-admin}"
ADMIN_PASS="${NEXTCLOUD_ADMIN_PASS:-}"
MIN_FREE_MB=2048
WARN_MEMORY_MB=1024
CONFIG_PHP="/var/snap/nextcloud/current/nextcloud/config/config.php"

# Trạng thái dùng chung cho log, báo cáo và chẩn đoán lỗi.
LOG_FILE=""
LOG_LATEST=""
LAST_STEP="Khởi tạo"
LAST_ERROR=""
SERVER_IP=""
NC_VERSION=""
# installed = vừa ghi S3 từ biến môi trường; configured = đọc objectstore có sẵn;
# pending = còn giá trị CHANGE_ME, chờ người dùng sửa config.php.
S3_MODE=""
S3_ENV_READY=0
S3_BUCKET=""
S3_KEY=""
S3_SECRET=""
S3_HOSTNAME=""
S3_REGION=""
S3_PORT=""
S3_USE_SSL="true"
S3_PATH_STYLE="false"
S3_AUTOCREATE="true"
CRED_FILE=""
STEP_START=0
STEP_TIMES=()

# ===== 2. Ghi log và báo lỗi =====
# In một dòng log có thời gian, cấp độ và nội dung.
log() {
  local level="$1"
  shift
  printf '[%s] [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S.%3N')" "$level" "$*"
}

# Ghi lý do lỗi rồi dừng script; trap EXIT sẽ in báo cáo cuối.
die() {
  [[ -n "$LAST_ERROR" ]] || LAST_ERROR="$*"
  log "ERROR" "$*"
  exit 1
}

# Tạo file log riêng và nhân đôi output ra màn hình lẫn file.
init_logging() {
  local dir
  if [[ "$EUID" -eq 0 ]]; then
    dir="/var/log/nextcloud-s3-installer"
  else
    dir="${XDG_STATE_HOME:-$HOME/.local/state}/nextcloud-s3-installer"
  fi

  umask 077
  mkdir -p "$dir" || {
    printf 'Không tạo được thư mục log: %s\n' "$dir" >&2
    exit 1
  }
  LOG_FILE="$dir/install-$(date '+%Y%m%d-%H%M%S')-$$.log"
  touch "$LOG_FILE" || {
    printf 'Không tạo được file log: %s\n' "$LOG_FILE" >&2
    exit 1
  }

  # latest.log luôn trỏ tới lần chạy mới nhất để không phải mở lại file cũ.
  LOG_LATEST="$dir/latest.log"
  ln -sfn "$(basename "$LOG_FILE")" "$LOG_LATEST" 2>/dev/null || true

  exec > >(tee -a "$LOG_FILE") 2>&1
}

# ===== 3. Kiểm tra môi trường =====
# Đọc ID bản phân phối từ /etc/os-release.
os_id() {
  if [[ -r /etc/os-release ]]; then
    (
      # shellcheck disable=SC1091
      source /etc/os-release
      printf '%s' "${ID:-unknown}"
    )
  else
    printf 'unknown'
  fi
}

# Lấy tên bản phân phối để hiển thị trong báo cáo.
os_name() {
  if [[ -r /etc/os-release ]]; then
    (
      # shellcheck disable=SC1091
      source /etc/os-release
      printf '%s' "${PRETTY_NAME:-${NAME:-Linux}}"
    )
  else
    uname -s
  fi
}

# Snap Nextcloud đã được cài hay chưa.
snap_installed() {
  command -v snap >/dev/null 2>&1 && snap list nextcloud >/dev/null 2>&1
}

# Kiểm tra cổng TCP đã có tiến trình lắng nghe hay chưa.
port_in_use() {
  command -v ss >/dev/null 2>&1 || return 1
  [[ -n "$(ss -ltnH "sport = :$1" 2>/dev/null)" ]]
}

# Dừng nếu filesystem chứa đường dẫn không đủ MIN_FREE_MB.
check_space() {
  local label="$1" mb
  mb="$(df -Pk "$2" 2>/dev/null | awk 'NR == 2 { print int($4 / 1024) }')"
  [[ "$mb" =~ ^[0-9]+$ ]] || {
    log "WARN" "Không đọc được dung lượng trống của ${label}."
    return 0
  }
  ((mb >= MIN_FREE_MB)) || die "${label} chỉ còn ${mb} MB; cần tối thiểu ${MIN_FREE_MB} MB."
  log "INFO" "Dung lượng trống ${label}: ${mb} MB"
}

# Kiểm tra sớm các điều kiện có thể làm hỏng quá trình cài.
preflight_environment() {
  local arch mem swap total

  [[ "$(os_id)" == ubuntu ]] ||
    die "Script này dành cho Ubuntu (Nextcloud Snap chính thức hỗ trợ Ubuntu)."
  [[ -d /run/systemd/system ]] ||
    die "Nextcloud Snap cần systemd; không chạy được trong container/WSL thiếu systemd."
  [[ -n "${HOME:-}" && -d "$HOME" && -w "$HOME" ]] ||
    die "HOME không hợp lệ hoặc không ghi được: ${HOME:-<trống>}."

  if [[ "$EUID" -ne 0 ]] && ! command -v sudo >/dev/null 2>&1; then
    die "Cần chạy bằng root hoặc có sudo."
  fi

  arch="$(uname -m)"
  case "$arch" in
    x86_64 | amd64 | aarch64 | arm64) log "INFO" "Kiến trúc: $arch" ;;
    *) die "Kiến trúc $arch chưa được Nextcloud Snap hỗ trợ." ;;
  esac

  check_space "hệ thống (/var)" /var
  [[ -d /var/snap ]] && check_space "dữ liệu snap (/var/snap)" /var/snap

  if [[ -r /proc/meminfo ]]; then
    mem="$(awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo)"
    swap="$(awk '/^SwapFree:/ { print int($2 / 1024) }' /proc/meminfo)"
    total=$(( ${mem:-0} + ${swap:-0} ))
    if ((total >= WARN_MEMORY_MB)); then
      log "INFO" "RAM khả dụng + swap: khoảng ${total} MB."
    else
      log "WARN" "RAM + swap chỉ khoảng ${total} MB; nên thêm swap trước khi dùng thật."
    fi
  fi

  if ! snap_installed && port_in_use 80; then
    die "Cổng 80 đang được dùng bởi dịch vụ khác. Dừng Apache/Nginx cũ rồi chạy lại."
  fi

  [[ "$ADMIN_USER" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]*$ ]] ||
    die "NEXTCLOUD_ADMIN_USER không hợp lệ: $ADMIN_USER."
  if [[ -n "$ADMIN_PASS" && ${#ADMIN_PASS} -lt 8 ]]; then
    die "NEXTCLOUD_ADMIN_PASS phải có ít nhất 8 ký tự."
  fi

  # Kiểm tra sớm S3 để không cài snap xong mới phát hiện biến sai.
  load_s3_config
}

# ===== 4. Chuẩn bị snapd =====
# Chạy lệnh với quyền root: trực tiếp nếu là root, ngược lại dùng sudo.
as_root() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

# Chạy lệnh snap, hiển thị tiến độ qua pseudo-TTY nếu có.
snap_run() {
  local args
  if command -v script >/dev/null 2>&1; then
    printf -v args '%q ' "$@"
    as_root script -q -e -c "snap $args" /dev/null </dev/null
  else
    as_root snap "$@"
  fi
}

# Cài snapd nếu thiếu và chờ snapd seed xong trước khi cài snap.
snapd_ready() {
  if ! command -v snap >/dev/null 2>&1; then
    log "WARN" "Chưa có snapd; đang cài snapd."
    as_root env DEBIAN_FRONTEND=noninteractive apt-get update ||
      die "Không cập nhật được danh sách gói apt."
    as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y snapd ||
      die "Không cài được snapd."
  fi

  as_root systemctl enable --now snapd.socket >/dev/null 2>&1 || true

  for _ in {1..60}; do
    if snap version >/dev/null 2>&1; then
      as_root timeout 300 snap wait system seed.loaded >/dev/null 2>&1 || true
      log "INFO" "snapd đã sẵn sàng."
      return 0
    fi
    sleep 2
  done

  die "snapd chưa sẵn sàng sau 120 giây (kiểm tra: systemctl status snapd)."
}

# ===== 5. Cài Nextcloud Snap =====
# Cài snap nextcloud; nếu đã có thì giữ nguyên để tránh ghi đè dữ liệu.
install_nextcloud() {
  if snap_installed; then
    log "INFO" "Nextcloud Snap đã được cài; bỏ qua bước cài."
    return 0
  fi

  log "INFO" "Đang cài Nextcloud Snap; tiến độ hiển thị bên dưới."
  snap_run install nextcloud
}

# ===== 6. Cấu hình S3 primary storage =====
# Sinh mật khẩu ngẫu nhiên chỉ gồm chữ và số.
random_pass() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 12
  else
    od -An -N12 -tx1 /dev/urandom | tr -d ' \n'
  fi
}

# Escape ký tự cho chuỗi PHP single-quoted.
php_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\'/\\\'}"
  printf '%s' "$s"
}

# Xác định IP IPv4 đầu tiên của máy chủ.
detect_ip() {
  local ip=""
  ip="$(hostname -I 2>/dev/null |
    awk '{for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit }}')"
  if [[ -z "$ip" ]]; then
    ip="$(ip -4 route get 1.1.1.1 2>/dev/null |
      awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}')"
  fi
  [[ -n "$ip" ]] || return 1
  printf '%s' "$ip"
}

# Chờ file config.php do snap tạo ra (đọc được bằng quyền root).
ensure_config_file() {
  for _ in {1..30}; do
    as_root test -s "$CONFIG_PHP" && return 0
    sleep 2
  done
  die "Không thấy config.php tại $CONFIG_PHP."
}

# Chờ nextcloud.occ sẵn sàng sau khi snap cài/khởi động.
wait_for_occ() {
  local attempts=0 out=""
  until out="$(as_root nextcloud.occ status 2>&1)"; do
    if grep -Eqi 'parse error|syntax error' <<<"$out"; then
      die "config.php bị lỗi cú pháp: $out"
    fi
    attempts=$((attempts + 1))
    ((attempts < 30)) || die "nextcloud.occ chưa sẵn sàng sau 60 giây: $out"
    sleep 2
  done
  if grep -Eqi 'parse error|syntax error' <<<"$out"; then
    die "config.php bị lỗi cú pháp: $out"
  fi
}

# Đọc biến môi trường S3; đặt placeholder nếu chưa cấu hình.
load_s3_config() {
  local bucket="${NEXTCLOUD_S3_BUCKET:-}"
  local access="${NEXTCLOUD_S3_ACCESS_KEY:-}"
  local secret="${NEXTCLOUD_S3_SECRET_KEY:-}"

  if [[ -z "$bucket" && -z "$access" && -z "$secret" ]]; then
    S3_ENV_READY=0
    S3_MODE="pending"
    S3_BUCKET="CHANGE_ME_BUCKET"
    S3_KEY="CHANGE_ME_ACCESS_KEY"
    S3_SECRET="CHANGE_ME_SECRET_KEY"
    S3_HOSTNAME=""
    S3_REGION="CHANGE_ME_REGION"
    S3_PORT=""
  else
    [[ -n "$bucket" && -n "$access" && -n "$secret" ]] ||
      die "Cần đủ NEXTCLOUD_S3_BUCKET, NEXTCLOUD_S3_ACCESS_KEY và NEXTCLOUD_S3_SECRET_KEY."
    S3_ENV_READY=1
    S3_MODE="installed"
    S3_BUCKET="$bucket"
    S3_KEY="$access"
    S3_SECRET="$secret"
    S3_HOSTNAME="${NEXTCLOUD_S3_HOSTNAME:-}"
    S3_REGION="${NEXTCLOUD_S3_REGION:-}"
    S3_PORT="${NEXTCLOUD_S3_PORT:-}"
  fi

  if [[ "$S3_HOSTNAME" == http://* || "$S3_HOSTNAME" == https://* || "$S3_HOSTNAME" == */* ]]; then
    die "NEXTCLOUD_S3_HOSTNAME chỉ nhận hostname, không kèm scheme/đường dẫn: $S3_HOSTNAME."
  fi
  if [[ -n "$S3_PORT" ]]; then
    [[ "$S3_PORT" =~ ^[0-9]+$ ]] || die "NEXTCLOUD_S3_PORT phải là số: $S3_PORT."
    ((10#$S3_PORT >= 1 && 10#$S3_PORT <= 65535)) ||
      die "NEXTCLOUD_S3_PORT phải trong khoảng 1-65535: $S3_PORT."
  fi
  if ((S3_ENV_READY)) && [[ -z "$S3_HOSTNAME" && -z "$S3_REGION" ]]; then
    log "WARN" "Không có hostname/region S3; backend dùng region mặc định eu-west-1."
  fi

  if ((S3_ENV_READY)); then
    case "${NEXTCLOUD_S3_USE_SSL:-true}" in
      1 | true | yes | on) S3_USE_SSL=true ;;
      0 | false | no | off) S3_USE_SSL=false ;;
      *) die "NEXTCLOUD_S3_USE_SSL chỉ nhận true/false." ;;
    esac
    case "${NEXTCLOUD_S3_PATH_STYLE:-false}" in
      1 | true | yes | on) S3_PATH_STYLE=true ;;
      0 | false | no | off) S3_PATH_STYLE=false ;;
      *) die "NEXTCLOUD_S3_PATH_STYLE chỉ nhận true/false." ;;
    esac
    case "${NEXTCLOUD_S3_AUTOCREATE:-true}" in
      1 | true | yes | on) S3_AUTOCREATE=true ;;
      0 | false | no | off) S3_AUTOCREATE=false ;;
      *) die "NEXTCLOUD_S3_AUTOCREATE chỉ nhận true/false." ;;
    esac
  fi
}

# Tạo khối 'objectstore' => [...] cho config.php.
build_objectstore_block() {
  printf '%s\n' \
    "  'objectstore' => [" \
    "    'class' => '\\\\OC\\\\Files\\\\ObjectStore\\\\S3'," \
    "    'arguments' => [" \
    "      'bucket' => '$(php_escape "$S3_BUCKET")'," \
    "      'key' => '$(php_escape "$S3_KEY")'," \
    "      'secret' => '$(php_escape "$S3_SECRET")',"

  if [[ -n "$S3_HOSTNAME" ]]; then
    printf "      'hostname' => '%s',\n" "$(php_escape "$S3_HOSTNAME")"
  fi
  if [[ -n "$S3_REGION" ]]; then
    printf "      'region' => '%s',\n" "$(php_escape "$S3_REGION")"
  fi
  if [[ -n "$S3_PORT" ]]; then
    printf "      'port' => %s,\n" "$S3_PORT"
  fi

  printf '%s\n' \
    "      'use_ssl' => $S3_USE_SSL," \
    "      'use_path_style' => $S3_PATH_STYLE," \
    "      'autocreate' => $S3_AUTOCREATE," \
    "      'verify_bucket_exists' => true," \
    "    ]," \
    "  ],"
}

# Chèn khối objectstore vào config.php ngay trước dòng ); cuối file.
# Đọc/ghi config.php qua as_root để chạy được bằng user + sudo.
write_objectstore() {
  local block="$1" tmp edited backup
  if as_root grep -q "'objectstore'" "$CONFIG_PHP"; then
    die "config.php đã có objectstore; không ghi đè. Dùng instance mới hoặc sửa trực tiếp."
  fi

  tmp="$(mktemp)"
  edited="$(mktemp)"
  if ! as_root cat "$CONFIG_PHP" >"$tmp"; then
    rm -f "$tmp" "$edited"
    die "Không đọc được $CONFIG_PHP bằng quyền root."
  fi
  if ! BLOCK="$block" awk '
    /^\);[[:space:]]*$/ && !done { print ENVIRON["BLOCK"]; done = 1 }
    { print }
    END { if (!done) exit 3 }
  ' "$tmp" >"$edited"; then
    rm -f "$tmp" "$edited"
    die "Không chèn được objectstore vào $CONFIG_PHP (không thấy dòng );)."
  fi

  backup="$CONFIG_PHP.bak.$(date '+%Y%m%d-%H%M%S')-$$"
  as_root cp -p "$CONFIG_PHP" "$backup" ||
    {
      rm -f "$tmp" "$edited"
      die "Không sao lưu được config.php trước khi sửa."
    }
  if ! as_root tee "$CONFIG_PHP" >/dev/null <"$edited"; then
    as_root cp -p "$backup" "$CONFIG_PHP" >/dev/null 2>&1 || true
    rm -f "$tmp" "$edited"
    die "Không ghi được objectstore vào config.php; đã cố khôi phục bản sao lưu."
  fi

  rm -f "$tmp" "$edited"
  log "INFO" "Đã sao lưu config.php: $backup"
}

# Kiểm tra config.php đã có objectstore chưa.
objectstore_exists() {
  as_root grep -q "'objectstore'" "$CONFIG_PHP"
}

# Kiểm tra objectstore còn giá trị mẫu CHANGE_ME chưa.
objectstore_has_placeholders() {
  as_root grep -Eq "CHANGE_ME_(BUCKET|ACCESS_KEY|SECRET_KEY|REGION)" "$CONFIG_PHP"
}

# Kiểm tra objectstore hiện tại có phải backend S3 không.
objectstore_is_s3() {
  as_root grep -Eq 'ObjectStore.*S3' "$CONFIG_PHP"
}

# Đọc tên bucket từ objectstore đã cấu hình trong config.php.
read_configured_bucket() {
  as_root sed -n "s/^[[:space:]]*'bucket'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" "$CONFIG_PHP" |
    sed -n '1p'
}

# Ghi cấu hình S3 và kiểm tra config; từ chối nếu Nextcloud đã cài.
prepare_primary_storage() {
  local out placeholder_written=0
  ensure_config_file
  wait_for_occ

  out="$(as_root nextcloud.occ status 2>/dev/null || true)"
  if grep -q 'installed: true' <<<"$out"; then
    die "Nextcloud đã được cài. Không thể chuyển sang primary S3; hãy gỡ và cài lại từ đầu."
  fi

  load_s3_config

  if objectstore_exists; then
    if ! objectstore_is_s3; then
      die "config.php có objectstore nhưng không phải S3; không thể tiếp tục."
    fi
    if objectstore_has_placeholders; then
      S3_MODE="pending"
      log "WARN" "config.php đã có objectstore nhưng còn giá trị CHANGE_ME."
      log "WARN" "Sửa bucket/key/secret/region trong $CONFIG_PHP rồi chạy lại script."
      if ((S3_ENV_READY)); then
        log "WARN" "Không ghi đè objectstore hiện có bằng biến môi trường."
      fi
    else
      S3_MODE="configured"
      S3_BUCKET="$(read_configured_bucket)"
      [[ -n "$S3_BUCKET" ]] || S3_BUCKET="đã cấu hình trong config.php"
      log "INFO" "Phát hiện objectstore đã cấu hình; bỏ qua bước ghi."
    fi
  else
    write_objectstore "$(build_objectstore_block)"
    if ((S3_ENV_READY)); then
      S3_MODE="installed"
    else
      S3_MODE="pending"
      placeholder_written=1
    fi
  fi

  out="$(as_root nextcloud.occ status 2>&1 || true)"
  if grep -Eqi 'parse error|syntax error' <<<"$out"; then
    die "config.php bị lỗi cú pháp sau khi thêm objectstore: $out"
  fi

  SERVER_IP="$(detect_ip 2>/dev/null || true)"

  case "$S3_MODE" in
    installed)
      log "INFO" "Đã ghi cấu hình S3 primary cho bucket: $S3_BUCKET."
      ;;
    configured)
      log "INFO" "S3 primary đã có trong config.php; sẵn sàng tạo admin với mật khẩu ngẫu nhiên."
      ;;
    pending)
      if ((placeholder_written)); then
        log "WARN" "Chưa có thông tin S3; đã ghi cấu hình mẫu vào config.php."
      fi
      ;;
  esac
}

# ===== 7. Tạo admin, kiểm tra và báo cáo =====
# Thêm domain vào trusted_domains nếu chưa có.
add_trusted_domain() {
  local value="$1" list count
  list="$(as_root nextcloud.occ config:system:get trusted_domains 2>/dev/null || true)"
  if grep -qxF -- "$value" <<<"$list"; then
    return 0
  fi
  count="$(grep -c . <<<"$list" || true)"
  as_root nextcloud.occ config:system:set trusted_domains "$count" --value="$value" ||
    die "Không thêm được trusted domain: $value."
}

# Ghi thông tin đăng nhập vào file riêng của user (quyền 600).
write_credentials() {
  local file="$HOME/nextcloud-credentials.txt"
  (
    umask 077
    {
      printf 'Nextcloud  : http://%s\n' "${SERVER_IP:-localhost}"
      printf 'Storage    : S3 primary (objectstore)\n'
      printf 'Admin user : %s\n' "$ADMIN_USER"
      printf 'Admin pass : %s\n' "$ADMIN_PASS"
      printf 'S3 bucket  : %s\n' "$S3_BUCKET"
      printf 'Created    : %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    } >"$file"
  ) || die "Không ghi được file thông tin đăng nhập: $file."
  CRED_FILE="$file"
}

# Tạo admin khi S3 vừa được ghi hoặc đã có cấu hình thật trong config.php.
create_admin() {
  case "$S3_MODE" in
    installed | configured) ;;
    *) return 0 ;;
  esac

  wait_for_occ
  [[ -n "$ADMIN_PASS" ]] || ADMIN_PASS="$(random_pass)"
  log "INFO" "Tạo tài khoản quản trị '$ADMIN_USER' với primary storage S3."
  as_root nextcloud.manual-install "$ADMIN_USER" "$ADMIN_PASS" ||
    die "Không tạo được admin; kiểm tra bucket/key/secret/region/hostname và quyền S3."

  if [[ -z "$SERVER_IP" ]]; then
    SERVER_IP="$(detect_ip)" || die "Không xác định được IP của máy chủ."
  fi
  add_trusted_domain "localhost"
  add_trusted_domain "$SERVER_IP"

  if [[ -z "$(as_root nextcloud.occ config:system:get overwrite.cli.url 2>/dev/null || true)" ]]; then
    as_root nextcloud.occ config:system:set overwrite.cli.url --value="http://$SERVER_IP" ||
      die "Không đặt được overwrite.cli.url."
  fi

  write_credentials
}

# Xác minh Nextcloud đã cài xong.
verify_nextcloud() {
  local status_out
  status_out="$(as_root nextcloud.occ status 2>/dev/null || true)"
  grep -q 'installed: true' <<<"$status_out" ||
    die "Nextcloud chưa được cài đặt xong."

  NC_VERSION="$(awk -F': ' '/versionstring:/ { print $2; exit }' <<<"$status_out")"
  [[ -n "$NC_VERSION" ]] || NC_VERSION="không rõ"

  if command -v curl >/dev/null 2>&1; then
    curl -fsS --max-time 10 "http://127.0.0.1/status.php" >/dev/null ||
      log "WARN" "Chưa gọi được status.php; kiểm tra: snap services nextcloud."
  fi

  log "INFO" "Nextcloud $NC_VERSION sẵn sàng với S3 primary tại http://$SERVER_IP"
}

# Chạy một bước, đo thời gian theo mili-giây và lưu vào báo cáo cuối.
run_step() {
  local name="$1" start code elapsed
  shift
  LAST_STEP="$name"
  start="$(now_ms)"
  STEP_START="$start"
  log "INFO" "Bắt đầu: $name"

  if "$@"; then
    elapsed=$(( $(now_ms) - start ))
    STEP_TIMES+=("$name|$elapsed")
    log "INFO" "Hoàn tất: $name ($(format_duration "$elapsed"))"
  else
    code=$?
    elapsed=$(( $(now_ms) - start ))
    STEP_TIMES+=("$name|$elapsed")
    log "ERROR" "Thất bại: $name ($(format_duration "$elapsed"), exit=$code)"
    [[ -n "$LAST_ERROR" ]] || LAST_ERROR="Bước thất bại: $name"
    return "$code"
  fi
}

# Kiểm tra file log có chứa một mẫu lỗi hay không.
log_contains() {
  [[ -r "$LOG_FILE" ]] && LC_ALL=C grep -Eiq -- "$1" "$LOG_FILE"
}

# In gợi ý khắc phục dựa trên lỗi snapd và S3 thường gặp.
print_failure_diagnosis() {
  local found=0 line pattern hint
  while IFS= read -r line; do
    pattern="${line%%=>*}"
    hint="${line#*=>}"
    if log_contains "$pattern"; then
      printf 'Gợi ý      : %s\n' "$hint"
      found=1
    fi
  done <<'HINTS'
NoSuchBucket|InvalidBucketName|BucketAlreadyExists=>Kiểm tra tên bucket (chữ thường, không dấu _, 3-63 ký tự) và quyền tạo bucket.
AccessDenied|InvalidAccessKeyId|SignatureDoesNotMatch=>Sai access key/secret hoặc thiếu quyền trên bucket.
Could not resolve host|Name or service not known|endpoint=>Kiểm tra hostname/endpoint S3 và DNS.
SSL|certificate|TLS=>Kiểm tra use_ssl, cổng và chứng chỉ của endpoint S3.
too early for operation|not yet seeded=>snapd chưa seed xong; chờ 1-2 phút rồi chạy lại.
address already in use|Could not bind|bind.*:80=>Cổng 80 đang bị chiếm; dừng Apache/Nginx khác rồi chạy lại.
No space left on device|ENOSPC=>Giải phóng dung lượng trên /var rồi chạy lại.
HINTS
  ((found)) || printf 'Gợi ý      : Xem 100 dòng log cuối để xác định nguyên nhân.\n'
}

# In báo cáo cuối: trạng thái, S3, admin và bước tiếp theo.
print_summary() {
  local code="$1" status item last_entry
  if ((code == 0)); then status="THÀNH CÔNG"; else status="THẤT BẠI (exit=$code)"; fi
  if ((code == 0)) && [[ "$S3_MODE" == pending ]]; then
    status="ĐÃ CHUẨN BỊ (chờ cấu hình S3)"
  fi

  printf '\n%s\n' '=========== KẾT QUẢ CÀI ĐẶT (S3 PRIMARY) ==========='
  printf 'Trạng thái : %s\n' "$status"
  printf 'Hệ điều hành: %s\n' "$(os_name)"
  printf 'Loại lưu trữ: S3 primary (objectstore)\n'
  printf 'Nextcloud  : %s (snap)\n' "${NC_VERSION:-chưa cài admin}"
  if [[ "$S3_MODE" == pending ]]; then
    printf 'S3 primary : chưa cấu hình (đang dùng giá trị mẫu trong config)\n'
  else
    printf 'S3 primary : %s\n' "${S3_BUCKET:-đã cấu hình trong config.php}"
  fi
  printf 'Config     : %s\n' "$CONFIG_PHP"
  if [[ -n "$SERVER_IP" ]]; then
    printf 'Địa chỉ    : http://%s\n' "$SERVER_IP"
  else
    printf 'Địa chỉ    : chưa xác định\n'
  fi
  printf 'Thời gian  : %s\n' "$(format_duration "$(( $(now_ms) - STARTED_AT ))")"
  printf 'Log        : %s\n' "$LOG_FILE"
  if [[ -e "$LOG_LATEST" ]]; then
    printf 'Theo dõi   : tail -F %q\n' "$LOG_LATEST"
  fi

  if ((${#STEP_TIMES[@]} > 0)); then
    printf 'Chi tiết   :\n'
    for item in "${STEP_TIMES[@]}"; do
      printf '  - %s: %s\n' "${item%|*}" "$(format_duration "${item##*|}")"
    done
  fi

  if ((code == 0)); then
    if [[ "$S3_MODE" == installed || "$S3_MODE" == configured ]]; then
      printf 'Admin      : %s\n' "$ADMIN_USER"
      printf 'Mật khẩu   : %s\n' "$ADMIN_PASS"
      printf 'Lưu tại    : %s\n' "$CRED_FILE"
      printf '%s\n' '----------------------------------------------------'
      printf 'HTTPS      : sudo nextcloud.enable-https lets-encrypt\n'
      printf 'Thêm domain: sudo nextcloud.occ config:system:set trusted_domains 2 --value=cloud.example.com\n'
    else
      printf '%s\n' '----------------------------------------------------'
      printf 'Việc cần làm:\n'
      printf '1. Sửa %s\n' "$CONFIG_PHP"
      printf '   thay CHANGE_ME_BUCKET, CHANGE_ME_ACCESS_KEY, CHANGE_ME_SECRET_KEY,\n'
      printf '   CHANGE_ME_REGION (hoặc thêm hostname/port nếu không dùng Amazon).\n'
      printf '2. Chạy lại cùng lệnh cài để tự tạo admin với mật khẩu ngẫu nhiên,\n'
      printf '   thêm trusted_domains và hoàn tất cài đặt.\n'
      printf "   Muốn tự chọn mật khẩu: export NEXTCLOUD_ADMIN_PASS='MatKhauCuaBan'\n"
      printf '   trước khi chạy lại.\n'
      printf '3. Mở http://%s\n' "${SERVER_IP:-<IP>}"
    fi
  else
    printf 'Bước lỗi   : %s\n' "$LAST_STEP"
    last_entry=""
    ((${#STEP_TIMES[@]} > 0)) && last_entry="${STEP_TIMES[${#STEP_TIMES[@]} - 1]}"
    if ((STEP_START > 0)) && [[ "${last_entry%%|*}" != "$LAST_STEP" ]]; then
      printf 'Thời gian bước lỗi: %s\n' \
        "$(format_duration "$(( $(now_ms) - STEP_START ))")"
    fi
    [[ -z "$LAST_ERROR" ]] || printf 'Lỗi        : %s\n' "$LAST_ERROR"
    printf 'Xem log    : tail -n 100 %q\n' "$LOG_FILE"
    print_failure_diagnosis
  fi
  printf '%s\n' '======================================================'
}

# Trap ERR: chỉ lưu/log lỗi đầu tiên; bỏ qua nếu die() đã ghi nguyên nhân.
on_error() {
  [[ -z "$LAST_ERROR" ]] || return 0
  LAST_ERROR="exit=$1 tại dòng $2: $3"
  log "ERROR" "Lỗi tại dòng $2, exit=$1: $3"
}

# Trap EXIT: in báo cáo và giữ nguyên mã thoát.
on_exit() {
  local code=$?
  set +e
  trap - ERR EXIT
  print_summary "$code"
  exit "$code"
}

# ===== 8. Luồng chính =====
# Cài snap → ghi/đọc objectstore S3 → tạo admin (nếu S3 đã sẵn sàng) → xác minh.
main() {
  [[ -n "${HOME:-}" ]] || {
    printf 'Lỗi: HOME chưa được thiết lập.\n' >&2
    exit 1
  }

  init_logging
  trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
  trap on_exit EXIT

  log "INFO" "Loại cài đặt: S3 PRIMARY STORAGE (objectstore); không dùng files_external."
  log "INFO" "Nextcloud S3 primary trên $(os_name) ($(uname -m))"
  log "INFO" "Log: $LOG_FILE"
  [[ "$(uname -s)" == Linux ]] || die "Script chỉ hỗ trợ Linux."
  [[ "$EUID" -ne 0 ]] || log "WARN" "Đang chạy bằng root; cấu hình sẽ thuộc tài khoản root."

  run_step "Kiểm tra môi trường" preflight_environment
  run_step "Chuẩn bị snapd" snapd_ready
  run_step "Cài Nextcloud Snap" install_nextcloud
  run_step "Cấu hình S3 Primary Storage" prepare_primary_storage

  if [[ "$S3_MODE" == installed || "$S3_MODE" == configured ]]; then
    run_step "Tạo tài khoản admin" create_admin
    run_step "Xác minh Nextcloud" verify_nextcloud
  fi
}

main
