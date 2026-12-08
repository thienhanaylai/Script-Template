#!/usr/bin/env bash
#
# Cài Nextcloud Snap với S3 làm PRIMARY STORAGE (objectstore).
# Đây không phải External Storage: toàn bộ file người dùng chính được lưu trên S3.
# Cổng HTTP mặc định ngẫu nhiên; dùng NEXTCLOUD_HTTP_PORT để chọn cố định hoặc
# NEXTCLOUD_RANDOM_PORT=0 để dùng cổng 80.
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
NC_HTTP_PORT=""
FIREWALL_NOTE=""
REQUESTED_HTTP_PORT="${NEXTCLOUD_HTTP_PORT:-}"
RANDOM_HTTP_PORT="${NEXTCLOUD_RANDOM_PORT:-1}"
RANDOM_PORT_EXPLICIT="${NEXTCLOUD_RANDOM_PORT+x}"
# Cổng mặc định của dịch vụ phổ biến; không dùng cho cổng random.
RESERVED_PORTS="80 443 1080 1433 1521 2049 2181 2375 2376 2379 2380 3000 3128 3306 3389 4369 5000 5432 5601 5672 5900 5984 6379 6443 7000 7199 8000 8008 8080 8081 8086 8088 8090 8161 8443 8500 8888 9000 9042 9090 9091 9092 9200 9300 9418 9443 10000 11211 15672 18789 19001 25565 27017 27018 27019 28015 28016 28017 28018 28019 29015 30000 32400 33060 50000 50070 50075 50090 50470 61613 61614 61616 61617"
# installed = vừa ghi S3 từ biến môi trường; configured = đọc objectstore có sẵn;
# pending = còn giá trị CHANGE_ME, chờ người dùng sửa config.php.
S3_MODE=""
S3_ENV_READY=0
S3_ENV_PARTIAL=0
PROMPT_VALUE=""
BOOL_VALUE=""
S3_BUCKET=""
S3_KEY=""
S3_SECRET=""
S3_HOSTNAME=""
S3_REGION=""
S3_PORT=""
S3_USE_SSL="true"
S3_PATH_STYLE="false"
S3_AUTOCREATE="true"
S3_OBJECT_PREFIX="urn:oid:"
S3_SIGNATURE="v4"
SIGNATURE_VALUE=""
S3_VALIDATION_ERROR=""
S3_CONFIG_INVALID=0
ENDPOINT_HOST=""
ENDPOINT_PORT=""
ENDPOINT_SSL="true"
CRED_FILE=""
S3_CONFIG_BACKUP=""
CONFIG_MODIFIED_BY_SCRIPT=0
NEXTCLOUD_INSTALLED_BY_SCRIPT=0
SNAPD_INSTALLED_BY_SCRIPT=0
INITIAL_SNAPD_INSTALLED=0
INITIAL_CONFIG_EXISTS=0
INITIAL_CONFIG_BACKUP=""
INITIAL_CRED_BACKUP=""
INITIAL_CRED_EXISTS=0
ROLLBACK_DONE=0
ROLLBACK_NEEDED=0
STATE_DIR=""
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
  local out
  if command -v ss >/dev/null 2>&1; then
    [[ -n "$(ss -ltnH "sport = :$1" 2>/dev/null)" ]]
    return
  fi
  if command -v netstat >/dev/null 2>&1; then
    out="$(netstat -ltn 2>/dev/null || true)"
    awk -v p=":$1" '$4 ~ p "$" { found = 1 } END { exit(found ? 0 : 1) }' <<<"$out"
    return
  fi
  return 1
}

# Cổng có nằm trong danh sách mặc định của dịch vụ khác không.
reserved_port() {
  [[ " $RESERVED_PORTS " == *" $1 "* ]]
}

# Cổng đã đăng ký cho dịch vụ TCP khác trong /etc/services hay chưa.
registered_service_port() {
  [[ -r /etc/services ]] || return 1
  awk -v p="$1" '
    $2 ~ /\/tcp$/ {
      split($2, a, "/")
      if (a[1] + 0 == p) { found = 1; exit }
    }
    END { exit(found ? 0 : 1) }
  ' /etc/services
}

# Chọn cổng TCP ngẫu nhiên, tránh cổng dịch vụ và dải ephemeral của kernel.
random_free_port() {
  local i port eph_low=32768 eph_high=60999 low high span

  if [[ -r /proc/sys/net/ipv4/ip_local_port_range ]]; then
    read -r eph_low eph_high </proc/sys/net/ipv4/ip_local_port_range || true
  fi
  [[ "$eph_low" =~ ^[0-9]+$ ]] || eph_low=32768
  [[ "$eph_high" =~ ^[0-9]+$ ]] || eph_high=60999

  # Ưu tiên khoảng dưới ephemeral (thường 20000-32767); nếu không đủ thì
  # dùng khoảng trên ephemeral.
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
  if ((span < 1000)); then
    low=20000
    high=32767
    span=$((high - low + 1))
  fi

  for ((i = 0; i < 200; i++)); do
    port=$(( RANDOM % span + low ))
    reserved_port "$port" && continue
    registered_service_port "$port" && continue
    port_in_use "$port" && continue
    printf '%s' "$port"
    return 0
  done
  return 1
}

