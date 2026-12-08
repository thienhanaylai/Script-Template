#!/usr/bin/env bash
#
# Trình gỡ Nextcloud Snap trên Ubuntu.
# Mặc định: gỡ snap, xóa dữ liệu và file thông tin đăng nhập.
#
#   curl -fsSL --proto '=https' --tlsv1.2 \
#     https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/Nextcloud-Linux-Installer/uninstall-nextcloud.sh | bash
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
KEEP_DATA="${NEXTCLOUD_UNINSTALL_KEEP_DATA:-0}"
KEEP_DATA_EXPLICIT=0
ASSUME_YES="${NEXTCLOUD_UNINSTALL_YES:-0}"
DRY_RUN="${NEXTCLOUD_UNINSTALL_DRY_RUN:-0}"
# Export database/config trước khi gỡ, bật mặc định để không mất metadata.
EXPORT_ENABLED="${NEXTCLOUD_UNINSTALL_EXPORT:-1}"
EXPORT_EXPLICIT=0
EXPORT_DEST="${NEXTCLOUD_UNINSTALL_EXPORT_DIR:-}"
EXPORT_NOTE=""
EXPORT_PATH=""
EXPORT_IN_PROGRESS=0
NC_STATUS_OUT=""
HTTP_PORT_OVERRIDE="${NEXTCLOUD_UNINSTALL_HTTP_PORT:-}"
# Cổng HTTP phát hiện từ Snap và kết quả xử lý firewall để in trong tổng kết.
NC_HTTP_PORT=""
FIREWALL_RULE_FOUND=0
FIREWALL_NOTE=""
# Chỉ đóng cổng khi Nextcloud Snap thực sự có mặt lúc bắt đầu, để không xoá
# rule của dịch vụ khác (ví dụ web server dùng cổng 80) trên máy không liên quan.
SNAP_PRESENT=0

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
    dir="/var/log/nextcloud-uninstaller"
  else
    dir="${XDG_STATE_HOME:-$HOME/.local/state}/nextcloud-uninstaller"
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
  - Gỡ Nextcloud Snap
  - XÓA dữ liệu tại /var/snap/nextcloud
  - Xóa file ~/nextcloud-credentials.txt
  - Đóng cổng HTTP của Nextcloud trên UFW nếu đã mở khi cài
  - Giữ nguyên snapd và các snap khác

Tùy chọn:
  --keep-data      Chỉ gỡ snap, giữ dữ liệu và file thông tin đăng nhập
  --no-export      Không export database/config trước khi gỡ
  --export-dir DIR Thư mục nhận bản export, phải ngoài /var/snap/nextcloud
                   (mặc định: ~/nextcloud-backup-<timestamp>)
  --yes, -y        Không hỏi xác nhận
  --dry-run        Chỉ hiện kế hoạch, không thay đổi hệ thống
  -h, --help       Hiện trợ giúp

Biến môi trường tương đương:
  NEXTCLOUD_UNINSTALL_KEEP_DATA=0|1
  NEXTCLOUD_UNINSTALL_EXPORT=0|1
  NEXTCLOUD_UNINSTALL_EXPORT_DIR=<thư mục>
  NEXTCLOUD_UNINSTALL_YES=0|1
  NEXTCLOUD_UNINSTALL_DRY_RUN=0|1
  NEXTCLOUD_UNINSTALL_HTTP_PORT=<cổng>   # ghi đè cổng cần đóng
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

# Snap Nextcloud còn được cài hay không (timeout để không treo nếu snapd bận).
snap_installed() {
  command -v snap >/dev/null 2>&1 &&
    timeout 30 snap list nextcloud >/dev/null 2>&1
}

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
  if command -v script >/dev/null 2>&1; then
    as_root script -q -e -c "snap $*" /dev/null </dev/null
  else
    as_root snap "$@"
  fi
}

