#!/usr/bin/env bash
#
# Trình gỡ Nextcloud cài bằng LEMP (Nginx + PHP-FPM + MariaDB + Redis).
# Mặc định: export database/config, gỡ cấu hình web, xóa database, xóa
# dữ liệu Nextcloud và file thông tin đăng nhập.
#
#   curl -fsSL --proto '=https' --tlsv1.2 \
#     https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud-lemp.sh | bash
#

# Dừng khi lệnh lỗi, biến trống hoặc pipeline lỗi; ERR trap áp dụng cả trong hàm.
set -Eeuo pipefail

# ===== 1. Cấu hình mặc định =====
SCRIPT_NAME="$(basename "$0")"
# Lấy epoch theo mili-giây; tự chuẩn hoá nếu `date` trả giây hoặc nano-giây.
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

# Hiển thị thời lượng dễ đọc: ms, x.xs, Xm YYs, hoặc Xh Ym Zs.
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

# Đường dẫn và tên database mặc định, cùng tên biến với installer LEMP.
NC_DIR="${NEXTCLOUD_LEMP_DIR:-/var/www/nextcloud}"
NC_DATA_ENV="${NEXTCLOUD_LEMP_DATA_DIR:-}"
DB_NAME_ENV="${NEXTCLOUD_LEMP_DB_NAME:-}"
DB_USER_ENV="${NEXTCLOUD_LEMP_DB_USER:-}"

KEEP_DATA="${NEXTCLOUD_UNINSTALL_KEEP_DATA:-0}"
KEEP_DATA_EXPLICIT=0
REMOVE_PACKAGES="${NEXTCLOUD_UNINSTALL_REMOVE_PACKAGES:-0}"
ASSUME_YES="${NEXTCLOUD_UNINSTALL_YES:-0}"
DRY_RUN="${NEXTCLOUD_UNINSTALL_DRY_RUN:-0}"
# Export database/config trước khi gỡ, bật mặc định để không mất metadata.
EXPORT_ENABLED="${NEXTCLOUD_UNINSTALL_EXPORT:-1}"
EXPORT_EXPLICIT=0
EXPORT_DEST="${NEXTCLOUD_UNINSTALL_EXPORT_DIR:-}"
EXPORT_NOTE=""
EXPORT_IN_PROGRESS=0
HTTP_PORT_OVERRIDE="${NEXTCLOUD_UNINSTALL_HTTP_PORT:-}"

# Giá trị phát hiện từ hệ thống lúc chạy.
NGINX_CONF="/etc/nginx/conf.d/nextcloud.conf"
CRON_FILE="/etc/cron.d/nextcloud"
CRED_FILE="$HOME/nextcloud-credentials.txt"
NC_HTTP_PORT=""
NC_DATA="${NC_DATA_ENV:-$NC_DIR/data}"
DB_NAME="${DB_NAME_ENV:-nextcloud}"
DB_USER="${DB_USER_ENV:-nextcloud}"
DB_PASS=""
DB_HOST="localhost"
DB_HOST_ARG="localhost"
DB_SOCKET=""
WEB_USER=""
PHP_BIN=""
MYSQL_BIN=""
DUMP_BIN=""
PHP_MM=""
OS_FAMILY=""
# INSTALL_PRESENT: có config.php (bản cài đầy đủ).
# LEFTOVER_PRESENT: còn cấu hình Nginx/cron dù config.php đã mất.
INSTALL_PRESENT=0
LEFTOVER_PRESENT=0
MAINTENANCE_ON=0
NC_STATUS_OUT=""
FIREWALL_RULE_FOUND=0
FIREWALL_BACKEND=""
FIREWALL_NOTE=""
PACKAGES_NOTE=""

# Trạng thái dùng chung cho log, báo cáo và chẩn đoán lỗi.
LOG_FILE=""
LOG_LATEST=""
LAST_STEP="Khởi tạo"
LAST_ERROR=""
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
    dir="/var/log/nextcloud-lemp-uninstaller"
  else
    dir="${XDG_STATE_HOME:-$HOME/.local/state}/nextcloud-lemp-uninstaller"
  fi

  umask 077
  mkdir -p "$dir" || {
    printf 'Không tạo được thư mục log: %s\n' "$dir" >&2
    exit 1
  }
  LOG_FILE="$dir/uninstall-$(date '+%Y%m%d-%H%M%S')-$$.log"
  touch "$LOG_FILE" || {
    printf 'Không tạo được file log: %s\n' "$LOG_FILE" >&2
    exit 1
  }

  # latest.log luôn trỏ tới lần chạy mới nhất để không phải mở lại file cũ.
  LOG_LATEST="$dir/latest.log"
  ln -sfn "$(basename "$LOG_FILE")" "$LOG_LATEST" 2>/dev/null || true

  exec > >(tee -a "$LOG_FILE") 2>&1
}

