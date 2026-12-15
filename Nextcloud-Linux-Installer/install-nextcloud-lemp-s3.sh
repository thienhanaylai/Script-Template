#!/usr/bin/env bash
#
# Cài Nextcloud bằng LEMP (Nginx + PHP-FPM + MariaDB + Redis) với
# S3 làm PRIMARY storage, trên Ubuntu, Debian, CentOS Stream, AlmaLinux, Rocky.
#
# Khác với install-nextcloud-lemp.sh:
#   - Dữ liệu chính nằm trong bucket S3 (objectstore), không dùng local data.
#   - Có thể nhập thông tin S3 tương tác từng phần như install-nextcloud-s3.sh
#     (hoặc truyền NEXTCLOUD_S3_*); bucket phải mới và hoàn toàn trống.
#   - Không hỗ trợ chuyển instance đang chạy từ local sang S3 Primary.
#
#   NEXTCLOUD_S3_BUCKET=... NEXTCLOUD_S3_ACCESS_KEY=... NEXTCLOUD_S3_SECRET_KEY=... \
#   NEXTCLOUD_S3_HOSTNAME=... NEXTCLOUD_S3_REGION=... \
# Tối ưu tốc độ trong bản này:
#   - Tải tarball Nextcloud ở nền, song song với bước cài package.
#   - Bench mirror (official + GitHub) và tải từ nguồn nhanh nhất.
#   - Giải nén bằng lbzip2/pbzip2 khi có.
#   - apt-get update chỉ chạy một lần; gộp transaction cài package + module PHP.
#   - RHEL: gộp dnf thành một transaction, fallback từng gói nếu lỗi.
#   - --no-install-recommends chỉ dùng cho gói tùy chọn; gói lõi giữ recommends.
#   - Gộp các lệnh occ config thành vài lượt setSystemValues (có fallback occ).
#   - Dùng lại output occ status; bỏ restorecon -v.
#
#   curl -fsSL --proto '=https' --tlsv1.2 \
#     https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/install-nextcloud-lemp-s3.sh | bash
#

set -Eeuo pipefail

# ===== 1. Cấu hình mặc định =====
now_ms() {
  local value frac
  if [[ -n "${EPOCHREALTIME:-}" ]]; then
    value="${EPOCHREALTIME%[.,]*}"
    frac="${EPOCHREALTIME#*[.,]}"
    [[ "$frac" == "$EPOCHREALTIME" ]] && frac=""
    if [[ "$value" =~ ^[0-9]+$ ]]; then
      frac="${frac}000000"
      printf '%s' "$(( 10#$value * 1000 + 10#${frac:0:3} ))"
      return
    fi
  fi
  value="$(date +%s%3N 2>/dev/null || true)"
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    printf '%s000' "$(date +%s)"
  elif ((${#value} > 13)); then
    printf '%s' "${value:0:13}"
  elif ((${#value} < 13)); then
    printf '%s%0*d' "$value" "$((13 - ${#value}))" 0
  else
    printf '%s' "$value"
  fi
}

format_duration() {
  local ms="$1" total_s tenths h m s
  ((ms < 0)) && ms=0
  if ((ms < 1000)); then
    printf '%sms' "$ms"
    return
  fi
  tenths=$(( (ms + 50) / 100 ))
  if ((tenths < 600)); then
    printf '%d.%ds' "$((tenths / 10))" "$((tenths % 10))"
    return
  fi
  total_s=$(( (ms + 500) / 1000 ))
  h=$(( total_s / 3600 ))
  m=$(( (total_s % 3600) / 60 ))
  s=$(( total_s % 60 ))
  if ((h > 0)); then
    printf '%dh %dm %ds' "$h" "$m" "$s"
  else
    printf '%dm %ds' "$m" "$s"
  fi
}

STARTED_AT="$(now_ms)"
ADMIN_USER="${NEXTCLOUD_ADMIN_USER:-admin}"
ADMIN_PASS="${NEXTCLOUD_ADMIN_PASS:-}"
NC_DIR="${NEXTCLOUD_LEMP_DIR:-/var/www/nextcloud}"
NC_DATA="${NEXTCLOUD_LEMP_DATA_DIR:-$NC_DIR/data}"
NC_DB_NAME="${NEXTCLOUD_LEMP_DB_NAME:-nextcloud}"
NC_DB_USER="${NEXTCLOUD_LEMP_DB_USER:-nextcloud}"
NC_DB_PASS="${NEXTCLOUD_LEMP_DB_PASS:-}"
NC_HTTP_PORT=""
REQUESTED_HTTP_PORT="${NEXTCLOUD_HTTP_PORT:-}"
RANDOM_HTTP_PORT="${NEXTCLOUD_RANDOM_PORT:-1}"
# S3 Primary storage (objectstore); bắt buộc, bucket phải còn trống.
S3_BUCKET="${NEXTCLOUD_S3_BUCKET:-}"
S3_ACCESS_KEY="${NEXTCLOUD_S3_ACCESS_KEY:-${NEXTCLOUD_S3_KEY:-}}"
S3_SECRET_KEY="${NEXTCLOUD_S3_SECRET_KEY:-${NEXTCLOUD_S3_SECRET:-}}"
S3_HOSTNAME="${NEXTCLOUD_S3_HOSTNAME:-${NEXTCLOUD_S3_ENDPOINT:-}}"
S3_REGION="${NEXTCLOUD_S3_REGION:-}"
S3_PORT="${NEXTCLOUD_S3_PORT:-}"
S3_USE_SSL="${NEXTCLOUD_S3_USE_SSL:-true}"
S3_PATH_STYLE="${NEXTCLOUD_S3_PATH_STYLE:-false}"
S3_AUTOCREATE="${NEXTCLOUD_S3_AUTOCREATE:-true}"
S3_SIGNATURE="${NEXTCLOUD_S3_SIGNATURE:-v4}"
S3_VALIDATION_ERROR=""
S3_STATUS=""
PRIMARY_CONFIG_CREATED=0
CACHE_STATUS=""
MIN_FREE_MB=2048
WARN_MEMORY_MB=1024
RESERVED_PORTS="80 443 1080 1433 1521 2049 2181 2375 2376 2379 2380 3000 3128 3306 3389 4369 5000 5432 5601 5672 5900 5984 6379 6443 7000 7199 8000 8008 8080 8081 8086 8088 8090 8161 8443 8500 8888 9000 9042 9090 9091 9092 9200 9300 9418 9443 10000 11211 15672 18789 19001 25565 27017 27018 27019 28015 28016 28017 28018 28019 29015 30000 32400 33060 50000 50070 50075 50090 50470 61613 61614 61616 61617"

LOG_FILE=""
LOG_LATEST=""
LAST_STEP="Khởi tạo"
LAST_ERROR=""
SERVER_IP=""
NC_VERSION=""
NC_LATEST=""
PHP_VERSION=""
PHP_VER=""
PHP_PREFIX=""
PHP_FPM_SOCK=""
DB_VERSION=""
NGINX_VERSION=""
REDIS_VERSION=""
WEB_USER=""
OS_FAMILY=""
OS_VERSION=""
FIREWALL_NOTE=""
CRED_FILE=""
MYSQL_BIN=""
PHP_SESSION_DIR=""
STEP_TIMES=()
# Tối ưu tốc độ
APT_UPDATED=0
APT_OPTS=()
APT_EXTRA_OPTS=(--no-install-recommends)
DOWNLOAD_PID=""
NC_ARCHIVE=""
NC_SIZE=""
NC_CURL_LOG=""
NC_MIRROR_URL=""
NC_MIRROR_SHA_URL=""
NC_STATUS_OUT=""

# ===== 2. Log và lỗi =====
log() {
  local level="$1"
  shift
  printf '[%s] [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S.%3N')" "$level" "$*"
}

die() {
  [[ -n "$LAST_ERROR" ]] || LAST_ERROR="$*"
  log "ERROR" "$*"
  exit 1
}

# Chuẩn hoá giá trị boolean từ biến môi trường.
bool_word() {
  case "${1,,}" in
    1 | true | yes | on) printf 'true' ;;
    0 | false | no | off | '') printf 'false' ;;
    *) die "Giá trị boolean không hợp lệ: $1 (dùng 0/1 hoặc true/false)." ;;
  esac
}

init_logging() {
  local dir
  if [[ "$EUID" -eq 0 ]]; then
    dir="/var/log/nextcloud-lemp-installer"
  else
    dir="${XDG_STATE_HOME:-$HOME/.local/state}/nextcloud-lemp-installer"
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
  LOG_LATEST="$dir/latest.log"
  ln -sfn "$(basename "$LOG_FILE")" "$LOG_LATEST" 2>/dev/null || true
  exec > >(tee -a "$LOG_FILE") 2>&1
}

# ===== 3. Hệ điều hành =====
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

os_family() {
  local id like=""
  id="$(os_id)"
  if [[ -r /etc/os-release ]]; then
    like="$(awk -F= '$1 == "ID_LIKE" { gsub(/"/, "", $2); print $2; exit }' /etc/os-release)"
  fi
  case "$id" in
    ubuntu) printf 'ubuntu' ;;
    debian) printf 'debian' ;;
    rhel | centos | rocky | almalinux | ol) printf 'rhel' ;;
    *)
      case " $like " in
        *" rhel "* | *" centos "*) printf 'rhel' ;;
        *" debian "* | *" ubuntu "*) printf 'debian' ;;
        *) printf 'other' ;;
      esac
      ;;
  esac
}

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

os_version_id() {
  if [[ -r /etc/os-release ]]; then
    awk -F= '$1 == "VERSION_ID" { gsub(/"/, "", $2); print $2; exit }' /etc/os-release
  fi
}

as_root() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

# Chạy lệnh bằng user web (www-data hoặc nginx).
as_web_user() {
  if [[ "$EUID" -eq 0 ]]; then
    if command -v runuser >/dev/null 2>&1; then
      runuser -u "$WEB_USER" -- "$@"
    else
      sudo -u "$WEB_USER" -- "$@"
    fi
  else
    sudo -u "$WEB_USER" -- "$@"
  fi
}