# Đọc cổng HTTP của Nextcloud từ Snap trước khi gỡ (mặc định 80).
# Phải chạy trước remove_nextcloud vì sau khi gỡ sẽ không còn cấu hình để đọc.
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

  if command -v snap >/dev/null 2>&1; then
    port="$(snap get nextcloud ports.http 2>/dev/null || true)"
  fi
  if [[ "$port" =~ ^[0-9]+$ ]] && ((10#$port >= 1 && 10#$port <= 65535)); then
    NC_HTTP_PORT=$((10#$port))
    log "INFO" "Cổng HTTP của Nextcloud hiện tại: $NC_HTTP_PORT."
  else
    NC_HTTP_PORT=80
    log "INFO" "Không đọc được cổng HTTP từ Snap; dùng mặc định: $NC_HTTP_PORT."
  fi
}

# Kiểm tra UFW có rule ALLOW cho cổng TCP cụ thể hay chưa.
ufw_rule_exists() {
  local port="$1" out
  out="$(as_root ufw status numbered 2>/dev/null || true)"
  grep -Eq "(^|[^0-9])${port}/tcp([^0-9]|$)" <<<"$out" &&
    grep -Eq "${port}/tcp.*ALLOW" <<<"$out"
}

# Đóng cổng HTTP đã mở lúc cài. Chỉ xoá rule khớp đúng cổng, không tắt UFW,
# và không đụng tới SSH hoặc các rule khác.
close_http_firewall() {
  local out

  if ((SNAP_PRESENT == 0)); then
    FIREWALL_NOTE="không có Nextcloud Snap lúc bắt đầu; giữ nguyên UFW"
    log "INFO" "Không có Nextcloud Snap; không đóng cổng để tránh ảnh hưởng dịch vụ khác."
    return 0
  fi

  if ! command -v ufw >/dev/null 2>&1; then
    FIREWALL_NOTE="không có UFW; không cần đóng cổng"
    log "INFO" "Không tìm thấy UFW; bỏ qua bước đóng cổng $NC_HTTP_PORT."
    return 0
  fi

  [[ -n "$NC_HTTP_PORT" ]] || detect_http_port

  if ! ufw_rule_exists "$NC_HTTP_PORT"; then
    FIREWALL_NOTE="không thấy rule TCP/$NC_HTTP_PORT; giữ nguyên UFW"
    log "INFO" "UFW không có rule ALLOW cho TCP/$NC_HTTP_PORT; không cần đóng."
    return 0
  fi

  FIREWALL_RULE_FOUND=1

  if [[ "$DRY_RUN" -eq 1 ]]; then
    FIREWALL_NOTE="sẽ đóng TCP/$NC_HTTP_PORT trên UFW"
    log "INFO" "[dry-run] Sẽ chạy: ufw delete allow $NC_HTTP_PORT/tcp"
    return 0
  fi

  log "INFO" "Đóng cổng TCP/$NC_HTTP_PORT trên UFW."
  if out="$(as_root ufw delete allow "$NC_HTTP_PORT/tcp" 2>&1)"; then
    FIREWALL_NOTE="đã đóng TCP/$NC_HTTP_PORT trên UFW"
    log "INFO" "Đã xoá rule ALLOW TCP/$NC_HTTP_PORT."
  else
    FIREWALL_NOTE="CHƯA đóng được; chạy: sudo ufw delete allow $NC_HTTP_PORT/tcp"
    log "WARN" "Không xoá được rule TCP/$NC_HTTP_PORT: $out"
    log "WARN" "Đóng thủ công: sudo ufw delete allow $NC_HTTP_PORT/tcp"
  fi
}

# Xác minh rule firewall đã được xoá sau khi đóng cổng.
verify_firewall() {
  [[ "$DRY_RUN" -eq 1 ]] && return 0
  ((FIREWALL_RULE_FOUND)) || return 0
  command -v ufw >/dev/null 2>&1 || return 0

  if ufw_rule_exists "$NC_HTTP_PORT"; then
    log "WARN" "Rule TCP/$NC_HTTP_PORT vẫn còn trong UFW; đóng thủ công: sudo ufw delete allow $NC_HTTP_PORT/tcp"
  else
    log "INFO" "Đã xác minh: UFW không còn rule ALLOW TCP/$NC_HTTP_PORT."
  fi
}

# Kiểm tra Nextcloud đã được cấu hình (installed: true) hay chưa.
# Trả 0 nếu đã cài, 1 nếu chưa cài, 2 nếu không đọc được trạng thái.
nextcloud_is_installed() {
  local out rc=0
  out="$(as_root timeout 60 nextcloud.occ status 2>&1)" || rc=$?
  NC_STATUS_OUT="$out"
  if ((rc == 124)); then
    die "nextcloud.occ status không phản hồi sau 60 giây (MySQL/Redis có thể đang treo). Kiểm tra: sudo snap services nextcloud; sudo snap logs nextcloud -n 50"
  fi
  if ((rc != 0)); then
    return 2
  fi
  grep -q 'installed: true' <<<"$out"
}

# Từ chối đích export nằm trong /var/snap/nextcloud vì purge sẽ xoá.
validate_export_dest() {
  case "$1" in
    /var/snap/nextcloud | /var/snap/nextcloud/*)
      die "Thư mục export phải nằm ngoài /var/snap/nextcloud (purge sẽ xoá). Chọn --export-dir khác, ví dụ /root hoặc /mnt/backup."
      ;;
  esac
}

# Export database + config trước khi gỡ để có thể khôi phục trên VM khác.
# Mặc định bật; tắt bằng --no-export.
export_before_uninstall() {
  local newest base dest

  if ((EXPORT_ENABLED == 0)); then
    EXPORT_NOTE="đã tắt bằng --no-export"
    log "INFO" "Bỏ qua export database/config."
    return 0
  fi

  if [[ -n "$EXPORT_DEST" ]]; then
    validate_export_dest "$EXPORT_DEST"
  fi

  log "INFO" "Đang kiểm tra trạng thái Nextcloud trước khi export..."
  local status_rc=0
  if ! snap_installed; then
    status_rc=1
  else
    nextcloud_is_installed || status_rc=$?
  fi
  if ((status_rc == 2)); then
    die "Không đọc được trạng thái Nextcloud: ${NC_STATUS_OUT:-không có output}. Kiểm tra MySQL/Redis hoặc dùng --no-export nếu chấp nhận bỏ qua export."
  fi
  if ((status_rc != 0)); then
    EXPORT_NOTE="chưa cài/cấu hình; bỏ qua"
    log "INFO" "Nextcloud chưa cài hoặc chưa cấu hình; bỏ qua export."
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    EXPORT_NOTE="sẽ export nextcloud.export"
    log "INFO" "[dry-run] Sẽ chạy: nextcloud.export"
    log "INFO" "[dry-run] Sẽ copy bản export ra ngoài /var/snap/nextcloud."
    return 0
  fi

  log "INFO" "Đang export database + config: nextcloud.export..."
  log "INFO" "Bước này có thể lâu nếu data local lớn; log vẫn ghi song song."
  EXPORT_IN_PROGRESS=1
  if ! as_root nextcloud.export; then
    EXPORT_IN_PROGRESS=0
    die "Export thất bại; chưa gỡ gì. Dùng --no-export nếu muốn bỏ qua export."
  fi
  EXPORT_IN_PROGRESS=0

  newest="$(as_root find /var/snap/nextcloud/common/backups \
    -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' 2>/dev/null |
    sort -n | tail -n 1 | cut -d' ' -f2-)" || true

  if [[ -z "$newest" ]]; then
    die "Không tìm thấy thư mục export sau khi chạy nextcloud.export."
  fi

  base="$(basename "$newest")"
  dest="${EXPORT_DEST:-$HOME/nextcloud-backup-$base}"
  validate_export_dest "$dest"

  as_root mkdir -p "$(dirname "$dest")" ||
    die "Không tạo được thư mục đích cho bản export: $(dirname "$dest")."
  if [[ -e "$dest" ]]; then
    die "Đích export đã tồn tại: $dest. Chọn --export-dir khác."
  fi
  as_root cp -a "$newest" "$dest" ||
    die "Không copy được bản export ra $dest."

  # Trả quyền cho user đang chạy script nếu không phải root.
  if [[ "$EUID" -ne 0 ]]; then
    as_root chown -R "$(id -u):$(id -g)" "$dest" 2>/dev/null || true
  fi

  EXPORT_PATH="$dest"
  EXPORT_NOTE="đã export vào $dest"
  log "INFO" "Đã export database/config: $dest"
}

# ===== 5. Xác nhận và kế hoạch =====
# Menu chọn cách gỡ khi chạy tương tác: có/không export, giữ/xóa dữ liệu.
prompt_uninstall_choice() {
  local choice default_choice=1

  ((KEEP_DATA)) && default_choice=2
  ((EXPORT_ENABLED == 0)) && default_choice=3

  while :; do
    printf '\nChọn cách gỡ:\n' >&3
    printf '  1) Export database/config, gỡ snap, XÓA dữ liệu (mặc định)\n' >&3
    printf '  2) Export database/config, gỡ snap, GIỮ dữ liệu\n' >&3
    printf '  3) Không export, gỡ snap, XÓA dữ liệu\n' >&3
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
  local answer="" data_message="XÓA VĨNH VIỄN dữ liệu /var/snap/nextcloud"

  if ! snap_installed; then
    log "INFO" "Không tìm thấy Nextcloud Snap; không có gì để gỡ."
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
    data_message="giữ dữ liệu /var/snap/nextcloud"
  fi

  log "INFO" "Đang chờ xác nhận: nhập UNINSTALL để gỡ."
  printf '\nCẢNH BÁO: thao tác sẽ gỡ Nextcloud Snap và %s.\n' "$data_message" >&3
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
  local data_action="xóa dữ liệu /var/snap/nextcloud"
  local cred_action="xóa ~/nextcloud-credentials.txt"

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    data_action="giữ dữ liệu /var/snap/nextcloud"
    cred_action="giữ ~/nextcloud-credentials.txt"
  fi

  log "INFO" "Kế hoạch: gỡ snap nextcloud; $data_action; $cred_action; đóng cổng TCP/${NC_HTTP_PORT:-?} trên UFW nếu có rule."
  [[ -z "$EXPORT_NOTE" ]] || log "INFO" "Export database/config: $EXPORT_NOTE."
  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Không thực hiện thay đổi nào."
  fi
}

# ===== 6. Gỡ Nextcloud =====
# Gỡ snap; --purge xóa dữ liệu, không có --purge thì giữ dữ liệu.
remove_nextcloud() {
  local args=(remove nextcloud)

  if ! snap_installed; then
    log "INFO" "Nextcloud Snap không còn; bỏ qua bước gỡ."
    return 0
  fi

  if [[ "$KEEP_DATA" -eq 0 ]]; then
    args+=(--purge)
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ chạy: snap ${args[*]}"
    return 0
  fi

  log "INFO" "Đang gỡ Nextcloud Snap; tiến độ hiển thị bên dưới."
  snap_run "${args[@]}"
}

# Xóa file thông tin đăng nhập do installer tạo (trừ khi --keep-data).
remove_credentials() {
  local file="$HOME/nextcloud-credentials.txt"

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    log "INFO" "Giữ file thông tin đăng nhập: $file"
    return 0
  fi

  if [[ ! -f "$file" ]]; then
    log "INFO" "Không thấy file thông tin đăng nhập: $file"
    return 0
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ xóa: $file"
    return 0
  fi

  rm -f -- "$file" || die "Không xóa được file: $file"
  log "INFO" "Đã xóa file thông tin đăng nhập: $file"
}

# ===== 7. Xác minh và đo thời gian =====
# Kiểm tra snap đã gỡ và dữ liệu đúng như lựa chọn.
verify_uninstall() {
  [[ "$DRY_RUN" -eq 1 ]] && return 0

  if snap_installed; then
    die "Nextcloud Snap vẫn còn sau khi gỡ."
  fi

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    log "INFO" "Dữ liệu được giữ tại /var/snap/nextcloud."
  elif [[ -d /var/snap/nextcloud ]]; then
    log "WARN" "Thư mục /var/snap/nextcloud vẫn còn (có thể do snapshot của snapd)."
  else
    log "INFO" "Đã xóa dữ liệu /var/snap/nextcloud."
  fi

  log "INFO" "Không còn Nextcloud Snap trên hệ thống."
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

# ===== 8. Chẩn đoán lỗi và báo cáo =====
# Kiểm tra file log có chứa một mẫu lỗi hay không.
log_contains() {
  [[ -r "$LOG_FILE" ]] && LC_ALL=C grep -Eiq -- "$1" "$LOG_FILE"
}

# In gợi ý khắc phục dựa trên các mẫu lỗi phổ biến của snapd.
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
has changes in progress|change.*in progress|snap changes=>Snap đang có thay đổi khác; xem sudo snap changes và chờ hoàn tất.
cannot remove.*in use|is in use|busy=>Nextcloud đang chạy; thử sudo snap stop nextcloud rồi chạy lại.
Permission denied|not root|requires root=>Cần chạy bằng root hoặc user có sudo.
snapd.*(not running|inactive)|Failed to connect to bus=>Khởi động lại snapd: sudo systemctl enable --now snapd.socket.
No space left on device|ENOSPC=>Giải phóng dung lượng trên /var rồi chạy lại.
không phản hồi sau 60 giây|timed out|timeout=>Nextcloud/MySQL có thể đang treo; xem sudo snap services nextcloud và sudo snap logs nextcloud -n 50.
HINTS
  ((found)) || printf 'Gợi ý      : Xem 100 dòng log cuối để xác định nguyên nhân.\n'
}

# In báo cáo cuối: trạng thái, snap, dữ liệu và thời gian.
print_summary() {
  local code="$1" status snap_state data_state item last_entry
  if ((code == 0)); then status="THÀNH CÔNG"; else status="THẤT BẠI (exit=$code)"; fi

  if [[ "$DRY_RUN" -eq 1 && "$code" -eq 0 ]]; then
    status="MÔ PHỎNG THÀNH CÔNG (chưa thay đổi hệ thống)"
  fi

  if snap_installed; then
    snap_state="vẫn còn"
  else
    snap_state="đã gỡ/không có"
  fi

  if [[ "$DRY_RUN" -eq 1 ]]; then
    if [[ "$KEEP_DATA" -eq 1 ]]; then
      data_state="sẽ giữ tại /var/snap/nextcloud"
    else
      data_state="sẽ xóa /var/snap/nextcloud"
    fi
  elif [[ -d /var/snap/nextcloud ]]; then
    data_state="còn tại /var/snap/nextcloud"
  else
    data_state="đã xóa"
  fi

  printf '\n%s\n' '=============== KẾT QUẢ GỠ CÀI ĐẶT ==============='
  printf 'Trạng thái : %s\n' "$status"
  printf 'Hệ điều hành: %s\n' "$(os_name)"
  printf 'Nextcloud  : %s (snap)\n' "$snap_state"
  printf 'Dữ liệu    : %s\n' "$data_state"
  if [[ -n "$EXPORT_NOTE" ]]; then
    printf 'Export DB  : %s\n' "$EXPORT_NOTE"
  fi
  if [[ -n "$NC_HTTP_PORT" ]]; then
    printf 'Cổng HTTP  : %s\n' "$NC_HTTP_PORT"
    [[ -z "$FIREWALL_NOTE" ]] || printf 'Firewall   : %s\n' "$FIREWALL_NOTE"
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
  printf '%s\n' '===================================================='
}

# ===== 9. Trap và luồng chính =====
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
  if ((code != 0)) && ((EXPORT_IN_PROGRESS)) && snap_installed; then
    log "WARN" "Export bị gián đoạn. Kiểm tra maintenance mode: sudo nextcloud.occ maintenance:mode"
    log "WARN" "Nếu đang bật, tắt bằng: sudo nextcloud.occ maintenance:mode --off"
    log "WARN" "Bản export dở có thể còn trong /var/snap/nextcloud/common/backups."
  fi
  print_summary "$code"
  exit "$code"
}

# Luồng chính: xác nhận → kế hoạch → gỡ snap → dọn credentials → xác minh.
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

  log "INFO" "Gỡ Nextcloud Snap trên $(os_name) ($(uname -m))"
  log "INFO" "Log: $LOG_FILE"
  [[ "$(uname -s)" == Linux ]] || die "Script chỉ hỗ trợ Linux."
  if [[ "$EUID" -ne 0 ]] && ! command -v sudo >/dev/null 2>&1; then
    die "Cần chạy bằng root hoặc có sudo."
  fi
  [[ "$EUID" -ne 0 ]] || log "WARN" "Đang chạy bằng root; dữ liệu của root sẽ được xử lý."

  run_step "Xác nhận phạm vi gỡ cài đặt" confirm_uninstall
  if snap_installed; then SNAP_PRESENT=1; fi
  if ((SNAP_PRESENT)) || [[ -n "$HTTP_PORT_OVERRIDE" ]]; then
    run_step "Đọc cổng HTTP hiện tại" detect_http_port
  else
    log "INFO" "Không có Snap và không có NEXTCLOUD_UNINSTALL_HTTP_PORT; bỏ qua kiểm tra cổng."
  fi
  run_step "Export database trước khi gỡ" export_before_uninstall
  run_step "Hiển thị kế hoạch" show_plan

  if [[ "$DRY_RUN" -eq 0 ]]; then
    run_step "Gỡ Nextcloud Snap" remove_nextcloud
    run_step "Dọn thông tin đăng nhập" remove_credentials
  fi
  run_step "Đóng cổng HTTP trên firewall" close_http_firewall
  if [[ "$DRY_RUN" -eq 0 ]]; then
    run_step "Kiểm tra kết quả" verify_uninstall
    run_step "Kiểm tra firewall" verify_firewall
  fi
}

main "$@"