# ===== 3. Tham số dòng lệnh =====
usage() {
  cat <<EOF
Sử dụng:
  ./${SCRIPT_NAME} [tùy chọn]

Mặc định:
  - Khi chạy tương tác, hỏi chọn: giữ/xóa dữ liệu và có/không export
  - Export database + config trước khi gỡ (khuyến nghị)
  - Gỡ cấu hình Nginx, cron và database của Nextcloud
  - XÓA dữ liệu tại ${NC_DIR}
  - Xóa file ~/nextcloud-credentials.txt
  - Đóng cổng HTTP của Nextcloud trên UFW/firewalld nếu đã mở khi cài
  - Giữ nguyên gói Nginx/PHP/MariaDB/Redis (tránh ảnh hưởng site khác)

Tùy chọn:
  --keep-data      Chỉ gỡ Nextcloud, giữ dữ liệu và file thông tin đăng nhập
  --no-export      Không export database/config trước khi gỡ
  --export-dir DIR Thư mục nhận bản export, phải ngoài ${NC_DIR}
                   (mặc định: ~/nextcloud-backup-<timestamp>)
  --remove-packages
                   Gỡ thêm gói Nginx và PHP-FPM; MariaDB/Redis vẫn giữ
  --yes, -y        Không hỏi xác nhận
  --dry-run        Chỉ hiện kế hoạch, không thay đổi hệ thống
  -h, --help       Hiện trợ giúp

Biến môi trường tương đương:
  NEXTCLOUD_UNINSTALL_KEEP_DATA=0|1
  NEXTCLOUD_UNINSTALL_REMOVE_PACKAGES=0|1
  NEXTCLOUD_UNINSTALL_EXPORT=0|1
  NEXTCLOUD_UNINSTALL_EXPORT_DIR=<thư mục>
  NEXTCLOUD_UNINSTALL_YES=0|1
  NEXTCLOUD_UNINSTALL_DRY_RUN=0|1
  NEXTCLOUD_UNINSTALL_HTTP_PORT=<cổng>   # ghi đè cổng cần đóng
  NEXTCLOUD_LEMP_DIR=<thư mục cài đặt>
  NEXTCLOUD_LEMP_DATA_DIR=<thư mục dữ liệu>
  NEXTCLOUD_LEMP_DB_NAME=<tên database>
  NEXTCLOUD_LEMP_DB_USER=<user database>
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --keep-data)
        KEEP_DATA=1
        KEEP_DATA_EXPLICIT=1
        shift
        ;;
      --no-export)
        EXPORT_ENABLED=0
        EXPORT_EXPLICIT=1
        shift
        ;;
      --export-dir)
        shift
        [[ $# -gt 0 && -n "$1" ]] || die "--export-dir cần đường dẫn."
        EXPORT_DEST="$1"
        shift
        ;;
      --remove-packages)
        REMOVE_PACKAGES=1
        shift
        ;;
      --yes | -y)
        ASSUME_YES=1
        shift
        ;;
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        printf 'Lỗi: tùy chọn không hợp lệ: %s\n\n' "$1" >&2
        usage >&2
        exit 2
        ;;
    esac
  done

  [[ "$KEEP_DATA" =~ ^[01]$ ]] ||
    die "NEXTCLOUD_UNINSTALL_KEEP_DATA chỉ nhận 0 hoặc 1."
  [[ "$REMOVE_PACKAGES" =~ ^[01]$ ]] ||
    die "NEXTCLOUD_UNINSTALL_REMOVE_PACKAGES chỉ nhận 0 hoặc 1."
  [[ "$ASSUME_YES" =~ ^[01]$ ]] ||
    die "NEXTCLOUD_UNINSTALL_YES chỉ nhận 0 hoặc 1."
  [[ "$DRY_RUN" =~ ^[01]$ ]] ||
    die "NEXTCLOUD_UNINSTALL_DRY_RUN chỉ nhận 0 hoặc 1."
  [[ "$EXPORT_ENABLED" =~ ^[01]$ ]] ||
    die "NEXTCLOUD_UNINSTALL_EXPORT chỉ nhận 0 hoặc 1."

  [[ -n "${NEXTCLOUD_UNINSTALL_KEEP_DATA+x}" ]] && KEEP_DATA_EXPLICIT=1
  [[ -n "${NEXTCLOUD_UNINSTALL_EXPORT+x}" ]] && EXPORT_EXPLICIT=1
  return 0
}

# ===== 4. Thông tin hệ thống và quyền =====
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

# Nhóm hệ điều hành: debian (apt) hoặc rhel (dnf/yum).
os_family() {
  local id like=""
  id="$(awk -F= '$1 == "ID" { gsub(/"/, "", $2); print $2; exit }' /etc/os-release 2>/dev/null || true)"
  if [[ -r /etc/os-release ]]; then
    like="$(awk -F= '$1 == "ID_LIKE" { gsub(/"/, "", $2); print $2; exit }' /etc/os-release 2>/dev/null || true)"
  fi
  case "$id" in
    ubuntu | debian) printf 'debian' ;;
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

# Chạy lệnh với quyền root: trực tiếp nếu là root, ngược lại dùng sudo.
as_root() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

# Chạy lệnh occ bằng user web nếu xác định được, ngược lại chạy trực tiếp.
as_web_user() {
  if [[ -n "$WEB_USER" && "$(id -un)" != "$WEB_USER" ]]; then
    if [[ "$EUID" -eq 0 ]]; then
      if command -v runuser >/dev/null 2>&1; then
        runuser -u "$WEB_USER" -- "$@"
      else
        sudo -u "$WEB_USER" -- "$@"
      fi
    else
      sudo -u "$WEB_USER" -- "$@"
    fi
  else
    "$@"
  fi
}

# Chọn user web phù hợp với bản phân phối nếu không đọc được chủ sở hữu thư mục.
pick_web_user() {
  local candidate
  for candidate in www-data nginx apache; do
    if id -u "$candidate" >/dev/null 2>&1; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  printf '%s' "$(id -un)"
}

# Đọc một khóa trong config.php của Nextcloud (ưu tiên PHP, sau đó sed).
nc_config_value() {
  local key="$1" cfg="$NC_DIR/config/config.php"
  [[ -r "$cfg" ]] || return 1

  if [[ -n "$PHP_BIN" ]]; then
    # shellcheck disable=SC2016
    "$PHP_BIN" -r '
      $file = $argv[1];
      $key = $argv[2];
      include $file;
      if (isset($CONFIG[$key]) && !is_array($CONFIG[$key])) {
        echo $CONFIG[$key];
      }
    ' "$cfg" "$key" 2>/dev/null && return 0
  fi

  sed -n "s/.*'${key}'[[:space:]]*=>[[:space:]]*'\([^']*\)'.*/\1/p" "$cfg" |
    head -n 1
}

# Kiểm tra đường dẫn có phải thư mục hệ thống không được xoá.
protected_path() {
  local path="${1%/}"
  case "$path" in
    "" | "/" | "/var" | "/var/www" | "/etc" | "/usr" | "/usr/share" | \
      "/opt" | "/home" | "/root" | "$HOME")
      return 0
      ;;
  esac
  return 1
}