version_ge() {
  [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" == "$1" ]]
}

# Lấy major.minor để so mức hỗ trợ PHP (8.5.4 -> 8.5).
php_minor() {
  awk -F. '{ print $1 "." $2 }' <<<"$1"
}

# ===== 4. Cổng HTTP =====
reserved_port() { [[ " $RESERVED_PORTS " == *" $1 "* ]]; }

port_in_use() {
  local out
  if command -v ss >/dev/null 2>&1; then
    [[ -n "$(ss -ltnH "sport = :$1" 2>/dev/null)" ]]
    return
  fi
  out="$(netstat -ltn 2>/dev/null || true)"
  grep -Eq "[:.]$1[[:space:]]" <<<"$out"
}

random_free_port() {
  local i port eph_low=32768 eph_high=60999 low high span
  if [[ -r /proc/sys/net/ipv4/ip_local_port_range ]]; then
    read -r eph_low eph_high </proc/sys/net/ipv4/ip_local_port_range || true
  fi
  [[ "$eph_low" =~ ^[0-9]+$ ]] || eph_low=32768
  [[ "$eph_high" =~ ^[0-9]+$ ]] || eph_high=60999
  if ((eph_low > 20001)); then
    low=20000
    high=$((eph_low - 1))
  elif ((eph_high < 65535)); then
    low=$((eph_high + 1))
    high=65535
  else
    low=20000
    high=32767
  fi
  span=$((high - low + 1))
  ((span > 1000)) || {
    low=20000
    high=32767
    span=$((high - low + 1))
  }
  for ((i = 0; i < 200; i++)); do
    port=$((low + RANDOM % span))
    reserved_port "$port" && continue
    port_in_use "$port" && continue
    printf '%s' "$port"
    return 0
  done
  return 1
}

resolve_http_port() {
  if [[ -n "$REQUESTED_HTTP_PORT" ]]; then
    [[ "$REQUESTED_HTTP_PORT" =~ ^[0-9]+$ ]] ||
      die "NEXTCLOUD_HTTP_PORT phải là số: $REQUESTED_HTTP_PORT."
    ((10#$REQUESTED_HTTP_PORT >= 1 && 10#$REQUESTED_HTTP_PORT <= 65535)) ||
      die "NEXTCLOUD_HTTP_PORT phải trong khoảng 1-65535."
    NC_HTTP_PORT=$((10#$REQUESTED_HTTP_PORT))
    log "INFO" "Cổng HTTP do người dùng chọn: $NC_HTTP_PORT."
    return 0
  fi
  case "$RANDOM_HTTP_PORT" in
    0 | false | no | off)
      NC_HTTP_PORT=80
      log "INFO" "Dùng cổng HTTP 80."
      ;;
    1 | true | yes | on)
      NC_HTTP_PORT="$(random_free_port)" ||
        die "Không tìm được cổng HTTP trống sau 200 lần thử."
      log "INFO" "Cổng HTTP ngẫu nhiên: $NC_HTTP_PORT."
      ;;
    *)
      die "NEXTCLOUD_RANDOM_PORT chỉ nhận 0/1 hoặc true/false."
      ;;
  esac
}

# ===== 5. Kiểm tra môi trường =====
check_space() {
  local label="$1" path="$2" mb
  mb="$(df -Pk "$path" 2>/dev/null | awk 'NR == 2 { print int($4 / 1024) }')"
  mb="${mb:-0}"
  ((mb >= MIN_FREE_MB)) ||
    die "${label} chỉ còn ${mb} MB; cần tối thiểu ${MIN_FREE_MB} MB."
  log "INFO" "${label}: còn khoảng ${mb} MB."
}

# Kiểm tra sớm các giá trị S3 đã truyền qua biến môi trường; thiếu thì sẽ hỏi khi cài.
validate_s3_env_partial() {
  local raw val
  if [[ -n "$S3_BUCKET" ]] && ! validate_bucket_name "$S3_BUCKET"; then
    die "NEXTCLOUD_S3_BUCKET không hợp lệ: $S3_BUCKET (3-63 ký tự, chữ thường, số, dấu chấm/gạch ngang, không dùng dấu _)."
  fi
  if [[ -n "$S3_HOSTNAME" ]]; then
    if [[ "$S3_HOSTNAME" == http://* || "$S3_HOSTNAME" == https://* || "$S3_HOSTNAME" == */* ]]; then
      die "NEXTCLOUD_S3_HOSTNAME chỉ nhận hostname, không kèm scheme/đường dẫn: $S3_HOSTNAME."
    fi
    [[ "$S3_HOSTNAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] ||
      die "NEXTCLOUD_S3_HOSTNAME không hợp lệ: $S3_HOSTNAME."
  fi
  if [[ -n "$S3_PORT" ]]; then
    [[ "$S3_PORT" =~ ^[0-9]+$ ]] ||
      die "NEXTCLOUD_S3_PORT phải là số: $S3_PORT."
    ((10#$S3_PORT >= 1 && 10#$S3_PORT <= 65535)) ||
      die "NEXTCLOUD_S3_PORT phải trong khoảng 1-65535: $S3_PORT."
  fi
  for raw in NEXTCLOUD_S3_USE_SSL NEXTCLOUD_S3_PATH_STYLE NEXTCLOUD_S3_AUTOCREATE; do
    val="${!raw:-}"
    if [[ -n "$val" ]] && ! normalize_bool "$val"; then
      die "$raw không hợp lệ: $val (dùng 0/1 hoặc true/false)."
    fi
  done
  if [[ -n "${NEXTCLOUD_S3_SIGNATURE:-}" ]] && ! normalize_signature "$NEXTCLOUD_S3_SIGNATURE"; then
    die "NEXTCLOUD_S3_SIGNATURE chỉ nhận v4 hoặc v2: $NEXTCLOUD_S3_SIGNATURE."
  fi

  if [[ -z "$S3_BUCKET" || -z "$S3_ACCESS_KEY" || -z "$S3_SECRET_KEY" ]]; then
    if ! open_prompt_fd; then
      close_prompt_fd
      if [[ -n "$S3_BUCKET$S3_ACCESS_KEY$S3_SECRET_KEY" ]]; then
        die "Chỉ đặt một phần biến S3. Đặt đủ NEXTCLOUD_S3_BUCKET/ACCESS_KEY/SECRET_KEY hoặc chạy trong terminal để nhập từng phần."
      fi
      die "Thiếu thông tin S3 Primary. Đặt NEXTCLOUD_S3_BUCKET/ACCESS_KEY/SECRET_KEY hoặc chạy trong terminal để nhập từng phần."
    fi
    close_prompt_fd
  fi
}

preflight_environment() {
  local arch mem swap total

  [[ "$(uname -s)" == Linux ]] || die "Script chỉ hỗ trợ Linux."
  OS_FAMILY="$(os_family)"
  case "$OS_FAMILY" in
    ubuntu | debian | rhel) ;;
    *) die "Chỉ hỗ trợ Ubuntu, Debian, CentOS Stream, AlmaLinux, Rocky. Phát hiện: $(os_name)." ;;
  esac
  OS_VERSION="$(os_version_id)"
  log "INFO" "Hệ điều hành: $(os_name) ($(uname -m))"

  [[ -d /run/systemd/system ]] ||
    die "Cần systemd; không hỗ trợ container/WSL thiếu systemd."

  [[ -n "${HOME:-}" && -d "$HOME" && -w "$HOME" ]] ||
    die "HOME không hợp lệ hoặc không ghi được: ${HOME:-<trống>}."

  if [[ "$EUID" -ne 0 ]] && ! command -v sudo >/dev/null 2>&1; then
    die "Cần chạy bằng root hoặc có sudo."
  fi

  arch="$(uname -m)"
  case "$arch" in
    x86_64 | amd64 | aarch64 | arm64) log "INFO" "Kiến trúc: $arch" ;;
    *) die "Kiến trúc $arch chưa được hỗ trợ." ;;
  esac

  check_space "hệ thống (/var)" /var
  if [[ -r /proc/meminfo ]]; then
    mem="$(awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo)"
    swap="$(awk '/^SwapFree:/ { print int($2 / 1024) }' /proc/meminfo)"
    total=$(( ${mem:-0} + ${swap:-0} ))
    if ((total >= WARN_MEMORY_MB)); then
      log "INFO" "RAM khả dụng + swap: khoảng ${total} MB."
    else
      log "WARN" "RAM + swap chỉ khoảng ${total} MB; nên thêm swap."
    fi
  fi

  resolve_http_port

  [[ "$ADMIN_USER" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]*$ ]] ||
    die "NEXTCLOUD_ADMIN_USER không hợp lệ: $ADMIN_USER."
  if [[ -n "$ADMIN_PASS" && ${#ADMIN_PASS} -lt 8 ]]; then
    die "NEXTCLOUD_ADMIN_PASS phải có ít nhất 8 ký tự."
  fi

  validate_s3_env_partial

  [[ ! -f "$NC_DIR/config/config.php" ]] ||
    die "Nextcloud đã được cài tại $NC_DIR. Script này chỉ dùng cho cài mới."
}

# ===== 6. Cài package =====
# Tối ưu: apt-get update chỉ chạy 1 lần cho cả lượt cài.
apt_refresh() {
  [[ "$APT_UPDATED" == "1" ]] && return 0
  as_root env DEBIAN_FRONTEND=noninteractive apt-get update ||
    die "Không cập nhật được danh sách gói apt."
  APT_UPDATED=1
}

apt_install() {
  apt_refresh
  as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "${APT_OPTS[@]}" "$@" ||
    die "Không cài được gói: $*"
}

dnf_install() {
  if command -v dnf >/dev/null 2>&1; then
    as_root dnf install -y "$@" || die "Không cài được gói: $*"
  else
    as_root yum install -y "$@" || die "Không cài được gói: $*"
  fi
}

# Như dnf_install nhưng không die: dùng khi cài lại từng gói sau lỗi gộp lô.
dnf_install_raw() {
  if command -v dnf >/dev/null 2>&1; then
    as_root dnf install -y "$@" >/dev/null 2>&1
  else
    as_root yum install -y "$@" >/dev/null 2>&1
  fi
}

apt_try() {
  as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "${APT_EXTRA_OPTS[@]}" "$@" >/dev/null 2>&1 ||
    log "WARN" "Không cài được gói tùy chọn: $*"
}

# Cài gói phụ (tăng tốc) mà không làm ồn log khi distro không có gói đó.
apt_quiet() {
  as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "${APT_EXTRA_OPTS[@]}" "$@" >/dev/null 2>&1 ||
    true
}

dnf_quiet() {
  if command -v dnf >/dev/null 2>&1; then
    as_root dnf install -y "$@" >/dev/null 2>&1 || true
  else
    as_root yum install -y "$@" >/dev/null 2>&1 || true
  fi
}

# Cài gói đầu tiên còn tồn tại trong danh sách (tránh hỏng cả lô khi thiếu 1 gói).
apt_install_first() {
  local pkg
  for pkg in "$@"; do
    [[ -n "$pkg" ]] || continue
    if as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y "${APT_EXTRA_OPTS[@]}" "$pkg" >/dev/null 2>&1; then
      return 0
    fi
  done
  return 1
}

# Module PHP đã có sẵn? (CLI và FPM dùng chung bộ module trên các distro này)
php_has_module() {
  command -v php >/dev/null 2>&1 || return 1
  # shellcheck disable=SC2016  # $argv là biến PHP, không phải shell
  php -r 'exit(extension_loaded($argv[1]) ? 0 : 1);' "$1" >/dev/null 2>&1
}

# Module PHP tùy chọn: bỏ qua khi đã có sẵn (vd OPcache built-in trên Ubuntu 26.04).
# Tối ưu: dò tên gói tồn tại rồi cài tất cả trong 1 transaction; lỗi thì fallback từng gói.
install_php_modules() {
  local ext ver pkg
  local -a missing_mods=() pkgs=()
  ver="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null || true)"
  for ext in opcache bz2 redis apcu; do
    if php_has_module "$ext"; then
      log "INFO" "Module PHP đã có sẵn: ${ext}."
      continue
    fi
    missing_mods+=("$ext")
  done
  ((${#missing_mods[@]} > 0)) || return 0

  apt_refresh
  for ext in "${missing_mods[@]}"; do
    for pkg in "${PHP_PREFIX}${ext}" "${ver:+php${ver}-${ext}}" "php-${ext}"; do
      [[ -n "$pkg" ]] || continue
      if apt-cache show "$pkg" >/dev/null 2>&1; then
        pkgs+=("$pkg")
        break
      fi
    done
  done

  if ((${#pkgs[@]} > 0)) &&
    as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y \
      "${APT_EXTRA_OPTS[@]}" "${pkgs[@]}" >/dev/null 2>&1; then
    log "INFO" "Đã cài module PHP: ${pkgs[*]}."
    return 0
  fi

  # Fallback: cài từng module để một gói lỗi không kéo theo các gói khác.
  for ext in "${missing_mods[@]}"; do
    apt_install_first "${PHP_PREFIX}${ext}" "${ver:+php${ver}-${ext}}" "php-${ext}" ||
      log "WARN" "Không cài được module PHP tùy chọn: ${ext}."
  done
}

dnf_try() {
  if command -v dnf >/dev/null 2>&1; then
    as_root dnf install -y "$@" >/dev/null 2>&1 ||
      log "WARN" "Không cài được gói tùy chọn: $*"
  else
    as_root yum install -y "$@" >/dev/null 2>&1 ||
      log "WARN" "Không cài được gói tùy chọn: $*"
  fi
}

# Thêm repo PHP mới nếu distro không có PHP >= 8.3.
prepare_php_repo() {
  local candidate="" candidate_mm="" needs_repo=0

  if command -v php >/dev/null 2>&1; then
    candidate="$(php -r 'echo PHP_VERSION;' 2>/dev/null || true)"
    candidate_mm="$(php_minor "$candidate")"
  fi

  if [[ -n "$candidate" ]]; then
    if version_ge "$candidate_mm" "8.3" && version_ge "8.5" "$candidate_mm"; then
      log "INFO" "PHP hệ thống đã đạt yêu cầu: $candidate."
      return 0
    fi
    log "WARN" "PHP hệ thống là $candidate (cần 8.3-8.5); sẽ thêm repo."
    needs_repo=1
  else
    case "$OS_FAMILY" in
      ubuntu) version_ge "$OS_VERSION" "24.04" || needs_repo=1 ;;
      debian) version_ge "$OS_VERSION" "13" || needs_repo=1 ;;
      rhel) version_ge "$OS_VERSION" "10" || needs_repo=1 ;;
    esac
  fi

  ((needs_repo)) || return 0

  log "INFO" "Thêm repo PHP cho $OS_FAMILY $OS_VERSION."
  case "$OS_FAMILY" in
    ubuntu)
      apt_install software-properties-common ca-certificates lsb-release apt-transport-https
      as_root add-apt-repository -y ppa:ondrej/php ||
        die "Không thêm được PPA ondrej/php."
      as_root env DEBIAN_FRONTEND=noninteractive apt-get update ||
        die "Không cập nhật được apt sau khi thêm PPA."
      ;;
    debian)
      apt_install ca-certificates curl gnupg lsb-release apt-transport-https
      as_root install -d -m 0755 /etc/apt/keyrings
      curl -fsSL https://packages.sury.org/php/apt.gpg |
        as_root tee /etc/apt/keyrings/sury-php.gpg >/dev/null ||
        die "Không tải được key Sury PHP."
      printf 'deb [signed-by=/etc/apt/keyrings/sury-php.gpg] https://packages.sury.org/php/ %s main\n' \
        "$(lsb_release -sc)" |
        as_root tee /etc/apt/sources.list.d/sury-php.list >/dev/null ||
        die "Không ghi được repo Sury PHP."
      as_root env DEBIAN_FRONTEND=noninteractive apt-get update ||
        die "Không cập nhật được apt sau khi thêm repo Sury."
      ;;
    rhel)
      dnf_install epel-release
      dnf_try dnf-plugins-core
      # Remi cần CRB/PowerTools cho một số dependency.
      as_root dnf config-manager --set-enabled crb >/dev/null 2>&1 ||
        as_root dnf config-manager --set-enabled powertools >/dev/null 2>&1 ||
        true
      dnf_try "https://rpms.remirepo.net/enterprise/remi-release-$(rpm -E '%{rhel}').rpm"
      as_root dnf module reset -y php >/dev/null 2>&1 || true
      if ! as_root dnf module enable -y php:remi-8.4 >/dev/null 2>&1; then
        log "WARN" "Không bật được module php:remi-8.4; sẽ dùng PHP mặc định của distro."
      fi
      ;;
  esac
}

install_stack() {
  local pkg
  local -a core_pkgs=() failed_pkgs=()
  case "$OS_FAMILY" in
    ubuntu | debian)
      # Chọn PHP 8.4 nếu có repo, ngược lại dùng gói mặc định.
      if apt-cache show php8.4-cli >/dev/null 2>&1; then
        PHP_VER="8.4"
        PHP_PREFIX="php8.4-"
      else
        PHP_VER=""
        PHP_PREFIX="php-"
      fi
      if [[ -n "$PHP_VER" ]]; then
        apt_install nginx mariadb-server redis-server cron curl tar bzip2 unzip \
          "${PHP_PREFIX}cli" "${PHP_PREFIX}fpm" "${PHP_PREFIX}mysql" \
          "${PHP_PREFIX}mbstring" "${PHP_PREFIX}xml" "${PHP_PREFIX}curl" \
          "${PHP_PREFIX}gd" "${PHP_PREFIX}zip" "${PHP_PREFIX}intl" \
          "${PHP_PREFIX}bcmath" "${PHP_PREFIX}gmp"
      else
        apt_install nginx mariadb-server redis-server cron curl tar bzip2 unzip \
          php-cli php-fpm php-mysql php-mbstring php-xml php-curl php-gd \
          php-zip php-intl php-bcmath php-gmp
      fi
      WEB_USER="www-data"
      # Lấy phiên bản PHP thực tế để dùng đúng đường dẫn cấu hình/socket.
      PHP_VER="$(php -r 'echo PHP_VERSION;' 2>/dev/null | cut -d. -f1,2 || true)"
      install_php_modules
      # lbzip2 giảm mạnh thời gian giải nén tarball bz2 (tùy chọn).
      apt_quiet lbzip2
      ;;
    rhel)
      # MariaDB 10.11 từ module nếu có (EL9 mặc định 10.5).
      as_root dnf module reset -y mariadb >/dev/null 2>&1 || true
      if as_root dnf module list mariadb 2>/dev/null | grep -q '10.11'; then
        as_root dnf module enable -y mariadb:10.11 >/dev/null 2>&1 || true
      fi
      # Tối ưu: 1 transaction cho cả stack; nếu lỗi thì cài lại từng gói
      # để biết chính xác gói nào thiếu thay vì hỏng cả bước cài đặt.
      core_pkgs=(nginx mariadb-server curl tar bzip2 unzip cronie
        php-cli php-fpm php-mysqlnd php-mbstring php-xml php-gd
        php-zip php-intl php-bcmath php-gmp php-process php-opcache)
      if ! dnf_install_raw "${core_pkgs[@]}"; then
        log "WARN" "Cài gộp thất bại; thử lại từng gói để tìm gói lỗi."
        failed_pkgs=()
        for pkg in "${core_pkgs[@]}"; do
          dnf_install_raw "$pkg" || failed_pkgs+=("$pkg")
        done
        ((${#failed_pkgs[@]} == 0)) ||
          die "Không cài được gói: ${failed_pkgs[*]}"
      fi
      # semanage là tùy chọn: script đã có fallback chcon khi thiếu.
      dnf_try policycoreutils-python-utils
      as_root dnf install -y redis >/dev/null 2>&1 ||
        as_root dnf install -y valkey >/dev/null 2>&1 ||
        log "WARN" "Không cài được Redis/valkey; Nextcloud vẫn chạy nhưng chậm hơn."
      for ext in redis apcu; do
        if php_has_module "$ext"; then
          log "INFO" "Module PHP đã có sẵn: ${ext}."
          continue
        fi
        dnf_try "php-pecl-$ext"
      done
      dnf_quiet lbzip2
      PHP_VER=""
      PHP_FPM_SOCK="/run/php-fpm/www.sock"
      WEB_USER="nginx"
      ;;
  esac
}

enable_services() {
  local svc
  for svc in mariadb nginx; do
    as_root systemctl enable --now "$svc" >/dev/null 2>&1 ||
      die "Không khởi động được dịch vụ $svc."
  done
  if [[ -n "$PHP_VER" ]]; then
    as_root systemctl enable --now "php${PHP_VER}-fpm" >/dev/null 2>&1 ||
      die "Không khởi động được php${PHP_VER}-fpm."
  else
    as_root systemctl enable --now php-fpm >/dev/null 2>&1 ||
      die "Không khởi động được php-fpm."
  fi
  as_root systemctl enable --now redis >/dev/null 2>&1 ||
    as_root systemctl enable --now valkey >/dev/null 2>&1 ||
    as_root systemctl enable --now redis-server >/dev/null 2>&1 ||
    log "WARN" "Không khởi động được Redis; Nextcloud vẫn chạy nhưng chậm hơn."
  as_root systemctl enable --now crond >/dev/null 2>&1 ||
    as_root systemctl enable --now cron >/dev/null 2>&1 || true
}

# ===== 7. Cấu hình PHP =====
configure_php() {
  local ini files=() dir
  if [[ "$OS_FAMILY" != "rhel" ]]; then
    files+=("/etc/php/$PHP_VER/fpm/php.ini" "/etc/php/$PHP_VER/cli/php.ini")
    PHP_SESSION_DIR="/var/lib/php/sessions"
  else
    files+=("/etc/php.ini" "/etc/php.d/99-nextcloud.ini")
    PHP_SESSION_DIR="/var/lib/php/session"
  fi

  for ini in "${files[@]}"; do
    if [[ ! -f "$ini" ]]; then
      as_root mkdir -p "$(dirname "$ini")"
      as_root touch "$ini"
    fi
    as_root sed -i \
      -e 's/^;*\s*memory_limit\s*=.*/memory_limit = 512M/' \
      -e 's/^;*\s*upload_max_filesize\s*=.*/upload_max_filesize = 10G/' \
      -e 's/^;*\s*post_max_size\s*=.*/post_max_size = 10G/' \
      -e 's/^;*\s*max_execution_time\s*=.*/max_execution_time = 3600/' \
      -e 's/^;*\s*max_input_time\s*=.*/max_input_time = 3600/' \
      "$ini"
  done

  # Ghim session.save_path để không phụ thuộc giá trị mặc định của từng distro.
  for ini in "${files[@]}"; do
    as_root sed -i -e '/^[[:space:]]*;*[[:space:]]*session\.save_path[[:space:]]*=/d' "$ini"
    printf 'session.save_path = %s\n' "$PHP_SESSION_DIR" | as_root tee -a "$ini" >/dev/null
  done

  # OPcache và giới hạn upload cho PHP-FPM.
  if [[ "$OS_FAMILY" != "rhel" ]]; then
    as_root tee "/etc/php/$PHP_VER/fpm/conf.d/99-nextcloud.ini" >/dev/null <<'INI'
opcache.enable=1
opcache.interned_strings_buffer=16
opcache.max_accelerated_files=10000
opcache.memory_consumption=128
opcache.save_comments=1
opcache.revalidate_freq=1
INI
    as_root systemctl restart "php${PHP_VER}-fpm" >/dev/null 2>&1 || true
  else
    as_root tee /etc/php.d/99-nextcloud.ini >/dev/null <<'INI'
memory_limit=512M
upload_max_filesize=10G
post_max_size=10G
max_execution_time=3600
opcache.enable=1
opcache.interned_strings_buffer=16
opcache.max_accelerated_files=10000
opcache.memory_consumption=128
opcache.save_comments=1
opcache.revalidate_freq=1
INI
    # Trên RHEL, php-fpm mặc định chạy user apache; đổi sang nginx để khớp file.
    if [[ "$OS_FAMILY" == "rhel" && -f /etc/php-fpm.d/www.conf ]]; then
      as_root sed -i \
        -e 's/^user\s*=.*/user = nginx/' \
        -e 's/^group\s*=.*/group = nginx/' \
        /etc/php-fpm.d/www.conf
      {
        printf '\n; Nextcloud LEMP\n'
        printf 'listen.owner = nginx\n'
        printf 'listen.group = nginx\n'
        printf 'listen.mode = 0660\n'
      } | as_root tee -a /etc/php-fpm.d/www.conf >/dev/null
    fi
    as_root systemctl restart php-fpm >/dev/null 2>&1 || true
  fi

  # php-fpm chạy bằng user web nên thư mục session phải thuộc user đó; nếu không
  # PHP không lưu được session và đăng nhập lặng lẽ quay lại trang /login.
  if [[ ! -d "$PHP_SESSION_DIR" ]]; then
    as_root install -d -m 1733 "$PHP_SESSION_DIR"
  fi
  as_root chown -R "$WEB_USER:$WEB_USER" "$PHP_SESSION_DIR"
  as_root chmod 1733 "$PHP_SESSION_DIR"

  if [[ "$OS_FAMILY" == "rhel" ]]; then
    for dir in /var/lib/php/opcache /var/lib/php/wsdlcache; do
      [[ -d "$dir" ]] || continue
      as_root chown -R "$WEB_USER:$WEB_USER" "$dir" >/dev/null 2>&1 || true
      as_root chmod 770 "$dir" >/dev/null 2>&1 || true
    done
    if command -v getenforce >/dev/null 2>&1 &&
      [[ "$(getenforce 2>/dev/null || true)" == "Enforcing" ]] &&
      command -v semanage >/dev/null 2>&1; then
      as_root semanage fcontext -a -t httpd_sys_rw_content_t "$PHP_SESSION_DIR(/.*)?" \
        >/dev/null 2>&1 ||
        as_root semanage fcontext -m -t httpd_sys_rw_content_t "$PHP_SESSION_DIR(/.*)?" \
          >/dev/null 2>&1 || true
      as_root restorecon -R "$PHP_SESSION_DIR" >/dev/null 2>&1 || true
    fi
  fi
  log "INFO" "Thư mục session PHP: $PHP_SESSION_DIR (thuộc $WEB_USER)."
}

collect_php_version() {
  PHP_VERSION="$(php -r 'echo PHP_VERSION;' 2>/dev/null || true)"
  [[ -n "$PHP_VERSION" ]] || PHP_VERSION="không đọc được"
}

# Đảm bảo PHP sau cài đặt nằm trong khoảng Nextcloud hỗ trợ.
verify_php_version() {
  local v mm
  v="$(php -r 'echo PHP_VERSION;' 2>/dev/null || true)"
  [[ -n "$v" ]] || die "Không tìm thấy PHP sau cài đặt."
  mm="$(php_minor "$v")"
  version_ge "$mm" "8.3" ||
    die "PHP $v thấp hơn 8.3. Cần thêm repo PHP mới hơn hoặc nâng OS."
  version_ge "8.5" "$mm" ||
    die "PHP $v cao hơn 8.5; Nextcloud 35 chưa hỗ trợ. Cần hạ PHP hoặc dùng bản Nextcloud phù hợp."
  PHP_VERSION="$v"
}

# ===== 8. MariaDB =====
configure_database() {
  local sql
  MYSQL_BIN="$(command -v mariadb 2>/dev/null || command -v mysql 2>/dev/null || true)"
  [[ -n "$MYSQL_BIN" ]] || die "Không tìm thấy client MariaDB/MySQL."

  if [[ -z "$NC_DB_PASS" ]]; then
    if command -v openssl >/dev/null 2>&1; then
      NC_DB_PASS="$(openssl rand -hex 16)"
    else
      NC_DB_PASS="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
    fi
  fi

  log "INFO" "Tạo database $NC_DB_NAME và user $NC_DB_USER."
  sql="CREATE DATABASE IF NOT EXISTS \`$NC_DB_NAME\` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
CREATE USER IF NOT EXISTS '$NC_DB_USER'@'localhost' IDENTIFIED BY '$NC_DB_PASS';
ALTER USER '$NC_DB_USER'@'localhost' IDENTIFIED BY '$NC_DB_PASS';
GRANT ALL PRIVILEGES ON \`$NC_DB_NAME\`.* TO '$NC_DB_USER'@'localhost';
FLUSH PRIVILEGES;"
  printf '%s\n' "$sql" | as_root "$MYSQL_BIN" ||
    die "Không tạo được database/user MariaDB."
  DB_VERSION="$("$MYSQL_BIN" --version 2>/dev/null | head -n 1 | tr -d '\r')"
  [[ -n "$DB_VERSION" ]] || DB_VERSION="không đọc được"
}

# ===== 9. Tải và cài Nextcloud =====
# Đọc phiên bản từ version.php của bản đã giải nén/cài.
nextcloud_version_from_dir() {
  local file="$1/version.php" ver=""
  [[ -r "$file" ]] || return 1
  ver="$(sed -n "s/.*OC_VersionString[[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" "$file" |
    head -n 1)"
  [[ -n "$ver" ]] || return 1
  printf '%s' "$ver"
}

# Phiên bản mới nhất trên download.nextcloud.com (bỏ qua bản rc/beta).
fetch_latest_nextcloud_version() {
  local listing
  listing="$(curl -fsSL --max-time 20 \
    https://download.nextcloud.com/server/releases/ 2>/dev/null || true)"
  [[ -n "$listing" ]] || return 1
  printf '%s' "$listing" |
    grep -o 'nextcloud-[0-9][0-9.]*\.tar\.bz2' |
    sed -e 's/^nextcloud-//' -e 's/\.tar\.bz2$//' |
    sort -V | tail -n 1
}

# Ứng viên tải tarball: official, GitHub releases, hoặc danh sách tự đặt.
mirror_candidates() {
  local ver="$1"
  if [[ -n "${NEXTCLOUD_TARBALL_URL:-}" ]]; then
    printf '%s\n' "$NEXTCLOUD_TARBALL_URL"
    return 0
  fi
  if [[ -n "${NEXTCLOUD_MIRRORS:-}" ]]; then
    # shellcheck disable=SC2086  # tách danh sách mirror theo khoảng trắng
    printf '%s\n' ${NEXTCLOUD_MIRRORS}
    return 0
  fi
  printf '%s\n' "https://download.nextcloud.com/server/releases/latest.tar.bz2"
  if [[ -n "$ver" ]]; then
    printf '%s\n' "https://github.com/nextcloud-releases/server/releases/download/v${ver}/nextcloud-${ver}.tar.bz2"
  fi
}

# Đo tốc độ thật bằng range 2 MB (cả official và GitHub đều hỗ trợ).
mirror_speed() {
  local url="$1" speed
  speed="$(curl -fsSL --range 0-2097151 --max-time 6 --connect-timeout 5 \
    -o /dev/null -w '%{speed_download}' "$url" 2>/dev/null || true)"
  [[ "$speed" =~ ^[0-9]+([.][0-9]+)?$ ]] || speed=0
  printf '%s' "$speed"
}

pick_nextcloud_mirror() {
  local ver="$1" url speed best_url="" best=0
  if [[ -n "${NEXTCLOUD_TARBALL_URL:-}" ]]; then
    NC_MIRROR_URL="$NEXTCLOUD_TARBALL_URL"
    log "INFO" "Dùng NEXTCLOUD_TARBALL_URL: $NC_MIRROR_URL"
    return 0
  fi
  if [[ "${NEXTCLOUD_MIRROR_TEST:-1}" != "1" ]]; then
    NC_MIRROR_URL="$(mirror_candidates "$ver" | head -n 1)"
    log "INFO" "Bỏ qua bench mirror; dùng: $NC_MIRROR_URL"
    return 0
  fi

  while IFS= read -r url; do
    [[ -n "$url" ]] || continue
    speed="$(mirror_speed "$url")"
    if awk -v s="$speed" 'BEGIN { exit !(s > 0) }'; then
      log "INFO" "Mirror $(human_mb "$speed")/s: $url"
    else
      log "WARN" "Không đo được tốc độ mirror: $url"
    fi
    if awk -v s="$speed" -v b="$best" 'BEGIN { exit !(s > b) }'; then
      best="$speed"
      best_url="$url"
    fi
  done <<<"$(mirror_candidates "$ver")"

  if [[ -n "$best_url" ]]; then
    NC_MIRROR_URL="$best_url"
    log "INFO" "Chọn mirror nhanh nhất ($(human_mb "$best")/s): $NC_MIRROR_URL"
  else
    NC_MIRROR_URL="https://download.nextcloud.com/server/releases/latest.tar.bz2"
    log "WARN" "Không bench được mirror nào; dùng mặc định: $NC_MIRROR_URL"
  fi
}

# Bắt đầu tải tarball ở nền, song song với bước cài package (tối ưu tốc độ).
start_nextcloud_download() {
  if [[ -f "$NC_DIR/config/config.php" ]]; then
    log "INFO" "Đã có $NC_DIR/config/config.php; không cần tải trước."
    return 0
  fi

  if ! command -v curl >/dev/null 2>&1; then
    log "INFO" "Chưa có curl; cài trước khi tải Nextcloud."
    if [[ "$OS_FAMILY" == "rhel" ]]; then
      dnf_install curl ca-certificates
    else
      apt_install curl ca-certificates
    fi
  fi

  NC_LATEST="$(fetch_latest_nextcloud_version 2>/dev/null || true)"
  if [[ -n "$NC_LATEST" ]]; then
    log "INFO" "Phiên bản Nextcloud mới nhất trên download.nextcloud.com: $NC_LATEST."
  else
    log "WARN" "Không đọc được danh sách phiên bản; sẽ báo theo version.php sau khi giải nén."
  fi

  pick_nextcloud_mirror "$NC_LATEST"
  NC_MIRROR_SHA_URL="${NC_MIRROR_URL}.sha256"

  NC_ARCHIVE="$(mktemp "${TMPDIR:-/tmp}/nextcloud.XXXXXX.tar.bz2")"
  NC_CURL_LOG="$(mktemp "${TMPDIR:-/tmp}/nextcloud-curl.XXXXXX.log")"
  NC_SIZE="$(curl -fsSI --max-time 20 "$NC_MIRROR_URL" 2>/dev/null |
    awk 'BEGIN { IGNORECASE = 1 } /^content-length:/ { gsub("\r", ""); print $2; exit }')"
  [[ "$NC_SIZE" =~ ^[0-9]+$ ]] || NC_SIZE=""
  if [[ -n "$NC_SIZE" ]]; then
    log "INFO" "Bắt đầu tải Nextcloud ở nền ($(human_mb "$NC_SIZE"), 1 tiến trình): $NC_ARCHIVE"
  else
    log "INFO" "Bắt đầu tải Nextcloud ở nền (không rõ dung lượng): $NC_ARCHIVE"
  fi
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 900 \
    "$NC_MIRROR_URL" -o "$NC_ARCHIVE" \
    >/dev/null 2>"$NC_CURL_LOG" &
  DOWNLOAD_PID=$!
}

human_mb() {
  awk -v b="${1:-0}" 'BEGIN { printf "%.1f MB", b / 1048576 }'
}

# In tiến độ tải để không bị "đứng hình" trong lúc chờ tiến trình nền.
log_download_progress() {
  local bytes=0 pct=""
  [[ -n "$NC_ARCHIVE" && -s "$NC_ARCHIVE" ]] || return 0
  bytes="$(stat -c %s "$NC_ARCHIVE" 2>/dev/null || printf '0')"
  if [[ "$NC_SIZE" =~ ^[0-9]+$ ]] && ((NC_SIZE > 0)); then
    pct=" (~$(( bytes * 100 / NC_SIZE ))%)"
  fi
  log "INFO" "Đang tải Nextcloud: $(human_mb "$bytes")${pct}."
}

download_nextcloud() {
  local archive latest_sha actual_sha installed="" decomp="" extracted=0 sha_url=""
  if [[ -f "$NC_DIR/config/config.php" ]]; then
    log "INFO" "Đã có $NC_DIR/config/config.php; bỏ qua tải Nextcloud."
    return 0
  fi

  if [[ -n "$DOWNLOAD_PID" ]]; then
    log "INFO" "Chờ tiến trình tải Nextcloud (chạy nền từ đầu) hoàn tất..."
    while kill -0 "$DOWNLOAD_PID" 2>/dev/null; do
      sleep 5
      log_download_progress
    done
    if ! wait "$DOWNLOAD_PID"; then
      DOWNLOAD_PID=""
      rm -f "$NC_ARCHIVE"
      NC_ARCHIVE=""
      if [[ -s "$NC_CURL_LOG" ]]; then
        printf '%s\n' '--- Lỗi tải Nextcloud (curl) ---' >&2
        tail -n 20 "$NC_CURL_LOG" | sed 's/^/  /' >&2
      fi
      die "Không tải được Nextcloud latest (curl thất bại)."
    fi
    DOWNLOAD_PID=""
    log_download_progress
    archive="$NC_ARCHIVE"
    NC_ARCHIVE=""
    log "INFO" "Đã tải xong tarball Nextcloud ($(human_mb "$(stat -c %s "$archive")"))."
  else
    archive="$(mktemp "${TMPDIR:-/tmp}/nextcloud.XXXXXX.tar.bz2")"
    NC_CURL_LOG="$(mktemp "${TMPDIR:-/tmp}/nextcloud-curl.XXXXXX.log")"
    log "INFO" "Tải Nextcloud latest từ ${NC_MIRROR_URL:-download.nextcloud.com}."
    if ! curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 600 \
      "${NC_MIRROR_URL:-https://download.nextcloud.com/server/releases/latest.tar.bz2}" \
      -o "$archive" 2>"$NC_CURL_LOG"; then
      if [[ -s "$NC_CURL_LOG" ]]; then
        printf '%s\n' '--- Lỗi tải Nextcloud (curl) ---' >&2
        tail -n 20 "$NC_CURL_LOG" | sed 's/^/  /' >&2
      fi
      die "Không tải được Nextcloud latest."
    fi
  fi

  for sha_url in "${NC_MIRROR_SHA_URL:-}" \
    "https://download.nextcloud.com/server/releases/latest.tar.bz2.sha256"; do
    [[ -n "$sha_url" ]] || continue
    latest_sha="$(curl -fsSL --max-time 30 "$sha_url" 2>/dev/null |
      awk '{ print $1; exit }' || true)"
    [[ -n "$latest_sha" ]] && break
  done
  if [[ -n "$latest_sha" ]]; then
    actual_sha="$(sha256sum "$archive" | awk '{ print $1 }')"
    if [[ "$actual_sha" != "$latest_sha" ]]; then
      rm -f "$archive"
      die "SHA-256 không khớp: mong đợi $latest_sha, nhận $actual_sha."
    fi
    log "INFO" "Đã xác minh SHA-256 của tarball."
  else
    log "WARN" "Không tải được file SHA-256; bỏ qua kiểm tra toàn vẹn."
  fi

  if [[ -d "$NC_DIR" && -n "$(ls -A "$NC_DIR" 2>/dev/null)" ]]; then
    rm -f "$archive"
    die "$NC_DIR đã tồn tại và không trống. Di chuyển hoặc xoá trước khi cài."
  fi

  # Giải nén song song bằng lbzip2/pbzip2 nếu có; tar -xjf là phương án dự phòng.
  if command -v lbzip2 >/dev/null 2>&1; then
    decomp="lbzip2"
  elif command -v pbzip2 >/dev/null 2>&1; then
    decomp="pbzip2"
  fi

  as_root mkdir -p "$(dirname "$NC_DIR")"
  if [[ -n "$decomp" ]]; then
    if "$decomp" -dc "$archive" | as_root tar -xf - -C "$(dirname "$NC_DIR")"; then
      extracted=1
      log "INFO" "Đã giải nén bằng $decomp."
    else
      log "WARN" "Giải nén bằng $decomp thất bại; thử lại bằng tar -xjf."
    fi
  fi
  if ((extracted == 0)); then
    as_root tar -xjf "$archive" -C "$(dirname "$NC_DIR")" ||
      {
        rm -f "$archive"
        die "Không giải nén được Nextcloud."
      }
  fi
  rm -f "$archive"

  if installed="$(nextcloud_version_from_dir "$NC_DIR")"; then
    log "INFO" "Đã giải nén Nextcloud $installed."
    if [[ -n "$NC_LATEST" && "$installed" != "$NC_LATEST" ]]; then
      log "WARN" "Bản tải về ($installed) khác bản mới nhất ghi nhận ($NC_LATEST)."
    fi
  fi

  as_root chown -R "$WEB_USER:$WEB_USER" "$NC_DIR"
  as_root chmod -R u+rwX,go-rwx "$NC_DIR"
  as_root mkdir -p "$NC_DATA"
  as_root chown -R "$WEB_USER:$WEB_USER" "$NC_DATA"
  as_root chmod 750 "$NC_DATA"
}

# ===== 10. Nginx + PHP-FPM =====
configure_nginx() {
  local conf="/etc/nginx/conf.d/nextcloud.conf" max_body="10G" sock=""

  # Tìm socket PHP-FPM thực tế (Debian/Ubuntu có tên theo phiên bản).
  if [[ "$OS_FAMILY" != "rhel" ]]; then
    for sock in /run/php/php*-fpm.sock; do
      [[ -S "$sock" ]] && PHP_FPM_SOCK="$sock"
    done
  fi
  [[ -n "$PHP_FPM_SOCK" ]] ||
    die "Không tìm thấy socket PHP-FPM. Kiểm tra: systemctl status php*-fpm."

  # Nếu dùng cổng 80, tắt site mặc định của Nginx trên Debian/Ubuntu.
  if [[ "$NC_HTTP_PORT" == "80" && "$OS_FAMILY" != "rhel" &&
    -e /etc/nginx/sites-enabled/default ]]; then
    log "INFO" "Tắt site Nginx mặc định để dùng cổng 80."
    as_root rm -f /etc/nginx/sites-enabled/default
  fi
  if [[ "$NC_HTTP_PORT" == "80" && "$OS_FAMILY" == "rhel" ]]; then
    log "WARN" "Cổng 80 trên RHEL có thể bị server mặc định của Nginx chiếm; nên dùng cổng khác."
  fi

  log "INFO" "Ghi cấu hình Nginx cho cổng $NC_HTTP_PORT (socket $PHP_FPM_SOCK)."
  as_root tee "$conf" >/dev/null <<EOF
upstream php-handler {
    server unix:$PHP_FPM_SOCK;
}

server {
    listen $NC_HTTP_PORT;
    server_name _;

    root $NC_DIR;
    index index.php index.html /index.php\$request_uri;
    client_max_body_size $max_body;

    access_log /var/log/nginx/nextcloud.access.log;
    error_log  /var/log/nginx/nextcloud.error.log;

    # Nextcloud 30+ dùng ES module (.mjs); nhiều bản nginx không map sẵn
    # nên trả application/octet-stream và trình duyệt chặn -> Settings trắng.
    location ~* \.mjs\$ {
        types { application/javascript mjs; }
        default_type application/javascript;
        try_files \$uri /index.php\$request_uri;
        access_log off;
    }

    location = /robots.txt { allow all; log_not_found off; access_log off; }
    location ^~ /.well-known {
        location = /.well-known/carddav { return 301 /remote.php/dav/; }
        location = /.well-known/caldav { return 301 /remote.php/dav/; }
        location = /.well-known/webfinger { return 301 /index.php\$request_uri; }
        location = /.well-known/nodeinfo { return 301 /index.php\$request_uri; }
        try_files \$uri \$uri/ =404;
    }
    location ~ ^/(?:build|tests|config|lib|3rdparty|templates|data)(?:$|/) { return 404; }
    location ~ ^/(?:\.|autotest|occ|issue|indie|db_|console) { return 404; }

    location / {
        try_files \$uri \$uri/ /index.php\$request_uri;
    }

    location ~ \.php(?:$|/) {
        fastcgi_split_path_info ^(.+?\.php)(/.*)\$;
        set \$path_info \$fastcgi_path_info;
        try_files \$fastcgi_script_name =404;
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_param PATH_INFO \$path_info;
        fastcgi_param modHeadersAvailable true;
        fastcgi_param front_controller_active true;
        fastcgi_pass php-handler;
        fastcgi_intercept_errors on;
        fastcgi_request_buffering off;
        fastcgi_read_timeout 3600;
    }
}
EOF

  if command -v nginx >/dev/null 2>&1; then
    as_root nginx -t || die "Cấu hình Nginx không hợp lệ."
    as_root systemctl reload nginx || die "Không reload được Nginx."
  fi
}

# ===== 11. Cài Nextcloud bằng occ =====
install_nextcloud() {
  local out ver
  if [[ -f "$NC_DIR/config/config.php" && "$PRIMARY_CONFIG_CREATED" != "1" ]]; then
    log "INFO" "Đã có config.php; bỏ qua bước cài Nextcloud."
    return 0
  fi
  [[ -n "$ADMIN_PASS" ]] || ADMIN_PASS="$(random_pass)"
  log "INFO" "Chạy occ maintenance:install."
  if ! out="$(as_web_user php "$NC_DIR/occ" maintenance:install \
    --database mysql \
    --database-name "$NC_DB_NAME" \
    --database-user "$NC_DB_USER" \
    --database-pass "$NC_DB_PASS" \
    --admin-user "$ADMIN_USER" \
    --admin-pass "$ADMIN_PASS" \
    --data-dir "$NC_DATA" 2>&1)"; then
    die "occ maintenance:install thất bại: ${out:-không có output}"
  fi

  if ver="$(nextcloud_version_from_dir "$NC_DIR")"; then
    if [[ -n "$NC_LATEST" && "$ver" == "$NC_LATEST" ]]; then
      log "INFO" "Đã cài Nextcloud $ver (đúng bản mới nhất)."
    else
      log "INFO" "Đã cài Nextcloud $ver."
    fi
  fi
}

random_pass() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 12
  else
    od -An -N12 -tx1 /dev/urandom | tr -d ' \n'
  fi
}

# Chạy occ với quyền web user.
occ() {
  as_web_user php "$NC_DIR/occ" "$@"
}

php_module_loaded() {
  local name="$1"
  # shellcheck disable=SC2016  # $argv là biến PHP, không phải shell
  as_web_user php -r 'exit(extension_loaded($argv[1]) ? 0 : 1);' "$name" 2>/dev/null
}

redis_service_active() {
  local svc
  for svc in redis valkey redis-server; do
    if as_root systemctl is-active --quiet "$svc" 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

# Redis có thể chưa sẵn sàng ngay sau khi cài package; thử lại vài lần,
# đồng thời tự bật service/load extension nếu còn thiếu.
wait_for_redis() {
  for _ in 1 2 3; do
    if php_module_loaded redis && redis_service_active; then
      return 0
    fi
    if ! redis_service_active; then
      as_root systemctl start redis >/dev/null 2>&1 ||
        as_root systemctl start valkey >/dev/null 2>&1 ||
        as_root systemctl start redis-server >/dev/null 2>&1 || true
    fi
    if ! php_module_loaded redis && command -v phpenmod >/dev/null 2>&1; then
      as_root phpenmod -v "$PHP_VER" redis >/dev/null 2>&1 || true
      as_root systemctl restart "php${PHP_VER}-fpm" >/dev/null 2>&1 || true
    fi
    sleep 1
  done
  php_module_loaded redis && redis_service_active
}

# Gộp nhiều key config vào 1 lần bootstrap PHP, thay vì mỗi key gọi occ một lần.
# Nhận các cặp key=value trên argv; giá trị toàn chữ số được lưu dạng int.
oc_set_system_values() {
  (($# > 0)) || return 0
  # shellcheck disable=SC2016  # $argv là biến PHP, không phải shell
  as_web_user php -r '
    define("OC_CONSOLE", true);
    require $argv[1] . "/lib/base.php";
    $cfg = \OCP\Server::get(\OCP\IConfig::class);
    $changed = 0;
    foreach (array_slice($argv, 2) as $pair) {
      $pos = strpos($pair, "=");
      if ($pos === false) {
        continue;
      }
      $key = substr($pair, 0, $pos);
      $val = substr($pair, $pos + 1);
      if (preg_match("/^-?[0-9]+$/", $val) === 1) {
        $val = (int)$val;
      }
      $cfg->setSystemValue($key, $val);
      $changed++;
    }
    exit($changed > 0 ? 0 : 1);
  ' "$NC_DIR" "$@"
}

# Ghi config theo lô; nếu bootstrap PHP lỗi thì quay lại occ cho từng key.
oc_config_sets() {
  local pair key val
  (($# > 0)) || return 0
  if oc_set_system_values "$@"; then
    return 0
  fi
  log "WARN" "Không ghi config theo lô; thử lại bằng occ config:system:set."
  for pair in "$@"; do
    key="${pair%%=*}"
    val="${pair#*=}"
    occ config:system:set "$key" --value="$val" >/dev/null || return 1
  done
}

# Bật APCu + Redis cho Nextcloud khi extension/dịch vụ có sẵn.
configure_memcache() {
  local -a parts=() sets=()
  local ext_note svc_note
  CACHE_STATUS=""

  if php_module_loaded apcu; then
    parts+=("APCu")
    sets+=('memcache.local=\OC\Memcache\APCu')
  fi

  if wait_for_redis; then
    parts+=("Redis")
    sets+=('memcache.distributed=\OC\Memcache\Redis' 'memcache.locking=\OC\Memcache\Redis')
    occ config:system:set redis host --value=127.0.0.1 >/dev/null ||
      log "WARN" "Không đặt được redis host."
    occ config:system:set redis port --type=integer --value=6379 >/dev/null ||
      log "WARN" "Không đặt được redis port."
  else
    ext_note="thiếu"
    svc_note="tắt"
    if php_module_loaded redis; then ext_note="có"; fi
    if redis_service_active; then svc_note="chạy"; fi
    log "WARN" "Không bật được Redis cache (extension: $ext_note; service: $svc_note); dùng file locking mặc định."
  fi

  if ((${#sets[@]} > 0)); then
    oc_config_sets "${sets[@]}" ||
      log "WARN" "Không ghi được cấu hình memcache."
  fi

  if ((${#parts[@]} > 0)); then
    CACHE_STATUS="$(IFS=', '; printf '%s' "${parts[*]}")"
    log "INFO" "Đã bật cache cho Nextcloud: $CACHE_STATUS."
  fi
}

configure_nextcloud() {
  local url
  local -a sets=()
  SERVER_IP="$(detect_ip 2>/dev/null || true)"
  [[ -n "$SERVER_IP" ]] || SERVER_IP="localhost"

  occ config:system:set trusted_domains 0 --value=localhost >/dev/null
  occ config:system:set trusted_domains 1 --value="$SERVER_IP" >/dev/null ||
    die "Không thêm được trusted domain $SERVER_IP."
  url="http://$SERVER_IP"
  if [[ "$NC_HTTP_PORT" != "80" ]]; then
    url="$url:$NC_HTTP_PORT"
  fi
  # Nextcloud bỏ cổng khi dựng URL tuyệt đối (Location, link trong mail),
  # nên phải ép host:port bằng overwritehost khi không dùng cổng 80.
  sets+=("overwrite.cli.url=$url" "overwriteprotocol=http" "maintenance_window_start=1")
  if [[ "$NC_HTTP_PORT" != "80" ]]; then
    sets+=("overwritehost=$SERVER_IP:$NC_HTTP_PORT")
  else
    occ config:system:delete overwritehost >/dev/null 2>&1 || true
  fi
  oc_config_sets "${sets[@]}" ||
    die "Không ghi được cấu hình Nextcloud (overwrite.cli.url/overwritehost)."
  configure_memcache
  occ background:cron >/dev/null || log "WARN" "Không đặt được background job mode cron."

  as_root tee /etc/cron.d/nextcloud >/dev/null <<EOF
*/5 * * * * $WEB_USER php -f $NC_DIR/cron.php
EOF
  as_root chmod 644 /etc/cron.d/nextcloud
}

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

# ===== 12. S3 Primary storage =====
php_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\'/\\\'}"
  printf '%s' "$s"
}

random_alnum() {
  local n="$1"
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 $((n * 2)) | tr -dc 'A-Za-z0-9' | head -c "$n"
  else
    tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$n"
  fi
}

# Hỏi cấu hình S3 qua /dev/tty để chạy được khi gọi bằng curl | bash.
open_prompt_fd() {
  case "${NEXTCLOUD_S3_NONINTERACTIVE:-0}" in
    1 | true | yes | on) return 1 ;;
  esac
  { exec 3</dev/tty; } 2>/dev/null || return 1
  { exec 4>/dev/tty; } 2>/dev/null || {
    exec 3<&- 2>/dev/null || true
    return 1
  }
  return 0
}

close_prompt_fd() {
  exec 3<&- 2>/dev/null || true
  exec 4>&- 2>/dev/null || true
}

trim_spaces() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

ask_value() {
  local label="$1" default="${2:-}" value=""
  if [[ -n "$default" ]]; then
    printf '%s [%s]: ' "$label" "$default" >&4
  else
    printf '%s: ' "$label" >&4
  fi
  IFS= read -r value <&3 || die "Đã hủy nhập cấu hình S3."
  value="$(trim_spaces "$value")"
  PROMPT_VALUE="${value:-$default}"
}

ask_required() {
  local label="$1" default="${2:-}"
  while :; do
    ask_value "$label" "$default"
    [[ -n "$PROMPT_VALUE" ]] && return 0
    printf 'Giá trị không được để trống.\n' >&4
  done
}

ask_secret() {
  local label="$1" value=""
  while :; do
    printf '%s: ' "$label" >&4
    IFS= read -r value <&3 || die "Đã hủy nhập cấu hình S3."
    printf '\n' >&4
    [[ -n "$value" ]] && break
    printf 'Giá trị không được để trống.\n' >&4
  done
  PROMPT_VALUE="$value"
}

ask_yes_no() {
  local label="$1" default="$2" hint="y/N" value=""
  [[ "$default" == "true" ]] && hint="Y/n"
  while :; do
    printf '%s [%s]: ' "$label" "$hint" >&4
    IFS= read -r value <&3 || die "Đã hủy nhập cấu hình S3."
    value="$(trim_spaces "${value:-$default}")"
    case "${value,,}" in
      y | yes | true | 1) PROMPT_VALUE="true"; return 0 ;;
      n | no | false | 0) PROMPT_VALUE="false"; return 0 ;;
      *) printf 'Nhập y hoặc n.\n' >&4 ;;
    esac
  done
}

ask_provider() {
  local default="$1" value=""
  while :; do
    printf 'Loại S3:\n  1) Amazon S3\n  2) S3 compatible storage (MinIO/Ceph/R2/khác)\nChọn [%s]: ' "$default" >&4
    IFS= read -r value <&3 || die "Đã hủy nhập cấu hình S3."
    value="$(trim_spaces "${value:-$default}")"
    case "$value" in
      1 | amazon | aws) PROMPT_VALUE="amazon"; return 0 ;;
      2 | custom | other) PROMPT_VALUE="custom"; return 0 ;;
      *) printf 'Nhập 1 hoặc 2.\n' >&4 ;;
    esac
  done
}

# Tách host/port/scheme từ endpoint người dùng nhập.
parse_endpoint() {
  local input="$1"
  ENDPOINT_SSL="true"
  ENDPOINT_PORT=""
  case "$input" in
    http://* | HTTP://*) ENDPOINT_SSL="false"; input="${input#*://}" ;;
    https://* | HTTPS://*) ENDPOINT_SSL="true"; input="${input#*://}" ;;
  esac
  input="${input%%/*}"
  input="${input%%\?*}"
  if [[ "$input" =~ ^([^:]+):([0-9]+)$ ]]; then
    ENDPOINT_HOST="${BASH_REMATCH[1]}"
    ENDPOINT_PORT="${BASH_REMATCH[2]}"
  else
    ENDPOINT_HOST="$input"
  fi
  [[ "$ENDPOINT_HOST" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
  if [[ -n "$ENDPOINT_PORT" ]]; then
    ((10#$ENDPOINT_PORT >= 1 && 10#$ENDPOINT_PORT <= 65535)) || return 1
  fi
  return 0
}

# In ví dụ path-style và virtual-hosted style theo endpoint/bucket thực tế.
show_path_style_examples() {
  local host="$1" ssl="$2" port="$3" bucket="$4"
  local scheme="https" port_part=""
  [[ "$ssl" == "false" ]] && scheme="http"
  if [[ -n "$port" ]]; then
    if [[ "$scheme" == "https" && "$port" == "443" ]] ||
      [[ "$scheme" == "http" && "$port" == "80" ]]; then
      port_part=""
    else
      port_part=":$port"
    fi
  fi
  printf '  Addressing model:\n' >&4
  printf '    Path-style     (Y): %s://%s%s/%s/<object>\n' \
    "$scheme" "$host" "$port_part" "$bucket" >&4
  printf '    Virtual-hosted (N): %s://%s.%s%s/<object>\n' \
    "$scheme" "$bucket" "$host" "$port_part" >&4
}

normalize_bool() {
  case "$1" in
    1 | true | yes | on) BOOL_VALUE="true" ;;
    0 | false | no | off) BOOL_VALUE="false" ;;
    *)
      BOOL_VALUE=""
      return 1
      ;;
  esac
}

normalize_signature() {
  case "${1,,}" in
    v2 | 2 | s3) SIGNATURE_VALUE="v2" ;;
    v4 | 4 | latest | "") SIGNATURE_VALUE="v4" ;;
    *)
      SIGNATURE_VALUE=""
      return 1
      ;;
  esac
}

ask_signature() {
  local default="$1" default_choice="1" value=""
  [[ "$default" == "v2" ]] && default_choice="2"
  while :; do
    printf 'Signature version (S3):\n  1) v4 (khuyến nghị, mặc định)\n  2) v2 (legacy, chỉ provider cũ)\nChọn [%s]: ' "$default_choice" >&4
    IFS= read -r value <&3 || die "Đã hủy nhập cấu hình S3."
    value="$(trim_spaces "${value:-$default_choice}")"
    case "${value,,}" in
      1 | v4 | 4) PROMPT_VALUE="v4"; return 0 ;;
      2 | v2) PROMPT_VALUE="v2"; return 0 ;;
      *) printf 'Nhập 1 hoặc 2.\n' >&4 ;;
    esac
  done
}

# Tên bucket phải theo chuẩn AWS S3, kể cả với S3-compatible.
validate_bucket_name() {
  local name="$1"
  [[ "$name" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || return 1
  [[ "$name" != *".."* ]] || return 1
  [[ "$name" != *"_"* ]] || return 1
  [[ ! "$name" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  return 0
}

# Hỏi cấu hình S3 từng phần; chỉ gọi khi đã mở fd 3/4 bởi open_prompt_fd.
prompt_s3_config() {
  local env_bucket="${NEXTCLOUD_S3_BUCKET:-}"
  local env_access="${NEXTCLOUD_S3_ACCESS_KEY:-${NEXTCLOUD_S3_KEY:-}}"
  local env_secret="${NEXTCLOUD_S3_SECRET_KEY:-${NEXTCLOUD_S3_SECRET:-}}"
  local env_hostname="${NEXTCLOUD_S3_HOSTNAME:-${NEXTCLOUD_S3_ENDPOINT:-}}"
  local bucket="$env_bucket" access="$env_access" secret="$env_secret"
  local provider region="" hostname="" port="" ssl="true" path_style="false"
  local autocreate="true" signature="v4" default_ssl="true" default_path="true"
  local default_autocreate="true" default_provider=1 default_signature="v4"
  local default_port="443" endpoint=""

  printf '\n' >&4
  printf 'Cấu hình S3 Primary Storage\n' >&4
  printf 'Nhấn Enter để dùng giá trị trong ngoặc hoặc mặc định.\n' >&4
  printf 'Bucket phải mới và hoàn toàn trống; file có sẵn trong bucket không dùng được cho Primary.\n' >&4

  # 1. Hỏi loại S3 trước.
  if [[ -n "$env_hostname" ]]; then
    default_provider=2
  fi
  ask_provider "$default_provider"
  provider="$PROMPT_VALUE"

  if [[ "$provider" == "amazon" ]]; then
    if [[ -n "${NEXTCLOUD_S3_REGION:-}" ]]; then
      printf 'Region: %s (từ biến môi trường)\n' "$NEXTCLOUD_S3_REGION" >&4
      region="$NEXTCLOUD_S3_REGION"
    else
      ask_value "Region Amazon (Enter = eu-west-1)" "eu-west-1"
      region="$PROMPT_VALUE"
      [[ -n "$region" ]] || region="eu-west-1"
    fi
  else
    while :; do
      if [[ -n "$env_hostname" ]]; then
        endpoint="$env_hostname"
        printf 'API endpoint: %s (từ biến môi trường)\n' "$endpoint" >&4
      else
        ask_required "API endpoint (hostname gốc, ví dụ https://s3.example.com:9000)"
        endpoint="$PROMPT_VALUE"
      fi
      if parse_endpoint "$endpoint"; then
        break
      fi
      printf 'API endpoint không hợp lệ. Nhập hostname/IP, có thể kèm port.\n' >&4
      if [[ -n "$env_hostname" ]]; then
        env_hostname=""
        unset NEXTCLOUD_S3_HOSTNAME NEXTCLOUD_S3_ENDPOINT
      fi
    done
    hostname="$ENDPOINT_HOST"
    default_ssl="$ENDPOINT_SSL"

    if [[ -n "${NEXTCLOUD_S3_REGION:-}" ]]; then
      printf 'Region: %s (từ biến môi trường)\n' "$NEXTCLOUD_S3_REGION" >&4
      region="$NEXTCLOUD_S3_REGION"
    else
      ask_value "Region S3 compatible (ví dụ HN, HCM; để trống nếu không rõ)" ""
      region="$PROMPT_VALUE"
    fi

    if [[ -n "${NEXTCLOUD_S3_USE_SSL:-}" ]]; then
      if normalize_bool "$NEXTCLOUD_S3_USE_SSL"; then
        ssl="$BOOL_VALUE"
        printf 'Dùng HTTPS: %s (từ biến môi trường)\n' "$ssl" >&4
      else
        printf 'NEXTCLOUD_S3_USE_SSL không hợp lệ; vui lòng nhập lại.\n' >&4
        unset NEXTCLOUD_S3_USE_SSL
        ask_yes_no "Dùng HTTPS (SSL/TLS)" "$default_ssl"
        ssl="$PROMPT_VALUE"
      fi
    else
      ask_yes_no "Dùng HTTPS (SSL/TLS)" "$default_ssl"
      ssl="$PROMPT_VALUE"
    fi

    if [[ -n "${NEXTCLOUD_S3_PORT:-}" ]]; then
      if [[ "$NEXTCLOUD_S3_PORT" =~ ^[0-9]+$ ]] &&
        ((10#$NEXTCLOUD_S3_PORT >= 1 && 10#$NEXTCLOUD_S3_PORT <= 65535)); then
        printf 'Port: %s (từ biến môi trường)\n' "$NEXTCLOUD_S3_PORT" >&4
        port="$NEXTCLOUD_S3_PORT"
      else
        printf 'NEXTCLOUD_S3_PORT không hợp lệ; vui lòng nhập lại.\n' >&4
        unset NEXTCLOUD_S3_PORT
      fi
    fi
    if [[ -z "$port" ]]; then
      if [[ -n "$ENDPOINT_PORT" ]]; then
        default_port="$ENDPOINT_PORT"
      elif [[ "$ssl" == "true" ]]; then
        default_port="443"
      else
        default_port="80"
      fi
      while :; do
        ask_value "Port" "$default_port"
        port="$PROMPT_VALUE"
        if [[ "$port" =~ ^[0-9]+$ ]] && ((10#$port >= 1 && 10#$port <= 65535)); then
          break
        fi
        printf 'Port không hợp lệ; nhập số trong khoảng 1-65535.\n' >&4
      done
    fi
  fi

  # 2. Thông tin bucket và xác thực.
  if [[ -n "$bucket" ]]; then
    if validate_bucket_name "$bucket"; then
      printf 'Bucket S3: %s (từ biến môi trường)\n' "$bucket" >&4
    else
      printf 'Bucket từ biến môi trường không hợp lệ; vui lòng nhập lại.\n' >&4
      unset NEXTCLOUD_S3_BUCKET
      bucket=""
    fi
  fi
  if [[ -z "$bucket" ]]; then
    while :; do
      ask_required "Bucket S3"
      bucket="$PROMPT_VALUE"
      if validate_bucket_name "$bucket"; then
        break
      fi
      printf 'Bucket không hợp lệ: dùng 3-63 ký tự, chữ thường, số, dấu chấm/gạch ngang; không dùng dấu _.\n' >&4
    done
  fi

  if [[ -n "$access" ]]; then
    printf 'Access Key ID: %s (từ biến môi trường)\n' "$access" >&4
  else
    ask_required "Access Key ID"
    access="$PROMPT_VALUE"
  fi
  if [[ -n "$secret" ]]; then
    printf 'Secret Access Key: %s (từ biến môi trường)\n' "$secret" >&4
  else
    ask_secret "Secret Access Key"
    secret="$PROMPT_VALUE"
  fi

  # 3. Addressing model, chỉ với S3 compatible. Ví dụ dùng bucket thật.
  if [[ "$provider" == "custom" ]]; then
    show_path_style_examples "$hostname" "$ssl" "$port" "$bucket"
    if [[ -n "${NEXTCLOUD_S3_PATH_STYLE:-}" ]]; then
      if normalize_bool "$NEXTCLOUD_S3_PATH_STYLE"; then
        default_path="$BOOL_VALUE"
        path_style="$default_path"
        printf 'Path-style (Addressing model): %s (từ biến môi trường)\n' "$path_style" >&4
      else
        printf 'NEXTCLOUD_S3_PATH_STYLE không hợp lệ; vui lòng nhập lại.\n' >&4
        unset NEXTCLOUD_S3_PATH_STYLE
        ask_yes_no "Dùng path-style (Addressing model)" "$default_path"
        path_style="$PROMPT_VALUE"
      fi
    else
      ask_yes_no "Dùng path-style (Addressing model)" "$default_path"
      path_style="$PROMPT_VALUE"
    fi
  fi

  # 4. Kiểu chữ ký.
  if normalize_signature "${NEXTCLOUD_S3_SIGNATURE:-v4}"; then
    default_signature="$SIGNATURE_VALUE"
  else
    default_signature="v4"
  fi
  if [[ -n "${NEXTCLOUD_S3_SIGNATURE:-}" ]]; then
    if normalize_signature "$NEXTCLOUD_S3_SIGNATURE"; then
      signature="$SIGNATURE_VALUE"
      printf 'Signature version: %s (từ biến môi trường)\n' "$signature" >&4
    else
      printf 'NEXTCLOUD_S3_SIGNATURE không hợp lệ; vui lòng nhập lại.\n' >&4
      unset NEXTCLOUD_S3_SIGNATURE
      ask_signature "$default_signature"
      signature="$PROMPT_VALUE"
    fi
  else
    ask_signature "$default_signature"
    signature="$PROMPT_VALUE"
  fi
  if [[ "$signature" == "v2" ]]; then
    printf 'Lưu ý: v2 là legacy. Chỉ chọn v2 nếu provider hoặc S3 Browser đang dùng v2; nếu không rõ, chọn v4.\n' >&4
  fi

  # 5. Tự tạo bucket.
  if normalize_bool "${NEXTCLOUD_S3_AUTOCREATE:-true}"; then
    default_autocreate="$BOOL_VALUE"
  else
    default_autocreate="true"
  fi
  if [[ -n "${NEXTCLOUD_S3_AUTOCREATE:-}" ]]; then
    if normalize_bool "$NEXTCLOUD_S3_AUTOCREATE"; then
      autocreate="$BOOL_VALUE"
      printf 'Tự tạo bucket: %s (từ biến môi trường)\n' "$autocreate" >&4
    else
      printf 'NEXTCLOUD_S3_AUTOCREATE không hợp lệ; vui lòng nhập lại.\n' >&4
      unset NEXTCLOUD_S3_AUTOCREATE
      ask_yes_no "Tự tạo bucket nếu chưa có" "$default_autocreate"
      autocreate="$PROMPT_VALUE"
    fi
  else
    ask_yes_no "Tự tạo bucket nếu chưa có" "$default_autocreate"
    autocreate="$PROMPT_VALUE"
  fi

  S3_BUCKET="$bucket"
  S3_ACCESS_KEY="$access"
  S3_SECRET_KEY="$secret"
  S3_HOSTNAME="$hostname"
  S3_REGION="$region"
  S3_PORT="$port"
  S3_USE_SSL="$ssl"
  S3_PATH_STYLE="$path_style"
  S3_AUTOCREATE="$autocreate"
  S3_SIGNATURE="$signature"
}

normalize_s3_values() {
  if ! normalize_bool "$S3_USE_SSL"; then
    S3_VALIDATION_ERROR="NEXTCLOUD_S3_USE_SSL không hợp lệ: $S3_USE_SSL."
    return 1
  fi
  S3_USE_SSL="$BOOL_VALUE"
  if ! normalize_bool "$S3_PATH_STYLE"; then
    S3_VALIDATION_ERROR="NEXTCLOUD_S3_PATH_STYLE không hợp lệ: $S3_PATH_STYLE."
    return 1
  fi
  S3_PATH_STYLE="$BOOL_VALUE"
  if ! normalize_bool "$S3_AUTOCREATE"; then
    S3_VALIDATION_ERROR="NEXTCLOUD_S3_AUTOCREATE không hợp lệ: $S3_AUTOCREATE."
    return 1
  fi
  S3_AUTOCREATE="$BOOL_VALUE"
  if ! normalize_signature "$S3_SIGNATURE"; then
    S3_VALIDATION_ERROR="NEXTCLOUD_S3_SIGNATURE chỉ nhận v4 hoặc v2: $S3_SIGNATURE."
    return 1
  fi
  S3_SIGNATURE="$SIGNATURE_VALUE"
  return 0
}

validate_s3_values() {
  if [[ -z "$S3_BUCKET" || -z "$S3_ACCESS_KEY" || -z "$S3_SECRET_KEY" ]]; then
    S3_VALIDATION_ERROR="Thiếu thông tin S3 bắt buộc (bucket, access key, secret key)."
    return 1
  fi
  if ! validate_bucket_name "$S3_BUCKET"; then
    S3_VALIDATION_ERROR="Bucket S3 không hợp lệ: $S3_BUCKET (3-63 ký tự, chữ thường, số, dấu chấm/gạch ngang, không dùng dấu _)."
    return 1
  fi
  if [[ "$S3_HOSTNAME" == http://* || "$S3_HOSTNAME" == https://* || "$S3_HOSTNAME" == */* ]]; then
    S3_VALIDATION_ERROR="NEXTCLOUD_S3_HOSTNAME chỉ nhận hostname, không kèm scheme/đường dẫn: $S3_HOSTNAME."
    return 1
  fi
  if [[ -n "$S3_HOSTNAME" && ! "$S3_HOSTNAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    S3_VALIDATION_ERROR="NEXTCLOUD_S3_HOSTNAME không hợp lệ: $S3_HOSTNAME."
    return 1
  fi
  if [[ -n "$S3_PORT" ]]; then
    if [[ ! "$S3_PORT" =~ ^[0-9]+$ ]]; then
      S3_VALIDATION_ERROR="NEXTCLOUD_S3_PORT phải là số: $S3_PORT."
      return 1
    fi
    if ! ((10#$S3_PORT >= 1 && 10#$S3_PORT <= 65535)); then
      S3_VALIDATION_ERROR="NEXTCLOUD_S3_PORT phải trong khoảng 1-65535: $S3_PORT."
      return 1
    fi
  fi
  case "$S3_USE_SSL" in
    true | false) ;;
    *) S3_VALIDATION_ERROR="NEXTCLOUD_S3_USE_SSL không hợp lệ: $S3_USE_SSL."; return 1 ;;
  esac
  case "$S3_PATH_STYLE" in
    true | false) ;;
    *) S3_VALIDATION_ERROR="NEXTCLOUD_S3_PATH_STYLE không hợp lệ: $S3_PATH_STYLE."; return 1 ;;
  esac
  case "$S3_AUTOCREATE" in
    true | false) ;;
    *) S3_VALIDATION_ERROR="NEXTCLOUD_S3_AUTOCREATE không hợp lệ: $S3_AUTOCREATE."; return 1 ;;
  esac
  case "$S3_SIGNATURE" in
    v4 | v2) ;;
    *) S3_VALIDATION_ERROR="NEXTCLOUD_S3_SIGNATURE không hợp lệ: $S3_SIGNATURE."; return 1 ;;
  esac
  S3_VALIDATION_ERROR=""
  return 0
}

clear_s3_env_for_retry() {
  unset NEXTCLOUD_S3_BUCKET NEXTCLOUD_S3_ACCESS_KEY NEXTCLOUD_S3_KEY
  unset NEXTCLOUD_S3_SECRET_KEY NEXTCLOUD_S3_SECRET
  unset NEXTCLOUD_S3_HOSTNAME NEXTCLOUD_S3_ENDPOINT NEXTCLOUD_S3_REGION NEXTCLOUD_S3_PORT
  unset NEXTCLOUD_S3_USE_SSL NEXTCLOUD_S3_PATH_STYLE NEXTCLOUD_S3_AUTOCREATE NEXTCLOUD_S3_SIGNATURE
  S3_VALIDATION_ERROR=""
}

prompt_s3_until_valid() {
  while :; do
    prompt_s3_config
    if normalize_s3_values && validate_s3_values; then
      return 0
    fi
    printf '%s Vui lòng nhập lại cấu hình.\n' \
      "${S3_VALIDATION_ERROR:-Cấu hình S3 không hợp lệ.}" >&4
  done
}

# Kiểm tra kết nối và quyền ghi S3 bằng AWS SDK có sẵn trong tarball Nextcloud.
test_s3_connection() {
  local autoload="$NC_DIR/3rdparty/autoload.php" script out reason loc
  if [[ ! -f "$autoload" ]]; then
    log "WARN" "Không tìm thấy $autoload; bỏ qua kiểm tra kết nối S3."
    return 0
  fi
  script="$(mktemp "${TMPDIR:-/tmp}/nextcloud-s3-test.XXXXXX.php")" ||
    die "Không tạo được file test S3."
  chmod 644 "$script" 2>/dev/null || {
    rm -f "$script"
    die "Không đặt được quyền cho file test S3."
  }
  if ! cat >"$script" <<'PHP'
<?php
$autoload = getenv('NC_AWS_AUTOLOAD');
if (!$autoload || !is_file($autoload)) {
    fwrite(STDERR, "Không tìm thấy AWS SDK của Nextcloud.\n");
    exit(2);
}
require $autoload;

$bucket = getenv('NC_S3_BUCKET');
$key = getenv('NC_S3_KEY');
$secret = getenv('NC_S3_SECRET');
$hostname = getenv('NC_S3_HOSTNAME');
$region = getenv('NC_S3_REGION');
$port = getenv('NC_S3_PORT');
$autocreate = filter_var(getenv('NC_S3_AUTOCREATE') ?: 'true', FILTER_VALIDATE_BOOLEAN);
$useSsl = filter_var(getenv('NC_S3_USE_SSL') ?: 'true', FILTER_VALIDATE_BOOLEAN);
$pathStyle = filter_var(getenv('NC_S3_PATH_STYLE') ?: 'false', FILTER_VALIDATE_BOOLEAN);
$legacyAuth = getenv('NC_S3_SIGNATURE') === 'v2';

if (!$bucket || !$key || !$secret) {
    fwrite(STDERR, "Thiếu bucket/key/secret trong cấu hình S3.\n");
    exit(2);
}

$regionProvided = trim((string)$region) !== '';
$region = $region ?: 'eu-west-1';
$scheme = $useSsl ? 'https' : 'http';
$port = $port ?: ($useSsl ? 443 : 80);
$endpoint = $hostname
    ? sprintf('%s://%s:%d', $scheme, $hostname, (int)$port)
    : sprintf('%s://s3.%s.amazonaws.com', $scheme, $region);

$options = [
    'version' => 'latest',
    'region' => $region,
    'endpoint' => $endpoint,
    'use_path_style_endpoint' => $pathStyle,
    'request_checksum_calculation' => 'when_required',
    'response_checksum_validation' => 'when_required',
    'credentials' => ['key' => $key, 'secret' => $secret],
    'signature_provider' => \Aws\or_chain(
        static function ($version, $service, $region) {
            switch ($version) {
                case 'v2':
                case 's3':
                    return new \Aws\S3\S3Signature();
                default:
                    return null;
            }
        },
        \Aws\ClientResolver::_default_signature_provider()
    ),
];
if ($legacyAuth) {
    $options['signature_version'] = 'v2';
}

try {
    $client = new \Aws\S3\S3Client($options);
    $client->headBucket(['Bucket' => $bucket]);

    if (empty($hostname)) {
        // Amazon S3: để SDK/Nextcloud tự xử lý region.
    } elseif (!$regionProvided) {
        echo "REGION_SKIPPED\n";
    } else {
        try {
            $location = (string)($client->getBucketLocation(['Bucket' => $bucket])->get('LocationConstraint') ?? '');
            $location = trim(strip_tags($location));
            if (strcasecmp($location, 'EU') === 0) {
                $location = 'eu-west-1';
            }
            if ($location !== '' && strcasecmp($location, $region) !== 0) {
                echo "REGION_MISMATCH:" . $location . "\n";
                exit(3);
            }
        } catch (\Throwable $e) {
            // Một số S3-compatible không hỗ trợ GetBucketLocation; bỏ qua kiểm tra.
        }
    }

    try {
        $listed = $client->listObjectsV2([
            'Bucket' => $bucket,
            'MaxKeys' => 1,
        ]);
        if ((int)$listed->get('KeyCount') > 0 || !empty($listed->get('Contents'))) {
            echo "BUCKET_NOT_EMPTY\n";
            exit(4);
        }
    } catch (\Throwable $e) {
        // Không có quyền ListBucket: bỏ qua kiểm tra bucket trống, vẫn test ghi/xoá bên dưới.
    }

    $testKey = '.nextcloud-install-test-' . bin2hex(random_bytes(8));
    $client->putObject(['Bucket' => $bucket, 'Key' => $testKey, 'Body' => 'ok']);
    $client->deleteObject(['Bucket' => $bucket, 'Key' => $testKey]);
    echo "OK\n";
} catch (\Throwable $e) {
    $code = method_exists($e, 'getAwsErrorCode') ? (string)$e->getAwsErrorCode() : '';
    if ($code === 'NoSuchBucket' && $autocreate) {
        echo "AUTOCREATE_OK\n";
        exit(0);
    }
    fwrite(STDERR, $e->getMessage() . "\n");
    exit(1);
}
PHP
  then
    rm -f "$script"
    die "Không ghi được file test S3."
  fi

  log "INFO" "Đang kiểm tra kết nối và quyền ghi S3 bằng AWS SDK..."
  if out="$(as_web_user env \
    "NC_AWS_AUTOLOAD=$autoload" \
    "NC_S3_BUCKET=$S3_BUCKET" \
    "NC_S3_KEY=$S3_ACCESS_KEY" \
    "NC_S3_SECRET=$S3_SECRET_KEY" \
    "NC_S3_HOSTNAME=$S3_HOSTNAME" \
    "NC_S3_REGION=$S3_REGION" \
    "NC_S3_PORT=$S3_PORT" \
    "NC_S3_AUTOCREATE=$S3_AUTOCREATE" \
    "NC_S3_USE_SSL=$S3_USE_SSL" \
    "NC_S3_PATH_STYLE=$S3_PATH_STYLE" \
    "NC_S3_SIGNATURE=$S3_SIGNATURE" \
    php "$script" 2>&1)"; then
    rm -f "$script"
    if [[ "$out" == *AUTOCREATE_OK* ]]; then
      log "WARN" "Bucket chưa tồn tại; Nextcloud sẽ tạo bucket khi cài đặt."
    else
      if [[ "$out" == *REGION_SKIPPED* ]]; then
        log "INFO" "Region để trống; đã bỏ qua kiểm tra region."
      fi
      log "INFO" "Test kết nối và quyền ghi S3 thành công."
    fi
    return 0
  fi

  rm -f "$script"
  case "$out" in
    *BUCKET_NOT_EMPTY*)
      LAST_ERROR="Bucket đã có object. Primary Storage chỉ dùng bucket mới, hoàn toàn trống; hãy tạo hoặc dùng bucket khác."
      log "ERROR" "$LAST_ERROR"
      return 1
      ;;
    *REGION_MISMATCH:*)
      loc="${out#*REGION_MISMATCH:}"
      loc="${loc%%$'\n'*}"
      LAST_ERROR="Bucket thuộc region '$loc'. Đặt region '$loc' rồi thử lại."
      log "ERROR" "$LAST_ERROR"
      return 1
      ;;
  esac

  reason="${out//$'\n'/ }"
  reason="${reason:0:500}"
  case "$out" in
    *NoSuchBucket*)
      reason="Bucket không tồn tại và autocreate đang tắt. Tạo bucket hoặc bật tự tạo bucket."
      ;;
    *AccessDenied* | *InvalidAccessKeyId* | *SignatureDoesNotMatch*)
      reason="Sai Access Key/Secret, thiếu quyền bucket hoặc sai chữ ký S3 (thử v4/v2)."
      ;;
    *Could\ not\ resolve* | *cURL\ error* | *SSL* | *certificate*)
      reason="Không kết nối được endpoint S3. Kiểm tra API endpoint, DNS, port và HTTPS/SSL."
      ;;
    *PermanentRedirect* | *AuthorizationHeaderMalformed* | *301*)
      reason="Sai region hoặc endpoint S3. Kiểm tra Region/API endpoint."
      ;;
  esac
  [[ -n "$reason" ]] || reason="Không nhận được lỗi cụ thể từ AWS SDK."
  LAST_ERROR="Test kết nối/quyền ghi S3 thất bại: $reason"
  log "ERROR" "$LAST_ERROR"
  return 1
}

# Đọc cấu hình từ biến môi trường hoặc hỏi tương tác; test kết nối và cho nhập lại nếu lỗi.
resolve_s3_config() {
  if [[ -n "$S3_BUCKET" && -n "$S3_ACCESS_KEY" && -n "$S3_SECRET_KEY" ]]; then
    normalize_s3_values || die "${S3_VALIDATION_ERROR:-Cấu hình S3 không hợp lệ.}"
    validate_s3_values || die "$S3_VALIDATION_ERROR"
    if [[ -z "$S3_HOSTNAME" && -z "$S3_REGION" ]]; then
      log "WARN" "Không có hostname/region S3; backend dùng region mặc định eu-west-1."
    fi
  else
    if ! open_prompt_fd; then
      close_prompt_fd
      if [[ -n "$S3_BUCKET$S3_ACCESS_KEY$S3_SECRET_KEY" ]]; then
        die "Chỉ đặt một phần biến S3. Đặt đủ NEXTCLOUD_S3_BUCKET/ACCESS_KEY/SECRET_KEY hoặc chạy trong terminal để nhập từng phần."
      fi
      die "Thiếu thông tin S3 Primary. Đặt NEXTCLOUD_S3_BUCKET/ACCESS_KEY/SECRET_KEY hoặc chạy trong terminal để nhập từng phần."
    fi
    if [[ -n "$S3_BUCKET$S3_ACCESS_KEY$S3_SECRET_KEY" ]]; then
      log "INFO" "Chỉ có một phần thông tin S3; hỏi các giá trị còn thiếu."
    else
      log "INFO" "Chưa có thông tin S3; hỏi cấu hình từng phần."
    fi
    prompt_s3_until_valid
    close_prompt_fd
    log "INFO" "Đã nhập cấu hình S3 cho bucket: $S3_BUCKET."
  fi

  while :; do
    LAST_ERROR=""
    if test_s3_connection; then
      LAST_ERROR=""
      return 0
    fi
    if ! open_prompt_fd; then
      die "${LAST_ERROR:-Kiểm tra kết nối S3 thất bại.}"
    fi
    printf '\nCấu hình S3 không kết nối được: %s\nVui lòng nhập lại.\n' "$LAST_ERROR" >&4
    clear_s3_env_for_retry
    prompt_s3_until_valid
    close_prompt_fd
  done
}

# Khối 'objectstore' => [...] dùng cho config.php (S3 Primary).
build_objectstore_block() {
  printf '%s\n' \
    "  'objectstore' => [" \
    "    'class' => '\\\\OC\\\\Files\\\\ObjectStore\\\\S3'," \
    "    'arguments' => [" \
    "      'bucket' => '$(php_escape "$S3_BUCKET")'," \
    "      'key' => '$(php_escape "$S3_ACCESS_KEY")'," \
    "      'secret' => '$(php_escape "$S3_SECRET_KEY")',"

  [[ -z "$S3_HOSTNAME" ]] || printf "      'hostname' => '%s',\n" "$(php_escape "$S3_HOSTNAME")"
  [[ -z "$S3_REGION" ]] || printf "      'region' => '%s',\n" "$(php_escape "$S3_REGION")"
  [[ -z "$S3_PORT" ]] || printf "      'port' => %s,\n" "$S3_PORT"
  [[ "$S3_SIGNATURE" != "v2" ]] || printf "      'legacy_auth' => true,\n"

  printf '%s\n' \
    "      'use_ssl' => $S3_USE_SSL," \
    "      'use_path_style' => $S3_PATH_STYLE," \
    "      'autocreate' => $S3_AUTOCREATE," \
    "      'verify_bucket_exists' => true," \
    "      'request_checksum_calculation' => 'when_required'," \
    "      'response_checksum_validation' => 'when_required'," \
    "    ]," \
    "  ],"
}

# Tạo config.php tối thiểu kèm objectstore TRƯỚC khi occ maintenance:install,
# để Nextcloud ghi toàn bộ dữ liệu (kể cả appdata) trực tiếp lên S3.
create_primary_config() {
  local cfg="$NC_DIR/config/config.php" tmp
  [[ ! -f "$cfg" ]] || die "Đã có $cfg; script này chỉ dùng cho cài mới."
  resolve_s3_config

  as_root install -d -o "$WEB_USER" -g "$WEB_USER" -m 0750 "$NC_DIR/config" ||
    die "Không tạo được thư mục $NC_DIR/config."

  tmp="$(mktemp)"
  {
    printf '%s\n' '<?php'
    printf '%s\n' "\$CONFIG = array ("
    printf "  'instanceid' => '%s',\n" "$(random_alnum 10)"
    printf "  'passwordsalt' => '%s',\n" "$(random_alnum 30)"
    printf "  'secret' => '%s',\n" "$(random_alnum 32)"
    printf "  'trusted_domains' => array(0 => 'localhost'),\n"
    printf "  'datadirectory' => '%s',\n" "$(php_escape "$NC_DATA")"
    printf "  'dbtype' => 'mysql',\n"
    build_objectstore_block
    printf '%s\n' ');'
  } >"$tmp" || {
    rm -f "$tmp"
    die "Không tạo được config.php tạm."
  }

  if ! as_web_user php -l "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    die "config.php sinh ra không hợp lệ (php -l)."
  fi
  as_root install -o "$WEB_USER" -g "$WEB_USER" -m 0640 "$tmp" "$cfg" || {
    rm -f "$tmp"
    die "Không ghi được $cfg."
  }
  rm -f "$tmp"

  PRIMARY_CONFIG_CREATED=1
  S3_STATUS="bucket $S3_BUCKET @ ${S3_HOSTNAME:-s3.amazonaws.com}${S3_PORT:+:$S3_PORT} (region ${S3_REGION:-eu-west-1})"
  log "INFO" "Đã tạo config.php với objectstore S3: $S3_STATUS."
}

# Xác nhận config.php thực sự dùng S3 primary.
verify_primary_storage() {
  local out bucket class
  # shellcheck disable=SC2016  # $CONFIG/$argv là biến PHP
  out="$(as_web_user php -r '
    include $argv[1];
    $store = $CONFIG["objectstore"] ?? [];
    printf("%s|%s", $store["arguments"]["bucket"] ?? "", $store["class"] ?? "");
  ' "$NC_DIR/config/config.php" 2>/dev/null || true)"

  bucket="${out%%|*}"
  class="${out#*|}"
  [[ "$bucket" == "$S3_BUCKET" ]] ||
    die "config.php không dùng bucket $S3_BUCKET (nhận: ${bucket:-<trống>})."
  [[ "$class" == *ObjectStore*S3* ]] ||
    die "config.php thiếu objectstore class S3 (nhận: ${class:-<trống>})."
  log "INFO" "Xác nhận S3 Primary: $S3_STATUS."
}

# ===== 13. SELinux và firewall =====
configure_selinux() {
  [[ "$OS_FAMILY" == "rhel" ]] || return 0
  command -v getenforce >/dev/null 2>&1 || return 0
  [[ "$(getenforce)" == "Enforcing" ]] || return 0

  log "INFO" "SELinux đang Enforcing; cấu hình context cho Nextcloud."
  as_root setsebool -P httpd_can_network_connect on >/dev/null 2>&1 || true
  if command -v semanage >/dev/null 2>&1; then
    as_root semanage fcontext -a -t httpd_sys_rw_content_t "$NC_DIR(/.*)?" >/dev/null 2>&1 ||
      as_root semanage fcontext -m -t httpd_sys_rw_content_t "$NC_DIR(/.*)?" >/dev/null 2>&1 || true
    as_root restorecon -R "$NC_DIR" >/dev/null 2>&1 || true
  else
    log "WARN" "Không có semanage; dùng chcon tạm thời."
    as_root chcon -R -t httpd_sys_rw_content_t "$NC_DIR" >/dev/null 2>&1 || true
  fi
}

allow_http_firewall() {
  [[ -n "$NC_HTTP_PORT" ]] || die "Chưa xác định được cổng HTTP để mở firewall."

  if command -v ufw >/dev/null 2>&1; then
    if as_root ufw allow "$NC_HTTP_PORT/tcp" >/dev/null 2>&1; then
      FIREWALL_NOTE="đã mở TCP/$NC_HTTP_PORT trên UFW"
    else
      FIREWALL_NOTE="CHƯA mở được; chạy: sudo ufw allow $NC_HTTP_PORT/tcp"
      log "WARN" "Không mở được TCP/$NC_HTTP_PORT qua UFW."
    fi
    return 0
  fi

  if command -v firewall-cmd >/dev/null 2>&1 && as_root firewall-cmd --state >/dev/null 2>&1; then
    if as_root firewall-cmd --permanent --add-port="$NC_HTTP_PORT/tcp" >/dev/null 2>&1 &&
      as_root firewall-cmd --reload >/dev/null 2>&1; then
      FIREWALL_NOTE="đã mở TCP/$NC_HTTP_PORT trên firewalld"
    else
      FIREWALL_NOTE="CHƯA mở được; chạy: sudo firewall-cmd --permanent --add-port=$NC_HTTP_PORT/tcp && sudo firewall-cmd --reload"
      log "WARN" "Không mở được TCP/$NC_HTTP_PORT qua firewalld."
    fi
    return 0
  fi

  FIREWALL_NOTE="không thấy UFW/firewalld đang bật; không cần mở cổng"
  log "INFO" "Không tìm thấy firewall đang bật; bỏ qua bước mở cổng."
}

# ===== 14. Xác minh và phiên bản =====
collect_versions() {
  local out="${NC_STATUS_OUT:-}"
  if [[ -z "$out" ]]; then
    out="$(occ status 2>/dev/null || true)"
  fi
  NC_VERSION="$(awk -F': ' '/versionstring:/ { print $2; exit }' <<<"$out")"
  [[ -n "$NC_VERSION" ]] || NC_VERSION="không đọc được"
  collect_php_version
  DB_VERSION="$("${MYSQL_BIN:-mysql}" --version 2>/dev/null | head -n 1 | tr -d '\r')"
  [[ -n "$DB_VERSION" ]] || DB_VERSION="không đọc được"
  NGINX_VERSION="$(nginx -v 2>&1 | head -n 1 | tr -d '\r')"
  [[ -n "$NGINX_VERSION" ]] || NGINX_VERSION="không đọc được"
  REDIS_VERSION="$(redis-server --version 2>/dev/null | head -n 1 | tr -d '\r' ||
    valkey-server --version 2>/dev/null | head -n 1 | tr -d '\r' || true)"
  [[ -n "$REDIS_VERSION" ]] || REDIS_VERSION="không đọc được"
}

# Nextcloud dùng ES module (.mjs); sai MIME là giao diện trắng.
verify_static_mime() {
  local file name mime=""
  command -v curl >/dev/null 2>&1 || return 0
  file="$(find "$NC_DIR/dist" -maxdepth 1 -name '*.mjs' -print -quit 2>/dev/null || true)"
  [[ -n "$file" ]] || return 0
  name="$(basename "$file")"
  mime="$(curl -fsSI --max-time 10 "http://127.0.0.1:$NC_HTTP_PORT/dist/$name" 2>/dev/null |
    tr -d '\r' | awk 'tolower($1) == "content-type:" { print $2; exit }')"
  if [[ "$mime" != *javascript* ]]; then
    die "Nginx trả Content-Type sai cho .mjs (${mime:-không có}); giao diện Settings sẽ trắng. Thêm 'types { application/javascript mjs; }' vào server block rồi reload nginx."
  fi
  log "INFO" "MIME .mjs hợp lệ: $name -> $mime"
}

verify_nextcloud() {
  local out
  out="$(occ status 2>&1)" || die "Không đọc được trạng thái Nextcloud: $out"
  grep -q 'installed: true' <<<"$out" ||
    die "Nextcloud chưa cài xong: $out"
  # Dùng lại output này trong collect_versions để khỏi gọi occ status lần nữa.
  NC_STATUS_OUT="$out"

  # Nếu PHP không ghi được session thì CSRF/login hỏng mà không hiện lỗi.
  if [[ -n "$PHP_SESSION_DIR" ]] &&
    ! as_web_user test -w "$PHP_SESSION_DIR" >/dev/null 2>&1; then
    die "Thư mục session PHP không ghi được bởi $WEB_USER: $PHP_SESSION_DIR. Đăng nhập sẽ thất bại; sửa quyền thư mục này."
  fi

  verify_primary_storage

  if command -v curl >/dev/null 2>&1; then
    curl -fsS --max-time 10 "http://127.0.0.1:$NC_HTTP_PORT/status.php" >/dev/null ||
      log "WARN" "Chưa gọi được status.php; kiểm tra nginx/php-fpm."
  fi
  verify_static_mime
  collect_versions
}

# ===== 15. Tổng kết =====
# Rút gọn đầu ra --version của MariaDB/Redis thành "Tên phiên bản".
db_version_short() {
  printf '%s' "$1" | awk '
    {
      if (match($0, /[0-9]+\.[0-9]+\.[0-9]+-MariaDB/)) {
        v = substr($0, RSTART, RLENGTH); sub(/-MariaDB$/, "", v); print "MariaDB " v; exit
      }
      if (match($0, /Ver [0-9]+\.[0-9]+\.[0-9]+/)) {
        v = substr($0, RSTART + 4, RLENGTH - 4); print "MySQL " v; exit
      }
      if (match($0, /[0-9]+\.[0-9]+\.[0-9]+/)) {
        print substr($0, RSTART, RLENGTH); exit
      }
      print
    }'
}

cache_version_short() {
  printf '%s' "$1" | awk '
    {
      name = (tolower($0) ~ /valkey/) ? "Valkey" : "Redis"
      if (match($0, /v=[0-9][^ ]*/)) {
        print name " " substr($0, RSTART + 2, RLENGTH - 2); exit
      }
      if (match($0, /[0-9]+\.[0-9]+\.[0-9]+/)) {
        print name " " substr($0, RSTART, RLENGTH); exit
      }
      print
    }'
}

nginx_version_short() {
  printf '%s' "$1" | awk '
    {
      if (match($0, /nginx\/[0-9][^ ]*/)) {
        print "nginx " substr($0, RSTART + 6, RLENGTH - 6); exit
      }
      print
    }'
}

print_summary() {
  local code="$1" status item nc_note=""
  if ((code == 0)); then status="THÀNH CÔNG"; else status="THẤT BẠI (exit=$code)"; fi

  printf '\n%s\n' '======== KẾT QUẢ CÀI ĐẶT (LEMP + S3 PRIMARY) ========'
  printf 'Trạng thái : %s\n' "$status"
  printf 'Hệ điều hành: %s (%s)\n' "$(os_name)" "$(uname -m)"
  printf 'Web server : %s\n' "$(nginx_version_short "${NGINX_VERSION:-chưa xác định}")"
  printf 'PHP        : %s\n' "${PHP_VERSION:-chưa xác định}"
  printf 'Database   : %s\n' "$(db_version_short "${DB_VERSION:-chưa xác định}")"
  printf 'Redis      : %s\n' "$(cache_version_short "${REDIS_VERSION:-chưa xác định}")"
  if [[ -n "$NC_VERSION" && -n "$NC_LATEST" ]]; then
    if [[ "$NC_VERSION" == "$NC_LATEST" ]]; then
      nc_note=" (mới nhất)"
    else
      nc_note=" (mới nhất: $NC_LATEST)"
    fi
  fi
  printf 'Nextcloud  : %s%s\n' "${NC_VERSION:-chưa xác định}" "$nc_note"
  printf 'Thư mục    : %s\n' "$NC_DIR"
  printf 'Dữ liệu    : %s\n' "$NC_DATA"
  [[ -z "$S3_STATUS" ]] || printf 'S3 Primary : %s\n' "$S3_STATUS"
  # URL, admin và mật khẩu đặt liền nhau để dễ lấy tự động từ log.
  if [[ -n "$SERVER_IP" ]]; then
    printf 'Địa chỉ    : http://%s' "$SERVER_IP"
    [[ "$NC_HTTP_PORT" == "80" ]] || printf ':%s' "$NC_HTTP_PORT"
    printf '\n'
  fi
  if ((code == 0)); then
    printf 'Admin      : %s\n' "$ADMIN_USER"
    printf 'Mật khẩu   : %s\n' "$ADMIN_PASS"
    [[ -z "$CRED_FILE" ]] || printf 'Lưu tại    : %s\n' "$CRED_FILE"
  fi
  printf 'HTTP port  : %s\n' "${NC_HTTP_PORT:-80}"
  [[ -z "$FIREWALL_NOTE" ]] || printf 'Firewall   : %s\n' "$FIREWALL_NOTE"
  printf 'Thời gian  : %s\n' "$(format_duration "$(( $(now_ms) - STARTED_AT ))")"
  printf 'Log        : %s\n' "$LOG_FILE"
  if ((${#STEP_TIMES[@]} > 0)); then
    printf 'Chi tiết   :\n'
    for item in "${STEP_TIMES[@]}"; do
      printf '  - %s: %s\n' "${item%|*}" "$(format_duration "${item##*|}")"
    done
  fi
  if ((code != 0)); then
    printf 'Bước lỗi   : %s\n' "$LAST_STEP"
    [[ -z "$LAST_ERROR" ]] || printf 'Lỗi        : %s\n' "$LAST_ERROR"
    if [[ -r "$LOG_FILE" ]]; then
      printf 'Log cuối   :\n'
      tail -n 20 "$LOG_FILE" | sed 's/^/  /'
    fi
  fi
  printf '%s\n' '================================================'
}

run_step() {
  local name="$1" start code elapsed
  shift
  LAST_STEP="$name"
  start="$(now_ms)"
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
    [[ -n "$LAST_ERROR" ]] || LAST_ERROR="Bước thất bại: $name (exit=$code)"
    return "$code"
  fi
}

write_credentials() {
  local file="$HOME/nextcloud-credentials.txt"
  (
    umask 077
    {
      printf 'Nextcloud  : http://%s' "${SERVER_IP:-localhost}"
      [[ "$NC_HTTP_PORT" == "80" ]] || printf ':%s' "$NC_HTTP_PORT"
      printf '\nHTTP port  : %s\n' "$NC_HTTP_PORT"
      printf 'Stack      : LEMP (nginx + php-fpm + mariadb)\n'
      printf 'Nextcloud  : %s\n' "${NC_VERSION:-chưa xác định}"
      [[ -z "$CACHE_STATUS" ]] || printf 'Cache      : %s\n' "$CACHE_STATUS"
      printf 'Admin user : %s\n' "$ADMIN_USER"
      printf 'Admin pass : %s\n' "$ADMIN_PASS"
      printf 'DB name    : %s\n' "$NC_DB_NAME"
      printf 'DB user    : %s\n' "$NC_DB_USER"
      printf 'DB pass    : %s\n' "$NC_DB_PASS"
      printf 'Web root   : %s\n' "$NC_DIR"
      printf 'Data dir   : %s\n' "$NC_DATA"
      if [[ -n "$S3_STATUS" ]]; then
        printf 'S3 Primary : %s\n' "$S3_STATUS"
      fi
      if [[ -n "$S3_BUCKET" ]]; then
        printf 'S3 bucket  : %s\n' "$S3_BUCKET"
        printf 'S3 access  : %s\n' "$S3_ACCESS_KEY"
        printf 'S3 secret  : %s\n' "$S3_SECRET_KEY"
      fi
      printf 'Created    : %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    } >"$file"
  ) || die "Không ghi được file thông tin đăng nhập: $file."
  CRED_FILE="$file"
}

on_error() {
  [[ -z "$LAST_ERROR" ]] || return 0
  LAST_ERROR="exit=$1 tại dòng $2: $3"
  log "ERROR" "Lỗi tại dòng $2, exit=$1: $3"
}

on_exit() {
  local code=$?
  set +e
  trap - ERR EXIT
  # Dừng curl nền và dọn tarball tạm nếu lần cài thất bại giữa chừng.
  [[ -z "$DOWNLOAD_PID" ]] || kill "$DOWNLOAD_PID" 2>/dev/null || true
  [[ -z "$NC_ARCHIVE" ]] || rm -f "$NC_ARCHIVE"
  [[ -z "$NC_CURL_LOG" ]] || rm -f "$NC_CURL_LOG"
  print_summary "$code"
  exit "$code"
}

# ===== 16. Luồng chính =====
main() {
  [[ -n "${HOME:-}" ]] || {
    printf 'Lỗi: HOME chưa được thiết lập.\n' >&2
    exit 1
  }

  init_logging
  trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
  trap on_exit EXIT

  log "INFO" "Cài Nextcloud bằng LEMP; không dùng snap."
  log "INFO" "Log: $LOG_FILE"

  run_step "Kiểm tra môi trường" preflight_environment
  # Tối ưu: tải tarball ở nền ngay từ đây để chạy song song với bước cài package.
  run_step "Bắt đầu tải Nextcloud" start_nextcloud_download
  run_step "Chuẩn bị repo PHP" prepare_php_repo
  run_step "Cài Nginx, PHP-FPM, MariaDB, Redis" install_stack
  run_step "Kiểm tra phiên bản PHP" verify_php_version
  run_step "Bật dịch vụ" enable_services
  run_step "Cấu hình PHP" configure_php
  run_step "Cấu hình MariaDB" configure_database
  run_step "Tải Nextcloud" download_nextcloud
  run_step "Cấu hình Nginx" configure_nginx
  run_step "Tạo config S3 Primary" create_primary_config
  run_step "Cài Nextcloud" install_nextcloud
  run_step "Cấu hình Nextcloud" configure_nextcloud
  run_step "Cấu hình SELinux" configure_selinux
  run_step "Mở cổng firewall" allow_http_firewall
  run_step "Xác minh Nextcloud" verify_nextcloud
  run_step "Lưu thông tin đăng nhập" write_credentials
}

main "$@"