# Xác định cổng HTTP: biến môi trường → random → 80 hoặc random khi 80 bận.
resolve_http_port() {
  local random_flag="${RANDOM_HTTP_PORT,,}" port

  case "$random_flag" in
    1 | true | yes | on) random_flag=1 ;;
    0 | false | no | off | "") random_flag=0 ;;
    *) die "NEXTCLOUD_RANDOM_PORT chỉ nhận true/false." ;;
  esac

  if [[ -n "$REQUESTED_HTTP_PORT" ]]; then
    [[ "$REQUESTED_HTTP_PORT" =~ ^[0-9]+$ ]] ||
      die "NEXTCLOUD_HTTP_PORT phải là số: $REQUESTED_HTTP_PORT."
    port=$((10#$REQUESTED_HTTP_PORT))
    ((port >= 1 && port <= 65535)) ||
      die "NEXTCLOUD_HTTP_PORT phải trong khoảng 1-65535: $REQUESTED_HTTP_PORT."
    NC_HTTP_PORT="$port"
    if [[ "$NC_HTTP_PORT" != "80" ]]; then
      if reserved_port "$NC_HTTP_PORT" || registered_service_port "$NC_HTTP_PORT"; then
        log "WARN" "Cổng $NC_HTTP_PORT là cổng mặc định của dịch vụ khác; kiểm tra kỹ."
      fi
      if port_in_use "$NC_HTTP_PORT"; then
        log "WARN" "Cổng $NC_HTTP_PORT đang được dùng; Nextcloud có thể không khởi động được."
      fi
    fi
    log "INFO" "Cổng HTTP do người dùng chọn: $NC_HTTP_PORT."
    return 0
  fi

  if snap_installed; then
    port="$(as_root snap get nextcloud ports.http 2>/dev/null || true)"
    if [[ "$port" =~ ^[0-9]+$ ]] && ((10#$port >= 1 && 10#$port <= 65535)); then
      if [[ -z "$RANDOM_PORT_EXPLICIT" || "$random_flag" == 0 ]]; then
        NC_HTTP_PORT=$((10#$port))
        log "INFO" "Giữ cổng HTTP hiện tại: $NC_HTTP_PORT."
        return 0
      fi
    fi
  fi

  if ((random_flag)); then
    NC_HTTP_PORT="$(random_free_port)" ||
      die "Không tìm được cổng HTTP trống sau 200 lần thử."
    log "INFO" "Cổng HTTP ngẫu nhiên: $NC_HTTP_PORT."
    return 0
  fi

  if ! snap_installed && port_in_use 80; then
    NC_HTTP_PORT="$(random_free_port)" ||
      die "Cổng 80 đang bận và không tìm được cổng thay thế."
    log "WARN" "Cổng 80 đang bận; dùng cổng HTTP ngẫu nhiên $NC_HTTP_PORT."
    log "WARN" "Snap có thể vẫn cần cổng 80 lúc cài; nếu lỗi, dừng dịch vụ giữ cổng 80 rồi chạy lại."
    return 0
  fi

  NC_HTTP_PORT=80
  log "INFO" "Cổng HTTP: 80 (NEXTCLOUD_RANDOM_PORT=0)."
}

# URL công khai của Nextcloud, tự thêm cổng khi khác 80.
nextcloud_url() {
  local host="${1:-${SERVER_IP:-localhost}}"
  if [[ -z "$NC_HTTP_PORT" || "$NC_HTTP_PORT" == "80" ]]; then
    printf 'http://%s' "$host"
  else
    printf 'http://%s:%s' "$host" "$NC_HTTP_PORT"
  fi
}

# URL nội bộ dùng cho kiểm tra status.php.
nextcloud_local_url() {
  if [[ -z "$NC_HTTP_PORT" || "$NC_HTTP_PORT" == "80" ]]; then
    printf 'http://127.0.0.1'
  else
    printf 'http://127.0.0.1:%s' "$NC_HTTP_PORT"
  fi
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

  resolve_http_port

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
    SNAPD_INSTALLED_BY_SCRIPT=1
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
  NEXTCLOUD_INSTALLED_BY_SCRIPT=1
  snap_run install nextcloud
}

# Áp dụng cổng HTTP cho Nextcloud Snap (chỉ đổi khi khác 80).
configure_http_port() {
  local current=""
  [[ -n "$NC_HTTP_PORT" ]] || die "Chưa xác định được cổng HTTP."

  if [[ "$NC_HTTP_PORT" == "80" ]]; then
    log "INFO" "Giữ cổng HTTP mặc định 80."
    return 0
  fi

  current="$(as_root snap get nextcloud ports.http 2>/dev/null || true)"
  if [[ "$current" == "$NC_HTTP_PORT" ]] && port_in_use "$NC_HTTP_PORT"; then
    log "INFO" "Cổng HTTP $NC_HTTP_PORT đang hoạt động."
    return 0
  fi
  if [[ "$current" != "$NC_HTTP_PORT" ]]; then
    port_in_use "$NC_HTTP_PORT" &&
      die "Cổng $NC_HTTP_PORT vừa bị dịch vụ khác dùng; chọn cổng khác."
    log "INFO" "Đặt Nextcloud HTTP port=$NC_HTTP_PORT."
    as_root snap set nextcloud ports.http="$NC_HTTP_PORT" ||
      die "Không đặt được cổng HTTP $NC_HTTP_PORT."
  fi

  # snap set có thể chưa restart Apache; restart và chờ cổng thực sự mở.
  as_root snap restart nextcloud.apache >/dev/null 2>&1 || true
  for _ in {1..30}; do
    port_in_use "$NC_HTTP_PORT" && return 0
    sleep 1
  done
  die "Apache chưa lắng nghe cổng $NC_HTTP_PORT sau 30 giây; kiểm tra: snap services nextcloud."
}

# Cho phép truy cập HTTP qua UFW nếu UFW đã được cài.
# Không tự bật UFW vì việc đó có thể làm mất kết nối SSH hiện tại.
allow_http_firewall() {
  [[ -n "$NC_HTTP_PORT" ]] || die "Chưa xác định được cổng HTTP để mở firewall."

  if ! command -v ufw >/dev/null 2>&1; then
    FIREWALL_NOTE="không có UFW; không cần mở cổng"
    log "INFO" "Không tìm thấy UFW; bỏ qua bước mở firewall cho cổng $NC_HTTP_PORT."
    return 0
  fi

  log "INFO" "Cho phép TCP/$NC_HTTP_PORT qua UFW."
  if as_root ufw allow "$NC_HTTP_PORT/tcp"; then
    FIREWALL_NOTE="đã mở TCP/$NC_HTTP_PORT trên UFW"
  else
    FIREWALL_NOTE="CHƯA mở được; chạy: sudo ufw allow $NC_HTTP_PORT/tcp"
    log "WARN" "Không mở được TCP/$NC_HTTP_PORT qua UFW; mở thủ công: sudo ufw allow $NC_HTTP_PORT/tcp"
  fi
}

# Chụp trạng thái trước khi thay đổi để có thể hoàn tác nếu quá trình cài lỗi.
capture_initial_state() {
  STATE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/nextcloud-s3-state.XXXXXX")" ||
    die "Không tạo được thư mục trạng thái tạm để rollback."

  if command -v snap >/dev/null 2>&1; then
    INITIAL_SNAPD_INSTALLED=1
  else
    INITIAL_SNAPD_INSTALLED=0
  fi

  if as_root test -f "$CONFIG_PHP"; then
    INITIAL_CONFIG_EXISTS=1
    INITIAL_CONFIG_BACKUP="$STATE_DIR/config.php"
    as_root cp -p "$CONFIG_PHP" "$INITIAL_CONFIG_BACKUP" ||
      die "Không sao lưu được config.php trước khi cài."
  else
    INITIAL_CONFIG_EXISTS=0
  fi

  if [[ -e "$HOME/nextcloud-credentials.txt" ]]; then
    INITIAL_CRED_EXISTS=1
    INITIAL_CRED_BACKUP="$STATE_DIR/nextcloud-credentials.txt"
    cp -p "$HOME/nextcloud-credentials.txt" "$INITIAL_CRED_BACKUP" ||
      die "Không sao lưu được file thông tin đăng nhập hiện có."
  else
    INITIAL_CRED_EXISTS=0
  fi
  ROLLBACK_NEEDED=1
}

# Khôi phục trạng thái ban đầu; không dùng die vì đang chạy trong EXIT trap.
rollback_installation() {
  local rollback_failed=0
  ((ROLLBACK_NEEDED)) || return 0
  ((ROLLBACK_DONE)) && return 0
  ROLLBACK_DONE=1

  log "WARN" "Đang hoàn tác thay đổi do cài đặt thất bại..."

  if ((CONFIG_MODIFIED_BY_SCRIPT)); then
    if ((INITIAL_CONFIG_EXISTS)) && [[ -f "$INITIAL_CONFIG_BACKUP" ]]; then
      if ! as_root cp -p "$INITIAL_CONFIG_BACKUP" "$CONFIG_PHP"; then
        log "ERROR" "Không khôi phục được $CONFIG_PHP."
        rollback_failed=1
      else
        log "INFO" "Đã khôi phục config.php về trạng thái ban đầu."
      fi
    elif as_root test -e "$CONFIG_PHP"; then
      if ! as_root rm -f "$CONFIG_PHP"; then
        log "ERROR" "Không xóa được config.php đã tạo trong lần cài này."
        rollback_failed=1
      fi
    fi
  fi

  if [[ -n "$S3_CONFIG_BACKUP" ]]; then
    as_root rm -f "$S3_CONFIG_BACKUP" >/dev/null 2>&1 || true
  fi

  if [[ -n "$CRED_FILE" ]]; then
    if ((INITIAL_CRED_EXISTS)) && [[ -f "$INITIAL_CRED_BACKUP" ]]; then
      cp -p "$INITIAL_CRED_BACKUP" "$CRED_FILE" ||
        {
          log "ERROR" "Không khôi phục được $CRED_FILE."
          rollback_failed=1
        }
    elif [[ -e "$CRED_FILE" ]]; then
      rm -f "$CRED_FILE" ||
        {
          log "ERROR" "Không xóa được file credentials đã tạo."
          rollback_failed=1
        }
    fi
  fi

  if ((NEXTCLOUD_INSTALLED_BY_SCRIPT)) && snap_installed; then
    log "INFO" "Đang gỡ Nextcloud Snap đã được cài trong lần chạy này..."
    if ! as_root snap remove --purge nextcloud; then
      log "ERROR" "Không gỡ được Nextcloud Snap; cần chạy: sudo snap remove --purge nextcloud"
      rollback_failed=1
    fi
  fi

  if ((SNAPD_INSTALLED_BY_SCRIPT)) && ! ((INITIAL_SNAPD_INSTALLED)); then
    if command -v apt-get >/dev/null 2>&1; then
      log "INFO" "Đang gỡ snapd đã được cài trong lần chạy này..."
      as_root env DEBIAN_FRONTEND=noninteractive apt-get purge -y snapd >/dev/null 2>&1 || {
        log "WARN" "Không gỡ được snapd tự động; có thể gỡ thủ công nếu cần."
        rollback_failed=1
      }
    fi
  fi

  if [[ -n "$STATE_DIR" && -d "$STATE_DIR" ]]; then
    rm -rf "$STATE_DIR"
  fi
  if ((rollback_failed)); then
    log "ERROR" "Hoàn tác chưa hoàn tất; kiểm tra các dòng ERROR ở trên."
    return 1
  fi
  log "INFO" "Đã hoàn tác cài đặt; hệ thống trở về trạng thái ban đầu."
  return 0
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

# Mở /dev/tty để hỏi cấu hình khi chạy qua curl | bash.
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

# Hỏi cấu hình S3 từng phần; chỉ gọi khi có terminal.
prompt_s3_config() {
  local bucket="${NEXTCLOUD_S3_BUCKET:-}"
  local access="${NEXTCLOUD_S3_ACCESS_KEY:-}"
  local secret="${NEXTCLOUD_S3_SECRET_KEY:-}"
  local provider region="" hostname="" port="" ssl="true" path_style="false"
  local autocreate="true" default_ssl="true" default_path="true"
  local default_autocreate="true" default_provider=1 default_signature="v4"
  local default_port="443" endpoint=""
  local object_prefix="${NEXTCLOUD_S3_OBJECT_PREFIX:-urn:oid:}"

  printf '\n' >&4
  printf 'Cấu hình S3 Primary Storage\n' >&4
  printf 'Nhấn Enter để dùng giá trị trong ngoặc hoặc mặc định.\n' >&4
  printf 'Bucket phải mới và hoàn toàn trống; file có sẵn trong bucket không dùng được cho Primary.\n' >&4

  # 1. Hỏi loại S3 trước.
  if [[ -n "${NEXTCLOUD_S3_HOSTNAME:-}" ]]; then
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
      if [[ -n "${NEXTCLOUD_S3_HOSTNAME:-}" ]]; then
        endpoint="${NEXTCLOUD_S3_HOSTNAME}"
        printf 'API endpoint: %s (từ biến môi trường)\n' "$endpoint" >&4
      else
        ask_required "API endpoint (hostname gốc, ví dụ https://s3.example.com:9000)"
        endpoint="$PROMPT_VALUE"
      fi
      if parse_endpoint "$endpoint"; then
        break
      fi
      printf 'API endpoint không hợp lệ. Nhập hostname/IP, có thể kèm port.\n' >&4
      if [[ -n "${NEXTCLOUD_S3_HOSTNAME:-}" ]]; then
        unset NEXTCLOUD_S3_HOSTNAME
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
        if [[ -n "$ENDPOINT_PORT" ]]; then
          default_port="$ENDPOINT_PORT"
        elif [[ "$ssl" == "true" ]]; then
          default_port="443"
        else
          default_port="80"
        fi
        ask_value "Port" "$default_port"
        port="$PROMPT_VALUE"
      fi
    else
      if [[ -n "$ENDPOINT_PORT" ]]; then
        default_port="$ENDPOINT_PORT"
      elif [[ "$ssl" == "true" ]]; then
        default_port="443"
      else
        default_port="80"
      fi
      ask_value "Port" "$default_port"
      port="$PROMPT_VALUE"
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
  else
    while :; do
      ask_required "Bucket S3"
      bucket="$PROMPT_VALUE"
      if validate_bucket_name "$bucket"; then
        break
      fi
      printf 'Bucket không hợp lệ: dùng 3-63 ký tự, chữ thường, số, dấu chấm/gạch ngang; không dùng dấu _.\n' >&4
    done
  fi

  if [[ -n "${NEXTCLOUD_S3_OBJECT_PREFIX:-}" ]]; then
    object_prefix="${NEXTCLOUD_S3_OBJECT_PREFIX}"
    printf 'Object prefix: %s (từ biến môi trường)\n' "$object_prefix" >&4
  else
    ask_value "Object prefix (giữ mặc định cho bucket mới)" "urn:oid:"
    object_prefix="$PROMPT_VALUE"
  fi
  if [[ -z "$object_prefix" || "$object_prefix" == /* || "$object_prefix" == *".."* ||
    ! "$object_prefix" =~ ^[A-Za-z0-9._-][A-Za-z0-9._:/-]*$ ]]; then
    if [[ -n "${NEXTCLOUD_S3_OBJECT_PREFIX:-}" ]]; then
      printf 'NEXTCLOUD_S3_OBJECT_PREFIX không hợp lệ; dùng lại giá trị mặc định hoặc nhập lại.\n' >&4
      unset NEXTCLOUD_S3_OBJECT_PREFIX
    fi
    object_prefix="urn:oid:"
  fi
  [[ -n "$object_prefix" ]] || object_prefix="urn:oid:"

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
    if [[ -n "${NEXTCLOUD_S3_PATH_STYLE:-}" ]] &&
      normalize_bool "$NEXTCLOUD_S3_PATH_STYLE"; then
      default_path="$BOOL_VALUE"
      path_style="$default_path"
      printf 'Path-style (Addressing model): %s (từ biến môi trường)\n' "$path_style" >&4
    else
      if [[ -n "${NEXTCLOUD_S3_PATH_STYLE:-}" ]]; then
        printf 'NEXTCLOUD_S3_PATH_STYLE không hợp lệ; vui lòng nhập lại.\n' >&4
        unset NEXTCLOUD_S3_PATH_STYLE
      fi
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
  if [[ -n "${NEXTCLOUD_S3_SIGNATURE:-}" ]] &&
    normalize_signature "$NEXTCLOUD_S3_SIGNATURE"; then
    S3_SIGNATURE="$default_signature"
    printf 'Signature version: %s (từ biến môi trường)\n' "$S3_SIGNATURE" >&4
  else
    if [[ -n "${NEXTCLOUD_S3_SIGNATURE:-}" ]]; then
      printf 'NEXTCLOUD_S3_SIGNATURE không hợp lệ; vui lòng nhập lại.\n' >&4
      unset NEXTCLOUD_S3_SIGNATURE
    fi
    ask_signature "$default_signature"
    S3_SIGNATURE="$PROMPT_VALUE"
  fi
  if [[ "$S3_SIGNATURE" == "v2" ]]; then
    printf 'Lưu ý: v2 là legacy. Chỉ chọn v2 nếu provider hoặc S3 Browser đang dùng v2; nếu không rõ, chọn v4.\n' >&4
  fi

  # 5. Tự tạo bucket.
  if normalize_bool "${NEXTCLOUD_S3_AUTOCREATE:-true}"; then
    default_autocreate="$BOOL_VALUE"
  else
    default_autocreate="true"
  fi
  if [[ -n "${NEXTCLOUD_S3_AUTOCREATE:-}" ]] &&
    normalize_bool "$NEXTCLOUD_S3_AUTOCREATE"; then
    autocreate="$default_autocreate"
    printf 'Tự tạo bucket: %s (từ biến môi trường)\n' "$autocreate" >&4
  else
    if [[ -n "${NEXTCLOUD_S3_AUTOCREATE:-}" ]]; then
      printf 'NEXTCLOUD_S3_AUTOCREATE không hợp lệ; vui lòng nhập lại.\n' >&4
      unset NEXTCLOUD_S3_AUTOCREATE
    fi
    ask_yes_no "Tự tạo bucket nếu chưa có" "$default_autocreate"
    autocreate="$PROMPT_VALUE"
  fi

  S3_BUCKET="$bucket"
  S3_KEY="$access"
  S3_SECRET="$secret"
  S3_HOSTNAME="$hostname"
  S3_REGION="$region"
  S3_PORT="$port"
  S3_USE_SSL="$ssl"
  S3_PATH_STYLE="$path_style"
  S3_AUTOCREATE="$autocreate"
  S3_OBJECT_PREFIX="$object_prefix"
}

# Kiểm tra các giá trị S3 đã có trong biến toàn cục.
validate_s3_values() {
  if ((S3_ENV_READY)) && ! validate_bucket_name "$S3_BUCKET"; then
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
  if [[ -z "$S3_OBJECT_PREFIX" || "$S3_OBJECT_PREFIX" == /* || "$S3_OBJECT_PREFIX" == *".."* ||
    ! "$S3_OBJECT_PREFIX" =~ ^[A-Za-z0-9._-][A-Za-z0-9._:/-]*$ ]]; then
    S3_VALIDATION_ERROR="Object prefix không hợp lệ: $S3_OBJECT_PREFIX."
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
  if ((S3_ENV_READY)) && [[ -z "$S3_HOSTNAME" && -z "$S3_REGION" ]]; then
    log "WARN" "Không có hostname/region S3; backend dùng region mặc định eu-west-1."
  fi

  case "$S3_USE_SSL" in
    true | false) ;;
    *) S3_VALIDATION_ERROR="S3_USE_SSL không hợp lệ: $S3_USE_SSL."; return 1 ;;
  esac
  case "$S3_PATH_STYLE" in
    true | false) ;;
    *) S3_VALIDATION_ERROR="S3_PATH_STYLE không hợp lệ: $S3_PATH_STYLE."; return 1 ;;
  esac
  case "$S3_AUTOCREATE" in
    true | false) ;;
    *) S3_VALIDATION_ERROR="S3_AUTOCREATE không hợp lệ: $S3_AUTOCREATE."; return 1 ;;
  esac
  case "$S3_SIGNATURE" in
    v4 | v2) ;;
    *) S3_VALIDATION_ERROR="S3_SIGNATURE không hợp lệ: $S3_SIGNATURE."; return 1 ;;
  esac
  S3_VALIDATION_ERROR=""
  return 0
}

# Đọc biến môi trường S3; đặt placeholder nếu chưa cấu hình.
load_s3_config() {
  local bucket="${NEXTCLOUD_S3_BUCKET:-}"
  local access="${NEXTCLOUD_S3_ACCESS_KEY:-}"
  local secret="${NEXTCLOUD_S3_SECRET_KEY:-}"
  S3_OBJECT_PREFIX="${NEXTCLOUD_S3_OBJECT_PREFIX:-urn:oid:}"
  S3_ENV_PARTIAL=0
  S3_CONFIG_INVALID=0

  if [[ -z "$bucket" && -z "$access" && -z "$secret" ]]; then
    S3_ENV_READY=0
    S3_MODE="pending"
    S3_BUCKET="CHANGE_ME_BUCKET"
    S3_KEY="CHANGE_ME_ACCESS_KEY"
    S3_SECRET="CHANGE_ME_SECRET_KEY"
    S3_HOSTNAME=""
    S3_REGION="CHANGE_ME_REGION"
    S3_PORT=""
    S3_USE_SSL="true"
    S3_PATH_STYLE="false"
    S3_AUTOCREATE="true"
    S3_SIGNATURE="v4"
  elif [[ -n "$bucket" && -n "$access" && -n "$secret" ]]; then
    S3_ENV_READY=1
    S3_MODE="installed"
    S3_BUCKET="$bucket"
    S3_KEY="$access"
    S3_SECRET="$secret"
    S3_HOSTNAME="${NEXTCLOUD_S3_HOSTNAME:-}"
    S3_REGION="${NEXTCLOUD_S3_REGION:-}"
    S3_PORT="${NEXTCLOUD_S3_PORT:-}"
    if normalize_bool "${NEXTCLOUD_S3_USE_SSL:-true}"; then
      S3_USE_SSL="$BOOL_VALUE"
    else
      S3_CONFIG_INVALID=1
      S3_USE_SSL="true"
    fi
    if normalize_bool "${NEXTCLOUD_S3_PATH_STYLE:-false}"; then
      S3_PATH_STYLE="$BOOL_VALUE"
    else
      S3_CONFIG_INVALID=1
      S3_PATH_STYLE="false"
    fi
    if normalize_bool "${NEXTCLOUD_S3_AUTOCREATE:-true}"; then
      S3_AUTOCREATE="$BOOL_VALUE"
    else
      S3_CONFIG_INVALID=1
      S3_AUTOCREATE="true"
    fi
    if normalize_signature "${NEXTCLOUD_S3_SIGNATURE:-v4}"; then
      S3_SIGNATURE="$SIGNATURE_VALUE"
    else
      S3_CONFIG_INVALID=1
      S3_SIGNATURE="v4"
    fi
  else
    S3_ENV_READY=0
    S3_ENV_PARTIAL=1
    S3_MODE="pending"
    S3_BUCKET="CHANGE_ME_BUCKET"
    S3_KEY="CHANGE_ME_ACCESS_KEY"
    S3_SECRET="CHANGE_ME_SECRET_KEY"
    S3_HOSTNAME=""
    S3_REGION="CHANGE_ME_REGION"
    S3_PORT=""
    S3_USE_SSL="true"
    S3_PATH_STYLE="false"
    S3_AUTOCREATE="true"
    S3_SIGNATURE="v4"
  fi

  if ! validate_s3_values; then
    S3_CONFIG_INVALID=1
  fi
  if ((S3_CONFIG_INVALID)); then
    S3_ENV_READY=0
    S3_ENV_PARTIAL=0
    S3_MODE="pending"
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
    "      'secret' => '$(php_escape "$S3_SECRET")'," \
    "      'objectPrefix' => '$(php_escape "$S3_OBJECT_PREFIX")',"

  if [[ -n "$S3_HOSTNAME" ]]; then
    printf "      'hostname' => '%s',\n" "$(php_escape "$S3_HOSTNAME")"
  fi
  if [[ -n "$S3_REGION" ]]; then
    printf "      'region' => '%s',\n" "$(php_escape "$S3_REGION")"
  fi
  if [[ -n "$S3_PORT" ]]; then
    printf "      'port' => %s,\n" "$S3_PORT"
  fi
  if [[ "$S3_SIGNATURE" == "v2" ]]; then
    printf "      'legacy_auth' => true,\n"
  fi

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
  S3_CONFIG_BACKUP="$backup"
  CONFIG_MODIFIED_BY_SCRIPT=1
  log "INFO" "Đã sao lưu config.php: $backup"
}

# Hỏi lại toàn bộ cấu hình cho đến khi hợp lệ về mặt cú pháp rồi ghi vào config.
# File descriptor 3/4 phải được mở bởi caller.
prompt_and_write_s3() {
  while :; do
    prompt_s3_config
    S3_ENV_READY=1
    if validate_s3_values; then
      log "INFO" "Đã nhập cấu hình S3 cho bucket: $S3_BUCKET."
      write_objectstore "$(build_objectstore_block)"
      S3_MODE="installed"
      return 0
    fi
    printf '%s Vui lòng nhập lại cấu hình.\n' "$S3_VALIDATION_ERROR" >&4
  done
}

# Khôi phục config trước objectstore để có thể nhập lại S3 sau khi test thất bại.
restore_config_for_retry() {
  local backup="$S3_CONFIG_BACKUP"
  if [[ -n "$backup" ]] && as_root test -f "$backup"; then
    as_root cp -p "$backup" "$CONFIG_PHP" || return 1
    as_root rm -f "$backup" >/dev/null 2>&1 || true
  elif ((INITIAL_CONFIG_EXISTS)) && [[ -f "$INITIAL_CONFIG_BACKUP" ]]; then
    as_root cp -p "$INITIAL_CONFIG_BACKUP" "$CONFIG_PHP" || return 1
  else
    return 1
  fi
  S3_CONFIG_BACKUP=""
  CONFIG_MODIFIED_BY_SCRIPT=0
  return 0
}

# Bỏ cấu hình S3 từ biến môi trường để lần nhập lại không lặp lại giá trị sai.
clear_s3_environment_for_retry() {
  unset NEXTCLOUD_S3_BUCKET NEXTCLOUD_S3_ACCESS_KEY NEXTCLOUD_S3_SECRET_KEY
  unset NEXTCLOUD_S3_HOSTNAME NEXTCLOUD_S3_REGION NEXTCLOUD_S3_PORT
  unset NEXTCLOUD_S3_USE_SSL NEXTCLOUD_S3_PATH_STYLE
  unset NEXTCLOUD_S3_OBJECT_PREFIX NEXTCLOUD_S3_SIGNATURE NEXTCLOUD_S3_AUTOCREATE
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

# Kiểm tra objectstore đang bật chữ ký v2 (legacy_auth).
objectstore_uses_v2_signature() {
  as_root grep -Eq "'legacy_auth'[[:space:]]*=>[[:space:]]*true" "$CONFIG_PHP"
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
      if objectstore_uses_v2_signature; then
        log "WARN" "config.php đang dùng chữ ký S3 v2 (legacy_auth). Nếu provider hỗ trợ v4, sửa thành false hoặc xoá dòng legacy_auth."
      fi
    fi
  else
    if ((S3_ENV_READY)); then
      write_objectstore "$(build_objectstore_block)"
      S3_MODE="installed"
    elif open_prompt_fd; then
      log "INFO" "Chưa có đủ thông tin S3; hỏi cấu hình từng phần."
      prompt_and_write_s3
      close_prompt_fd
    elif ((S3_ENV_PARTIAL)); then
      die "Chỉ đặt một phần biến S3. Đặt đủ NEXTCLOUD_S3_BUCKET/ACCESS_KEY/SECRET_KEY hoặc chạy trong terminal để nhập từng phần."
    elif ((S3_CONFIG_INVALID)); then
      die "Cấu hình S3 từ biến môi trường không hợp lệ: ${S3_VALIDATION_ERROR:-hãy kiểm tra lại các giá trị S3}."
    else
      write_objectstore "$(build_objectstore_block)"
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
      printf 'Nextcloud  : %s\n' "$(nextcloud_url "${SERVER_IP:-localhost}")"
      printf 'HTTP port  : %s\n' "${NC_HTTP_PORT:-80}"
      printf 'Storage    : S3 primary (objectstore)\n'
      printf 'Admin user : %s\n' "$ADMIN_USER"
      printf 'Admin pass : %s\n' "$ADMIN_PASS"
      printf 'S3 bucket  : %s\n' "$S3_BUCKET"
      printf 'Created    : %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    } >"$file"
  ) || die "Không ghi được file thông tin đăng nhập: $file."
  CRED_FILE="$file"
}

# Kiểm tra kết nối S3 thật bằng AWS SDK trong Nextcloud Snap.
test_s3_connection() {
  local script out reason loc prefix php_cmd
  local snap_common="${NEXTCLOUD_SNAP_COMMON:-/var/snap/nextcloud/common}"
  local snap_php="${NEXTCLOUD_SNAP_PHP:-/snap/nextcloud/current/bin/run-php}"
  local -a runner_cmd

  if ! script="$(as_root mktemp "$snap_common/nextcloud-s3-test.XXXXXX.php")"; then
    die "Không tạo được file test S3 trong $snap_common."
  fi
  as_root chmod 644 "$script" ||
    {
      as_root rm -f "$script"
      die "Không đặt được quyền cho file test S3."
    }
  if ! as_root tee "$script" >/dev/null <<'PHP'
<?php
$configFile = getenv('NC_CONFIG_PHP');
$params = [];
if ($configFile && is_file($configFile)) {
    include $configFile;
    if (isset($CONFIG['objectstore']['arguments']) && is_array($CONFIG['objectstore']['arguments'])) {
        $params = $CONFIG['objectstore']['arguments'];
    }
}

$bucket = $params['bucket'] ?? getenv('NC_S3_BUCKET');
$key = $params['key'] ?? getenv('NC_S3_KEY');
$secret = $params['secret'] ?? getenv('NC_S3_SECRET');
$hostname = $params['hostname'] ?? getenv('NC_S3_HOSTNAME');
$region = $params['region'] ?? getenv('NC_S3_REGION');
$port = $params['port'] ?? getenv('NC_S3_PORT');
$autocreate = array_key_exists('autocreate', $params)
    ? (bool)$params['autocreate']
    : filter_var(getenv('NC_S3_AUTOCREATE') ?: 'true', FILTER_VALIDATE_BOOLEAN);
$objectPrefix = $params['objectPrefix'] ?? getenv('NC_S3_OBJECT_PREFIX');
$objectPrefix = $objectPrefix ?: 'urn:oid:';
$useSsl = array_key_exists('use_ssl', $params)
    ? (bool)$params['use_ssl']
    : filter_var(getenv('NC_S3_USE_SSL') ?: 'true', FILTER_VALIDATE_BOOLEAN);
$pathStyle = array_key_exists('use_path_style', $params)
    ? (bool)$params['use_path_style']
    : filter_var(getenv('NC_S3_PATH_STYLE') ?: 'false', FILTER_VALIDATE_BOOLEAN);
$legacyAuth = !empty($params['legacy_auth']) || getenv('NC_S3_SIGNATURE') === 'v2';

if (!$bucket || !$key || !$secret) {
    fwrite(STDERR, "Thiếu bucket/key/secret trong config.php.\n");
    exit(2);
}

$regionProvided = trim((string)$region) !== '';
$region = $region ?: 'eu-west-1';
$scheme = $useSsl ? 'https' : 'http';
$port = $port ?: ($useSsl ? 443 : 80);
$endpoint = $hostname
    ? sprintf('%s://%s:%d', $scheme, $hostname, (int)$port)
    : sprintf('%s://s3.%s.amazonaws.com', $scheme, $region);

require '/snap/nextcloud/current/htdocs/3rdparty/autoload.php';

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
            // Ceph RGW có thể trả XML bọc ngoài; chuẩn hoá về tên region.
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
            'Prefix' => $objectPrefix,
        ]);
        if ((int)$listed->get('KeyCount') > 0 || !empty($listed->get('Contents'))) {
            echo "PREFIX_NOT_EMPTY:" . $objectPrefix . "\n";
            exit(4);
        }
    } catch (\Throwable $e) {
        // Không có quyền ListBucket: bỏ qua kiểm tra prefix, vẫn test ghi/xoá bên dưới.
    }

    $testKey = $objectPrefix . '.nextcloud-install-test-' . bin2hex(random_bytes(8));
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
    as_root rm -f "$script"
    die "Không ghi được file test S3."
  fi

  if [[ -n "${NEXTCLOUD_PHP_RUNNER:-}" ]]; then
    runner_cmd=(as_root env NC_CONFIG_PHP="$CONFIG_PHP" "$NEXTCLOUD_PHP_RUNNER" "$script")
  else
    if ! command -v snap >/dev/null 2>&1; then
      as_root rm -f "$script"
      log "WARN" "Không có snap; bỏ qua test kết nối S3."
      return 0
    fi
    if ! as_root test -x "$snap_php"; then
      as_root rm -f "$script"
      log "WARN" "Không tìm thấy $snap_php; bỏ qua test kết nối S3."
      return 0
    fi
    php_cmd="NC_CONFIG_PHP=$(printf '%q' "$CONFIG_PHP") $(printf '%q' "$snap_php") $(printf '%q' "$script")"
    runner_cmd=(as_root snap run --shell nextcloud.occ -c "$php_cmd")
  fi

  log "INFO" "Đang kiểm tra kết nối và quyền ghi S3 bằng AWS SDK..."
  if out="$("${runner_cmd[@]}" 2>&1)"; then
    as_root rm -f "$script"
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

  as_root rm -f "$script"
  case "$out" in
    *PREFIX_NOT_EMPTY:*)
      prefix="${out#*PREFIX_NOT_EMPTY:}"
      prefix="${prefix%%$'\n'*}"
      LAST_ERROR="Prefix '$prefix' đã có object trong bucket. Primary Storage chỉ dùng bucket mới, hoàn toàn trống; hãy dùng bucket khác."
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

# Nếu test S3 thất bại trong phiên tương tác, khôi phục config và hỏi lại.
test_s3_with_retry() {
  while :; do
    LAST_ERROR=""
    if test_s3_connection; then
      return 0
    fi

    if (( ! CONFIG_MODIFIED_BY_SCRIPT )) || ! open_prompt_fd; then
      return 1
    fi

    printf '\nCấu hình S3 không kết nối được. Vui lòng nhập lại.\n' >&4
    if ! restore_config_for_retry; then
      close_prompt_fd
      return 1
    fi
    clear_s3_environment_for_retry
    if ! prompt_and_write_s3; then
      close_prompt_fd
      return 1
    fi
    close_prompt_fd
  done
}

# Tạo admin khi S3 vừa được ghi hoặc đã có cấu hình thật trong config.php.
create_admin() {
  local install_out install_reason

  case "$S3_MODE" in
    installed | configured) ;;
    *) return 0 ;;
  esac

  wait_for_occ
  [[ -n "$ADMIN_PASS" ]] || ADMIN_PASS="$(random_pass)"
  log "INFO" "Tạo tài khoản quản trị '$ADMIN_USER' với primary storage S3."
  if ! install_out="$(as_root nextcloud.manual-install "$ADMIN_USER" "$ADMIN_PASS" 2>&1)"; then
    install_reason="${install_out//$'\n'/ }"
    install_reason="${install_reason:0:1000}"
    [[ -n "$install_reason" ]] || install_reason="không có output từ manual-install."
    die "Không tạo được admin: $install_reason"
  fi

  if [[ -z "$SERVER_IP" ]]; then
    SERVER_IP="$(detect_ip)" || die "Không xác định được IP của máy chủ."
  fi
  add_trusted_domain "localhost"
  add_trusted_domain "$SERVER_IP"

  if [[ -z "$(as_root nextcloud.occ config:system:get overwrite.cli.url 2>/dev/null || true)" ]]; then
    as_root nextcloud.occ config:system:set overwrite.cli.url \
      --value="$(nextcloud_url "$SERVER_IP")" ||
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
    curl -fsS --max-time 10 "$(nextcloud_local_url)/status.php" >/dev/null ||
      log "WARN" "Chưa gọi được status.php; kiểm tra: snap services nextcloud."
  fi

  log "INFO" "Nextcloud $NC_VERSION sẵn sàng với S3 primary tại $(nextcloud_url "$SERVER_IP")"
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
AccessDenied|InvalidAccessKeyId|SignatureDoesNotMatch=>Sai access key/secret, thiếu quyền bucket hoặc sai kiểu chữ ký S3 (thử v2/v4).
PermanentRedirect|301 Moved Permanently|AuthorizationHeaderMalformed=>Sai region hoặc endpoint S3; kiểm tra Region/API endpoint.
RequestTimeTooSkewed|clock skew=>Đồng bộ giờ hệ thống bằng NTP rồi chạy lại.
Could not resolve host|Name or service not known|endpoint=>Kiểm tra hostname/endpoint S3 và DNS.
SSL|certificate|TLS=>Kiểm tra use_ssl, cổng và chứng chỉ của endpoint S3.
too early for operation|not yet seeded=>snapd chưa seed xong; chờ 1-2 phút rồi chạy lại.
address already in use|Could not bind|bind.*:(80|443)=>Cổng HTTP đang bị chiếm; dừng dịch vụ khác hoặc dùng NEXTCLOUD_HTTP_PORT/NEXTCLOUD_RANDOM_PORT=1.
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
    printf 'Địa chỉ    : %s\n' "$(nextcloud_url "$SERVER_IP")"
  else
    printf 'Địa chỉ    : chưa xác định\n'
  fi
  printf 'HTTP port  : %s\n' "${NC_HTTP_PORT:-80}"
  [[ -z "$FIREWALL_NOTE" ]] || printf 'Firewall   : %s\n' "$FIREWALL_NOTE"
  if ((code == 0)) && [[ "$S3_MODE" == installed || "$S3_MODE" == configured ]]; then
    printf 'Admin      : %s\n' "$ADMIN_USER"
    printf 'Mật khẩu   : %s\n' "$ADMIN_PASS"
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
      printf 'Lưu tại    : %s\n' "$CRED_FILE"
      printf '%s\n' '----------------------------------------------------'
      if [[ "$NC_HTTP_PORT" == "80" ]]; then
        printf 'HTTPS      : sudo nextcloud.enable-https lets-encrypt\n'
      else
        printf "HTTPS      : cần reverse proxy/domain; Let's Encrypt cần cổng 80/443 (đang dùng %s).\n" \
          "$NC_HTTP_PORT"
      fi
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
      printf '3. Mở %s\n' "$(nextcloud_url "${SERVER_IP:-<IP>}")"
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
  if ((code != 0)); then
    rollback_installation || true
  elif [[ -n "$STATE_DIR" && -d "$STATE_DIR" ]]; then
    rm -rf "$STATE_DIR"
  fi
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
  capture_initial_state
  run_step "Chuẩn bị snapd" snapd_ready
  run_step "Cài Nextcloud Snap" install_nextcloud
  run_step "Cấu hình cổng HTTP" configure_http_port
  run_step "Mở firewall HTTP" allow_http_firewall
  run_step "Cấu hình S3 Primary Storage" prepare_primary_storage

  if [[ "$S3_MODE" == installed || "$S3_MODE" == configured ]]; then
    run_step "Kiểm tra kết nối S3" test_s3_with_retry
    run_step "Tạo tài khoản admin" create_admin
    run_step "Xác minh Nextcloud" verify_nextcloud
  fi
}

main