# Xoá cây thư mục sau khi kiểm tra đường dẫn tuyệt đối và không phải hệ thống.
safe_remove() {
  local path="$1" label="$2"

  [[ -n "$path" ]] || die "Đường dẫn $label trống; không thể xoá."
  [[ "$path" == /* ]] || die "$label phải là đường dẫn tuyệt đối: $path."
  protected_path "$path" &&
    die "Từ chối xoá $label ở đường dẫn hệ thống: $path."

  if [[ ! -e "$path" ]]; then
    log "INFO" "Không tồn tại $label: $path"
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ xoá $label: $path"
    return 0
  fi

  rm -rf -- "$path" || die "Không xoá được $label: $path"
  log "INFO" "Đã xoá $label: $path"
}

# ===== 5. Phát hiện bản cài LEMP =====
# Đọc config.php và cấu hình Nginx để biết đường dẫn, database, cổng HTTP.
detect_installation() {
  local cfg="$NC_DIR/config/config.php" value

  PHP_BIN="$(command -v php 2>/dev/null || true)"
  MYSQL_BIN="$(command -v mariadb 2>/dev/null || command -v mysql 2>/dev/null || true)"
  DUMP_BIN="$(command -v mariadb-dump 2>/dev/null || command -v mysqldump 2>/dev/null || true)"
  if [[ -n "$PHP_BIN" ]]; then
    PHP_MM="$(php -r 'echo PHP_MAJOR_VERSION . "." . PHP_MINOR_VERSION;' 2>/dev/null || true)"
  fi

  if [[ ! -f "$cfg" ]]; then
    if [[ -e "$NGINX_CONF" || -e "$CRON_FILE" ]]; then
      LEFTOVER_PRESENT=1
      log "WARN" "Không thấy $cfg nhưng còn cấu hình web/cron; chỉ dọn phần còn lại."
    else
      log "INFO" "Không thấy $cfg; Nextcloud LEMP có thể đã được gỡ."
    fi
  else
    INSTALL_PRESENT=1
    log "INFO" "Tìm thấy bản cài Nextcloud LEMP tại $NC_DIR."
  fi

  if [[ "$INSTALL_PRESENT" -eq 1 ]]; then
    value="$(nc_config_value datadirectory 2>/dev/null || true)"
    NC_DATA="${value:-${NC_DATA_ENV:-$NC_DIR/data}}"

    value="$(nc_config_value dbname 2>/dev/null || true)"
    DB_NAME="${DB_NAME_ENV:-${value:-nextcloud}}"

    value="$(nc_config_value dbuser 2>/dev/null || true)"
    DB_USER="${DB_USER_ENV:-${value:-nextcloud}}"

    DB_PASS="$(nc_config_value dbpassword 2>/dev/null || true)"
    value="$(nc_config_value dbhost 2>/dev/null || true)"
    DB_HOST="${value:-localhost}"

    value="$(stat -c '%U' "$NC_DIR" 2>/dev/null || true)"
    if [[ -n "$value" && "$value" != "UNKNOWN" ]]; then
      WEB_USER="$value"
    else
      WEB_USER="$(pick_web_user)"
    fi

    log "INFO" "Web user: $WEB_USER; dữ liệu: $NC_DATA; database: $DB_NAME."
  else
    NC_DATA="${NC_DATA_ENV:-$NC_DIR/data}"
    DB_NAME="${DB_NAME_ENV:-nextcloud}"
    DB_USER="${DB_USER_ENV:-nextcloud}"
    WEB_USER="$(pick_web_user)"
  fi

  # dbhost có thể là "localhost", "host:port" hoặc "localhost:/run/mysqld/...".
  if [[ "$DB_HOST" == /* ]]; then
    DB_HOST_ARG="localhost"
    DB_SOCKET="$DB_HOST"
  elif [[ "$DB_HOST" == *:* ]]; then
    DB_HOST_ARG="${DB_HOST%%:*}"
    value="${DB_HOST#*:}"
    [[ "$value" == /* ]] && DB_SOCKET="$value"
  else
    DB_HOST_ARG="$DB_HOST"
  fi

  OS_FAMILY="$(os_family)"
}

# Đọc cổng HTTP từ server block Nginx hoặc từ biến môi trường ghi đè.
detect_http_port() {
  local port=""

  if [[ -n "$HTTP_PORT_OVERRIDE" ]]; then
    if [[ ! "$HTTP_PORT_OVERRIDE" =~ ^[0-9]+$ ]] ||
      ((10#$HTTP_PORT_OVERRIDE < 1 || 10#$HTTP_PORT_OVERRIDE > 65535)); then
      die "NEXTCLOUD_UNINSTALL_HTTP_PORT không hợp lệ: $HTTP_PORT_OVERRIDE."
    fi
    NC_HTTP_PORT=$((10#$HTTP_PORT_OVERRIDE))
    log "INFO" "Cổng HTTP để xử lý firewall (từ biến môi trường): $NC_HTTP_PORT."
    return 0
  fi

  if [[ -r "$NGINX_CONF" ]]; then
    port="$(awk '
      $1 == "listen" {
        p = $2
        sub(/[^0-9].*/, "", p)
        if (p != "") {
          print p
          exit
        }
      }
    ' "$NGINX_CONF" 2>/dev/null || true)"
  fi

  if [[ "$port" =~ ^[0-9]+$ ]] && ((10#$port >= 1 && 10#$port <= 65535)); then
    NC_HTTP_PORT=$((10#$port))
    log "INFO" "Cổng HTTP của Nextcloud hiện tại: $NC_HTTP_PORT."
  else
    NC_HTTP_PORT=80
    log "INFO" "Không đọc được cổng HTTP từ Nginx; dùng mặc định: $NC_HTTP_PORT."
  fi
}

# ===== 6. Export trước khi gỡ =====
# Từ chối đích export nằm trong thư mục sẽ bị xoá.
validate_export_dest() {
  local dest="${1%/}"
  local nc="${NC_DIR%/}"
  local data="${NC_DATA%/}"

  [[ -n "$dest" ]] || die "Thư mục export trống."
  case "$dest" in
    "$nc" | "$nc"/*)
      die "Thư mục export phải nằm ngoài $NC_DIR (sẽ bị xoá). Chọn --export-dir khác, ví dụ /root hoặc /mnt/backup."
      ;;
  esac
  case "$dest" in
    "$data" | "$data"/*)
      die "Thư mục export phải nằm ngoài dữ liệu Nextcloud ($NC_DATA). Chọn --export-dir khác."
      ;;
  esac
}

# Kiểm tra Nextcloud đã cài xong (installed: true) hay chưa.
nextcloud_is_installed() {
  local out
  [[ -n "$PHP_BIN" && -f "$NC_DIR/occ" ]] || return 2
  if ! out="$(as_web_user "$PHP_BIN" "$NC_DIR/occ" status 2>&1)"; then
    NC_STATUS_OUT="$out"
    return 2
  fi
  NC_STATUS_OUT="$out"
  grep -q 'installed: true' <<<"$out"
}

# Xuất database bằng mariadb-dump/mysqldump, giữ nguyên thông báo lỗi.
dump_database() {
  local dest="$1" err=""
  local args=(--single-transaction --quick --routines --triggers
    --default-character-set=utf8mb4)

  [[ -n "$DUMP_BIN" ]] ||
    die "Không tìm thấy mariadb-dump/mysqldump. Cài mariadb-client hoặc mysql-client rồi chạy lại."

  if [[ -n "$DB_SOCKET" ]]; then
    args+=(--socket="$DB_SOCKET")
  else
    args+=(--host="$DB_HOST_ARG")
  fi

  if [[ -n "$DB_PASS" ]]; then
    args+=(--user="$DB_USER")
    if ! err="$(MYSQL_PWD="$DB_PASS" "$DUMP_BIN" "${args[@]}" "$DB_NAME" \
      2>&1 >"$dest")"; then
      rm -f -- "$dest"
      die "Xuất database $DB_NAME thất bại: ${err:-không có output}"
    fi
  else
    if ! err="$(as_root "$DUMP_BIN" "${args[@]}" "$DB_NAME" 2>&1 >"$dest")"; then
      rm -f -- "$dest"
      die "Xuất database $DB_NAME thất bại: ${err:-không có output}"
    fi
  fi
}

# Export database + config + cấu hình Nginx để có thể khôi phục trên VM khác.
export_before_uninstall() {
  local dest ts

  if ((EXPORT_ENABLED == 0)); then
    EXPORT_NOTE="đã tắt bằng --no-export"
    log "INFO" "Bỏ qua export database/config."
    return 0
  fi

  if [[ "$INSTALL_PRESENT" -eq 0 ]]; then
    EXPORT_NOTE="chưa cài; bỏ qua"
    log "INFO" "Không thấy bản cài Nextcloud LEMP; bỏ qua export."
    return 0
  fi

  if [[ -n "$EXPORT_DEST" ]]; then
    validate_export_dest "$EXPORT_DEST"
  fi

  ts="$(date '+%Y%m%d-%H%M%S')"
  dest="${EXPORT_DEST:-$HOME/nextcloud-backup-$ts}"
  validate_export_dest "$dest"

  if [[ -e "$dest" ]]; then
    die "Đích export đã tồn tại: $dest. Chọn --export-dir khác."
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    EXPORT_NOTE="sẽ export vào $dest"
    log "INFO" "[dry-run] Sẽ export database $DB_NAME + config.php vào $dest."
    return 0
  fi

  (umask 077 && mkdir -p "$dest") ||
    die "Không tạo được thư mục export: $dest."

  log "INFO" "Đang export database $DB_NAME + config vào $dest..."
  EXPORT_IN_PROGRESS=1

  # Bật maintenance mode để dữ liệu không đổi trong lúc dump.
  if [[ -n "$PHP_BIN" && -f "$NC_DIR/occ" ]]; then
    local status_rc=0
    nextcloud_is_installed || status_rc=$?
    if ((status_rc == 0)); then
      if as_web_user "$PHP_BIN" "$NC_DIR/occ" maintenance:mode --on >/dev/null 2>&1; then
        MAINTENANCE_ON=1
      else
        log "WARN" "Không bật được maintenance mode; tiếp tục export."
      fi
    elif ((status_rc == 2)); then
      log "WARN" "Không đọc được trạng thái Nextcloud: ${NC_STATUS_OUT:-không có output}"
    fi
  fi

  dump_database "$dest/database.sql"

  if [[ -f "$NC_DIR/config/config.php" ]]; then
    cp -p "$NC_DIR/config/config.php" "$dest/config.php" ||
      die "Không copy được config.php vào $dest."
  fi
  if [[ -f "$NGINX_CONF" ]]; then
    as_root cp -p "$NGINX_CONF" "$dest/nginx-nextcloud.conf" 2>/dev/null ||
      log "WARN" "Không copy được cấu hình Nginx vào $dest."
  fi
  if [[ -n "$PHP_BIN" && -f "$NC_DIR/occ" ]]; then
    as_web_user "$PHP_BIN" "$NC_DIR/occ" status >"$dest/status.txt" 2>&1 || true
    as_web_user "$PHP_BIN" "$NC_DIR/occ" app:list >"$dest/apps.txt" 2>&1 || true
  fi

  cat >"$dest/RESTORE.txt" <<EOF
Bản export Nextcloud LEMP
Tạo lúc : $(date '+%Y-%m-%d %H:%M:%S')
Nguồn   : $NC_DIR
Dữ liệu : $NC_DATA
Database: $DB_NAME (user $DB_USER)

Cách khôi phục trên máy mới:
1. Cài LEMP + Nextcloud mới bằng install-nextcloud-lemp.sh.
2. Dừng Nextcloud và bật maintenance mode:
   sudo -u $WEB_USER php /var/www/nextcloud/occ maintenance:mode --on
3. Import database:
   sudo mariadb "$DB_NAME" < database.sql
4. Copy config.php vào /var/www/nextcloud/config/config.php rồi sửa
   dbname/dbuser/dbpassword/datadirectory cho khớp máy mới.
5. Copy dữ liệu người dùng vào datadirectory, chown cho $WEB_USER.
6. Chạy:
   sudo -u $WEB_USER php /var/www/nextcloud/occ maintenance:mode --off
   sudo -u $WEB_USER php /var/www/nextcloud/occ files:scan --all

Lưu ý: database.sql chứa metadata; file người dùng cần copy riêng từ
$NC_DATA nếu chưa có trong bản backup này.
EOF

  if [[ "$EUID" -ne 0 ]]; then
    as_root chown -R "$(id -u):$(id -g)" "$dest" 2>/dev/null || true
  fi

  EXPORT_IN_PROGRESS=0
  EXPORT_NOTE="đã export vào $dest"
  log "INFO" "Đã export database/config: $dest"
}

# ===== 7. Xác nhận và kế hoạch =====
# Menu chọn cách gỡ khi chạy tương tác: có/không export, giữ/xóa dữ liệu.
prompt_uninstall_choice() {
  local choice default_choice=1

  ((KEEP_DATA)) && default_choice=2
  ((EXPORT_ENABLED == 0)) && default_choice=3

  while :; do
    printf '\nChọn cách gỡ:\n' >&3
    printf '  1) Export database/config, gỡ Nextcloud, XÓA dữ liệu (mặc định)\n' >&3
    printf '  2) Export database/config, gỡ Nextcloud, GIỮ dữ liệu\n' >&3
    printf '  3) Không export, gỡ Nextcloud, XÓA dữ liệu\n' >&3
    printf '  4) Hủy\n' >&3
    printf 'Chọn [%s]: ' "$default_choice" >&3

    IFS= read -r choice <&3 || die "Đã hủy gỡ cài đặt."
    choice="${choice:-$default_choice}"

    case "$choice" in
      1)
        KEEP_DATA=0
        EXPORT_ENABLED=1
        return 0
        ;;
      2)
        KEEP_DATA=1
        EXPORT_ENABLED=1
        return 0
        ;;
      3)
        KEEP_DATA=0
        EXPORT_ENABLED=0
        return 0
        ;;
      4)
        die "Đã hủy gỡ cài đặt."
        ;;
      *)
        printf 'Lựa chọn không hợp lệ: %s\n' "$choice" >&3
        ;;
    esac
  done
}

# Hỏi xác nhận bằng cách nhập UNINSTALL, trừ khi --yes/--dry-run.
confirm_uninstall() {
  local answer="" data_message

  if [[ "$INSTALL_PRESENT" -eq 0 && "$LEFTOVER_PRESENT" -eq 0 ]]; then
    log "INFO" "Không thấy Nextcloud LEMP; không có gì để gỡ."
    return 0
  fi

  [[ "$DRY_RUN" -eq 1 || "$ASSUME_YES" -eq 1 ]] && return 0

  if ! exec 3<>/dev/tty; then
    die "Không có terminal để xác nhận. Dùng --yes trong CI/headless."
  fi

  # Nếu người dùng chưa chỉ định bằng flag/biến môi trường, cho chọn.
  if (( ! KEEP_DATA_EXPLICIT && ! EXPORT_EXPLICIT )); then
    prompt_uninstall_choice
  fi

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    data_message="giữ dữ liệu tại $NC_DATA"
  else
    data_message="XÓA VĨNH VIỄN dữ liệu tại $NC_DATA"
  fi

  log "INFO" "Đang chờ xác nhận: nhập UNINSTALL để gỡ."
  printf '\nCẢNH BÁO: thao tác sẽ gỡ Nextcloud LEMP, xóa database %s và %s.\n' \
    "$DB_NAME" "$data_message" >&3
  if ((EXPORT_ENABLED)); then
    printf 'Database và config sẽ được export trước khi gỡ.\n' >&3
  else
    printf 'KHÔNG export database/config trước khi gỡ.\n' >&3
  fi
  printf 'Nhập UNINSTALL để tiếp tục: ' >&3
  IFS= read -r answer <&3 || true
  exec 3>&-

  if [[ "$answer" == "UNINSTALL" ]]; then
    log "INFO" "Đã xác nhận gỡ cài đặt."
    return 0
  fi

  log "WARN" "Không nhận được UNINSTALL; hủy thao tác."
  die "Đã hủy gỡ cài đặt. Phải nhập chính xác UNINSTALL (chữ hoa) hoặc dùng --yes."
}

# In kế hoạch thao tác để người dùng biết chính xác sẽ làm gì.
show_plan() {
  local data_action="xóa dữ liệu $NC_DATA"
  local cred_action="xóa $CRED_FILE"
  local pkg_action="giữ gói Nginx/PHP/MariaDB/Redis"

  if [[ "$INSTALL_PRESENT" -eq 0 && "$LEFTOVER_PRESENT" -eq 0 ]]; then
    log "INFO" "Không có gì để thay đổi."
    return 0
  fi

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    data_action="giữ dữ liệu $NC_DATA"
    cred_action="giữ $CRED_FILE"
  fi
  if [[ "$REMOVE_PACKAGES" -eq 1 ]]; then
    pkg_action="gỡ gói Nginx + PHP-FPM (giữ MariaDB/Redis)"
  fi

  log "INFO" "Kế hoạch: gỡ cấu hình Nginx, cron, database $DB_NAME; $data_action; $cred_action; đóng cổng TCP/${NC_HTTP_PORT:-?} nếu có rule; $pkg_action."
  [[ -z "$EXPORT_NOTE" ]] || log "INFO" "Export database/config: $EXPORT_NOTE."
  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Không thực hiện thay đổi nào."
  fi
}

# ===== 8. Gỡ cài đặt =====
# Xoá server block Nextcloud và reload Nginx nếu đang chạy.
remove_web_config() {
  if [[ ! -e "$NGINX_CONF" ]]; then
    log "INFO" "Không thấy $NGINX_CONF; bỏ qua."
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ xoá $NGINX_CONF và reload nginx."
    return 0
  fi

  as_root rm -f -- "$NGINX_CONF" || die "Không xoá được $NGINX_CONF."
  log "INFO" "Đã xoá cấu hình Nginx: $NGINX_CONF"

  if command -v nginx >/dev/null 2>&1 &&
    as_root systemctl is-active --quiet nginx; then
    as_root nginx -t || log "WARN" "nginx -t báo lỗi sau khi xoá cấu hình Nextcloud."
    as_root systemctl reload nginx || log "WARN" "Không reload được Nginx."
    log "INFO" "Đã reload Nginx."
  fi
}

# Xoá cron background job do installer tạo.
remove_cron() {
  if [[ ! -e "$CRON_FILE" ]]; then
    log "INFO" "Không thấy $CRON_FILE; bỏ qua."
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ xoá $CRON_FILE."
    return 0
  fi

  as_root rm -f -- "$CRON_FILE" || die "Không xoá được $CRON_FILE."
  log "INFO" "Đã xoá cron: $CRON_FILE"
}

# Xoá database và user database. DROP USER cần quyền root nên thử bằng root trước.
drop_database() {
  local sql out

  if [[ "$INSTALL_PRESENT" -eq 0 ]]; then
    log "INFO" "Không có bản cài; không xoá database."
    return 0
  fi
  [[ -n "$MYSQL_BIN" ]] ||
    die "Không tìm thấy client MariaDB/MySQL để xoá database."

  sql="DROP DATABASE IF EXISTS \`$DB_NAME\`;"

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ chạy: DROP DATABASE \`$DB_NAME\`; DROP USER '$DB_USER'@'localhost';"
    return 0
  fi

  if ! out="$(as_root "$MYSQL_BIN" -e "$sql" 2>&1)"; then
    log "WARN" "Không xoá được database bằng root: $out"
    [[ -n "$DB_PASS" ]] ||
      die "Cần quyền root để xoá database $DB_NAME."
    if ! out="$(MYSQL_PWD="$DB_PASS" "$MYSQL_BIN" --user="$DB_USER" \
      --host="$DB_HOST_ARG" -e "$sql" 2>&1)"; then
      die "Không xoá được database $DB_NAME: ${out:-không có output}"
    fi
  fi
  log "INFO" "Đã xoá database $DB_NAME."

  if ! out="$(as_root "$MYSQL_BIN" \
    -e "DROP USER IF EXISTS '$DB_USER'@'localhost';" 2>&1)"; then
    log "WARN" "Không xoá được user database $DB_USER: $out"
    log "WARN" "Xoá thủ công: sudo mariadb -e \"DROP USER IF EXISTS '$DB_USER'@'localhost';\""
  else
    log "INFO" "Đã xoá user database $DB_USER."
  fi
}

# Xoá app code + config; giữ hoặc xoá dữ liệu tùy lựa chọn.
remove_files() {
  if [[ "$INSTALL_PRESENT" -eq 0 ]]; then
    log "INFO" "Không thấy $NC_DIR; bỏ qua bước xoá file."
    return 0
  fi

  local nc="${NC_DIR%/}" data="${NC_DATA%/}"

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    if [[ "$data" == "$nc" ]]; then
      log "INFO" "Dữ liệu trùng thư mục cài đặt ($NC_DIR); giữ nguyên toàn bộ."
      return 0
    fi
    if [[ "$data" == "$nc"/* ]]; then
      log "INFO" "Giữ dữ liệu $NC_DATA; xoá phần còn lại của $NC_DIR."
      if [[ "$DRY_RUN" -eq 1 ]]; then
        log "INFO" "[dry-run] Sẽ xoá $NC_DIR trừ $NC_DATA."
        return 0
      fi
      find "$nc" -mindepth 1 -maxdepth 1 \
        ! -name "$(basename "$data")" -exec rm -rf -- {} + ||
        die "Không xoá được nội dung $NC_DIR."
      log "INFO" "Đã giữ $NC_DATA và xoá phần còn lại của $NC_DIR."
    else
      safe_remove "$NC_DIR" "thư mục cài đặt"
    fi
    log "INFO" "Dữ liệu được giữ tại $NC_DATA."
    return 0
  fi

  safe_remove "$NC_DIR" "thư mục cài đặt"

  # Dữ liệu nằm ngoài thư mục cài đặt: chỉ xoá khi có dấu hiệu Nextcloud.
  if [[ "$data" != "$nc" && "$data" != "$nc"/* ]]; then
    if [[ -f "$data/.ocdata" ]]; then
      safe_remove "$NC_DATA" "thư mục dữ liệu"
    else
      log "WARN" "Giữ $NC_DATA vì không thấy .ocdata (không chắc là dữ liệu Nextcloud)."
    fi
  fi
}

# Xóa file thông tin đăng nhập do installer tạo (trừ khi --keep-data).
remove_credentials() {
  if [[ "$KEEP_DATA" -eq 1 ]]; then
    log "INFO" "Giữ file thông tin đăng nhập: $CRED_FILE"
    return 0
  fi

  if [[ ! -f "$CRED_FILE" ]]; then
    log "INFO" "Không thấy file thông tin đăng nhập: $CRED_FILE"
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ xóa: $CRED_FILE"
    return 0
  fi

  rm -f -- "$CRED_FILE" || die "Không xóa được file: $CRED_FILE"
  log "INFO" "Đã xóa file thông tin đăng nhập: $CRED_FILE"
}

# ===== 9. Firewall =====
# Kiểm tra UFW có rule ALLOW cho cổng TCP cụ thể hay chưa.
ufw_rule_exists() {
  local port="$1" out
  out="$(as_root ufw status numbered 2>/dev/null || true)"
  grep -Eq "(^|[^0-9])${port}/tcp([^0-9]|$)" <<<"$out" &&
    grep -Eq "${port}/tcp.*ALLOW" <<<"$out"
}

# Kiểm tra firewalld có mở cổng TCP cụ thể hay chưa.
firewalld_port_open() {
  local port="$1"
  as_root firewall-cmd --query-port="${port}/tcp" >/dev/null 2>&1
}

# Đóng cổng HTTP đã mở lúc cài. Chỉ xoá rule khớp đúng cổng, không tắt firewall.
close_http_firewall() {
  local out

  if [[ "$INSTALL_PRESENT" -eq 0 && "$LEFTOVER_PRESENT" -eq 0 ]]; then
    FIREWALL_NOTE="không có Nextcloud LEMP lúc bắt đầu; giữ nguyên firewall"
    log "INFO" "Không có Nextcloud LEMP; không đóng cổng để tránh ảnh hưởng dịch vụ khác."
    return 0
  fi

  if ! command -v ufw >/dev/null 2>&1 && ! command -v firewall-cmd >/dev/null 2>&1; then
    FIREWALL_NOTE="không có UFW/firewalld; không cần đóng cổng"
    log "INFO" "Không tìm thấy UFW hoặc firewalld; bỏ qua bước đóng cổng $NC_HTTP_PORT."
    return 0
  fi

  if command -v ufw >/dev/null 2>&1 && ufw_rule_exists "$NC_HTTP_PORT"; then
    FIREWALL_RULE_FOUND=1
    FIREWALL_BACKEND="ufw"
  elif command -v firewall-cmd >/dev/null 2>&1 && firewalld_port_open "$NC_HTTP_PORT"; then
    FIREWALL_RULE_FOUND=1
    FIREWALL_BACKEND="firewalld"
  else
    FIREWALL_NOTE="không thấy rule TCP/$NC_HTTP_PORT; giữ nguyên firewall"
    log "INFO" "Firewall không có rule mở TCP/$NC_HTTP_PORT; không cần đóng."
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    if [[ "$FIREWALL_BACKEND" == "ufw" ]]; then
      FIREWALL_NOTE="sẽ đóng TCP/$NC_HTTP_PORT trên UFW"
      log "INFO" "[dry-run] Sẽ chạy: ufw delete allow $NC_HTTP_PORT/tcp"
    else
      FIREWALL_NOTE="sẽ đóng TCP/$NC_HTTP_PORT trên firewalld"
      log "INFO" "[dry-run] Sẽ chạy: firewall-cmd --permanent --remove-port=$NC_HTTP_PORT/tcp && firewall-cmd --reload"
    fi
    return 0
  fi

  if [[ "$FIREWALL_BACKEND" == "ufw" ]]; then
    log "INFO" "Đóng cổng TCP/$NC_HTTP_PORT trên UFW."
    if out="$(as_root ufw delete allow "$NC_HTTP_PORT/tcp" 2>&1)"; then
      FIREWALL_NOTE="đã đóng TCP/$NC_HTTP_PORT trên UFW"
      log "INFO" "Đã xoá rule ALLOW TCP/$NC_HTTP_PORT."
    else
      FIREWALL_NOTE="CHƯA đóng được; chạy: sudo ufw delete allow $NC_HTTP_PORT/tcp"
      log "WARN" "Không xoá được rule TCP/$NC_HTTP_PORT: $out"
      log "WARN" "Đóng thủ công: sudo ufw delete allow $NC_HTTP_PORT/tcp"
    fi
    return 0
  fi

  log "INFO" "Đóng cổng TCP/$NC_HTTP_PORT trên firewalld."
  if out="$(as_root firewall-cmd --permanent --remove-port="$NC_HTTP_PORT/tcp" 2>&1)" &&
    as_root firewall-cmd --reload >/dev/null 2>&1; then
    FIREWALL_NOTE="đã đóng TCP/$NC_HTTP_PORT trên firewalld"
    log "INFO" "Đã xoá rule mở TCP/$NC_HTTP_PORT trên firewalld."
  else
    FIREWALL_NOTE="CHƯA đóng được; chạy: sudo firewall-cmd --permanent --remove-port=$NC_HTTP_PORT/tcp && sudo firewall-cmd --reload"
    log "WARN" "Không xoá được rule TCP/$NC_HTTP_PORT trên firewalld: $out"
  fi
}

# Xác minh rule firewall đã được xoá sau khi đóng cổng.
verify_firewall() {
  [[ "$DRY_RUN" -eq 1 ]] && return 0
  ((FIREWALL_RULE_FOUND)) || return 0

  case "$FIREWALL_BACKEND" in
    ufw)
      command -v ufw >/dev/null 2>&1 || return 0
      if ufw_rule_exists "$NC_HTTP_PORT"; then
        log "WARN" "Rule TCP/$NC_HTTP_PORT vẫn còn trong UFW; đóng thủ công: sudo ufw delete allow $NC_HTTP_PORT/tcp"
      else
        log "INFO" "Đã xác minh: UFW không còn rule ALLOW TCP/$NC_HTTP_PORT."
      fi
      ;;
    firewalld)
      command -v firewall-cmd >/dev/null 2>&1 || return 0
      if firewalld_port_open "$NC_HTTP_PORT"; then
        log "WARN" "Cổng TCP/$NC_HTTP_PORT vẫn mở trong firewalld; đóng thủ công: sudo firewall-cmd --permanent --remove-port=$NC_HTTP_PORT/tcp && sudo firewall-cmd --reload"
      else
        log "INFO" "Đã xác minh: firewalld không còn mở TCP/$NC_HTTP_PORT."
      fi
      ;;
  esac
}

# ===== 10. Gỡ gói LEMP (tùy chọn) =====
# Chỉ gỡ Nginx + PHP-FPM; giữ MariaDB/Redis vì có thể chứa dữ liệu ứng dụng khác.
remove_stack_packages() {
  local out

  if [[ "$REMOVE_PACKAGES" -eq 0 ]]; then
    PACKAGES_NOTE="giữ nguyên gói hệ thống"
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    PACKAGES_NOTE="sẽ gỡ Nginx + PHP-FPM"
    log "INFO" "[dry-run] Sẽ gỡ gói Nginx và PHP-FPM; giữ MariaDB/Redis."
    return 0
  fi

  log "WARN" "Gỡ gói Nginx/PHP-FPM; MariaDB và Redis được giữ để không mất dữ liệu khác."

  case "$OS_FAMILY" in
    debian)
      if ! out="$(as_root env DEBIAN_FRONTEND=noninteractive \
        apt-get purge -y nginx nginx-common nginx-core 2>&1)"; then
        log "WARN" "Không gỡ được Nginx: $out"
      fi
      if [[ -n "$PHP_MM" ]]; then
        if ! out="$(as_root env DEBIAN_FRONTEND=noninteractive apt-get purge -y \
          "php${PHP_MM}-fpm" "php${PHP_MM}-cli" "php${PHP_MM}-mysql" \
          "php${PHP_MM}-mbstring" "php${PHP_MM}-xml" "php${PHP_MM}-curl" \
          "php${PHP_MM}-gd" "php${PHP_MM}-zip" "php${PHP_MM}-intl" \
          "php${PHP_MM}-bcmath" "php${PHP_MM}-gmp" 2>&1)"; then
          log "WARN" "Không gỡ được gói PHP: $out"
        fi
      fi
      as_root apt-get autoremove -y >/dev/null 2>&1 || true
      ;;
    rhel)
      if ! out="$(as_root dnf remove -y nginx php-fpm php-cli 2>&1)"; then
        log "WARN" "Không gỡ được Nginx/PHP-FPM: $out"
      fi
      ;;
    *)
      log "WARN" "Hệ điều hành không xác định; bỏ qua bước gỡ gói."
      ;;
  esac

  PACKAGES_NOTE="đã gỡ Nginx + PHP-FPM (giữ MariaDB/Redis)"
}

# ===== 11. Xác minh và đo thời gian =====
# Kiểm tra các thành phần đã gỡ đúng như lựa chọn.
verify_uninstall() {
  [[ "$DRY_RUN" -eq 1 ]] && return 0

  if [[ "$INSTALL_PRESENT" -eq 1 && "$KEEP_DATA" -eq 0 ]]; then
    if [[ -f "$NC_DIR/config/config.php" ]]; then
      die "config.php vẫn còn sau khi gỡ: $NC_DIR/config/config.php"
    fi
  fi

  if [[ -e "$NGINX_CONF" ]]; then
    log "WARN" "Cấu hình Nginx vẫn còn: $NGINX_CONF"
  else
    log "INFO" "Đã xoá cấu hình Nginx."
  fi

  if [[ -e "$CRON_FILE" ]]; then
    log "WARN" "Cron Nextcloud vẫn còn: $CRON_FILE"
  else
    log "INFO" "Đã xoá cron Nextcloud."
  fi

  if [[ "$INSTALL_PRESENT" -eq 1 && -n "$MYSQL_BIN" ]]; then
    local out rc
    if out="$(as_root "$MYSQL_BIN" -N -e "SHOW DATABASES LIKE '$DB_NAME'" 2>&1)"; then
      rc=0
    else
      rc=$?
    fi
    if ((rc != 0)); then
      log "WARN" "Không kiểm tra được database $DB_NAME (exit=$rc): ${out:-không có output}"
    elif [[ -n "$out" ]]; then
      log "WARN" "Database $DB_NAME vẫn còn; xoá thủ công: sudo mariadb -e \"DROP DATABASE $DB_NAME;\""
    else
      log "INFO" "Đã xác minh: database $DB_NAME không còn."
    fi
  fi

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    log "INFO" "Dữ liệu được giữ tại $NC_DATA."
  fi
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
    [[ -n "$LAST_ERROR" ]] || LAST_ERROR="Bước thất bại: $name (exit=$code)"
    return "$code"
  fi
}

# ===== 12. Chẩn đoán lỗi và báo cáo =====
# Kiểm tra file log có chứa một mẫu lỗi hay không.
log_contains() {
  [[ -r "$LOG_FILE" ]] && LC_ALL=C grep -Eiq -- "$1" "$LOG_FILE"
}

# In gợi ý khắc phục dựa trên các mẫu lỗi phổ biến của LEMP.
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
Access denied|ERROR 1045|ERROR 1044=>Sai hoặc thiếu quyền database; kiểm tra dbuser/dbpassword trong config.php hoặc chạy bằng root.
Can't connect|ERROR 2002|ERROR 2003|Connection refused=>MariaDB chưa chạy: sudo systemctl status mariadb.
command not found=>Thiếu lệnh cần thiết; cài gói tương ứng (mariadb-client, php-cli, nginx) rồi chạy lại.
Permission denied|not root|requires root=>Cần chạy bằng root hoặc user có sudo.
No space left on device|ENOSPC=>Giải phóng dung lượng trên /var rồi chạy lại.
maintenance=>Nextcloud có thể còn maintenance mode; tắt bằng: sudo -u www-data php /var/www/nextcloud/occ maintenance:mode --off
HINTS
  ((found)) || printf 'Gợi ý      : Xem 100 dòng log cuối để xác định nguyên nhân.\n'
}

# In báo cáo cuối: trạng thái, file, database, dữ liệu và thời gian.
print_summary() {
  local code="$1" status item last_entry data_state db_state nginx_state

  if ((code == 0)); then status="THÀNH CÔNG"; else status="THẤT BẠI (exit=$code)"; fi
  if [[ "$DRY_RUN" -eq 1 && "$code" -eq 0 ]]; then
    status="MÔ PHỎNG THÀNH CÔNG (chưa thay đổi hệ thống)"
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    if [[ "$KEEP_DATA" -eq 1 ]]; then
      data_state="sẽ giữ tại $NC_DATA"
    else
      data_state="sẽ xóa $NC_DATA"
    fi
    db_state="sẽ xóa $DB_NAME"
  elif [[ "$INSTALL_PRESENT" -eq 0 ]]; then
    data_state="không có bản cài"
    db_state="không có bản cài"
  elif [[ "$KEEP_DATA" -eq 1 ]]; then
    data_state="giữ tại $NC_DATA"
    db_state="đã xóa $DB_NAME"
  elif [[ -e "$NC_DIR" ]]; then
    data_state="còn tại $NC_DATA"
    db_state="đã xóa $DB_NAME"
  else
    data_state="đã xóa"
    db_state="đã xóa $DB_NAME"
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    nginx_state="sẽ xóa"
  elif [[ -e "$NGINX_CONF" ]]; then
    nginx_state="còn"
  else
    nginx_state="đã xóa"
  fi

  printf '\n%s\n' '=========== KẾT QUẢ GỠ CÀI ĐẶT (LEMP) ==========='
  printf 'Trạng thái : %s\n' "$status"
  printf 'Hệ điều hành: %s\n' "$(os_name)"
  printf 'Nextcloud  : %s\n' "$NC_DIR"
  printf 'Dữ liệu    : %s\n' "$data_state"
  printf 'Database   : %s\n' "$db_state"
  printf 'Nginx site : %s\n' "$nginx_state"
  if [[ -n "$EXPORT_NOTE" ]]; then
    printf 'Export DB  : %s\n' "$EXPORT_NOTE"
  fi
  if [[ -n "$NC_HTTP_PORT" ]]; then
    printf 'Cổng HTTP  : %s\n' "$NC_HTTP_PORT"
    [[ -z "$FIREWALL_NOTE" ]] || printf 'Firewall   : %s\n' "$FIREWALL_NOTE"
  fi
  [[ -z "$PACKAGES_NOTE" ]] || printf 'Gói LEMP   : %s\n' "$PACKAGES_NOTE"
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

  if ((code != 0)); then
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
    if [[ -r "$LOG_FILE" ]]; then
      printf 'Log cuối   :\n'
      tail -n 20 "$LOG_FILE" | sed 's/^/  /'
    fi
  fi
  printf '%s\n' '=================================================='
}

# ===== 13. Trap và luồng chính =====
# Trap ERR: chỉ lưu/log lỗi đầu tiên; bỏ qua nếu die() đã ghi nguyên nhân.
on_error() {
  [[ -z "$LAST_ERROR" ]] || return 0
  LAST_ERROR="exit=$1 tại dòng $2: $3"
  log "ERROR" "Lỗi tại dòng $2, exit=$1: $3"
}

# Trap EXIT: tắt maintenance mode nếu còn sót, in báo cáo và giữ mã thoát.
on_exit() {
  local code=$?
  set +e
  trap - ERR EXIT

  if ((code != 0)) && ((EXPORT_IN_PROGRESS)) && [[ -f "$NC_DIR/config/config.php" ]]; then
    log "WARN" "Export bị gián đoạn; bản export có thể còn dở trong ${EXPORT_DEST:-$HOME}."
    log "WARN" "Kiểm tra maintenance mode: sudo -u ${WEB_USER:-www-data} php $NC_DIR/occ maintenance:mode"
  fi

  if ((MAINTENANCE_ON)) && [[ -f "$NC_DIR/config/config.php" && -n "$PHP_BIN" ]]; then
    log "WARN" "Đang tắt maintenance mode còn sót."
    as_web_user "$PHP_BIN" "$NC_DIR/occ" maintenance:mode --off >/dev/null 2>&1 ||
      log "WARN" "Không tắt được maintenance mode; chạy: sudo -u ${WEB_USER:-www-data} php $NC_DIR/occ maintenance:mode --off"
  fi

  print_summary "$code"
  exit "$code"
}

# Luồng chính: phát hiện → xác nhận → export → gỡ → xác minh.
main() {
  parse_args "$@"

  [[ -n "${HOME:-}" ]] || {
    printf 'Lỗi: HOME chưa được thiết lập.\n' >&2
    exit 1
  }

  init_logging
  trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
  trap on_exit EXIT
  trap 'log "WARN" "Đã nhận tín hiệu hủy."; exit 130' INT TERM

  log "INFO" "Gỡ Nextcloud LEMP trên $(os_name) ($(uname -m))"
  log "INFO" "Log: $LOG_FILE"
  [[ "$(uname -s)" == Linux ]] || die "Script chỉ hỗ trợ Linux."
  if [[ "$EUID" -ne 0 ]] && ! command -v sudo >/dev/null 2>&1; then
    die "Cần chạy bằng root hoặc có sudo."
  fi
  [[ "$EUID" -ne 0 ]] || log "WARN" "Đang chạy bằng root; file của root sẽ được xử lý."

  run_step "Phát hiện bản cài LEMP" detect_installation
  run_step "Đọc cổng HTTP" detect_http_port
  run_step "Xác nhận phạm vi gỡ cài đặt" confirm_uninstall
  run_step "Export database trước khi gỡ" export_before_uninstall
  run_step "Hiển thị kế hoạch" show_plan

  if [[ "$DRY_RUN" -eq 0 ]]; then
    run_step "Gỡ cấu hình Nginx" remove_web_config
    run_step "Xoá cron Nextcloud" remove_cron
    run_step "Xoá database Nextcloud" drop_database
    run_step "Xoá file Nextcloud" remove_files
    run_step "Dọn thông tin đăng nhập" remove_credentials
  fi
  run_step "Đóng cổng HTTP trên firewall" close_http_firewall
  if [[ "$DRY_RUN" -eq 0 ]]; then
    run_step "Gỡ gói LEMP (tùy chọn)" remove_stack_packages
    run_step "Kiểm tra kết quả" verify_uninstall
    run_step "Kiểm tra firewall" verify_firewall
  fi
}

main "$@"
