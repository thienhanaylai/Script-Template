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
KEEP_DATA="${NEXTCLOUD_UNINSTALL_KEEP_DATA:-0}"
ASSUME_YES="${NEXTCLOUD_UNINSTALL_YES:-0}"
DRY_RUN="${NEXTCLOUD_UNINSTALL_DRY_RUN:-0}"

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
  - Gỡ Nextcloud Snap
  - XÓA dữ liệu tại /var/snap/nextcloud
  - Xóa file ~/nextcloud-credentials.txt
  - Giữ nguyên snapd và các snap khác

Tùy chọn:
  --keep-data    Chỉ gỡ snap, giữ dữ liệu và file thông tin đăng nhập
  --yes, -y      Không hỏi xác nhận
  --dry-run      Chỉ hiện kế hoạch, không thay đổi hệ thống
  -h, --help     Hiện trợ giúp

Biến môi trường tương đương:
  NEXTCLOUD_UNINSTALL_KEEP_DATA=0|1
  NEXTCLOUD_UNINSTALL_YES=0|1
  NEXTCLOUD_UNINSTALL_DRY_RUN=0|1
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --keep-data)
        KEEP_DATA=1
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

# Snap Nextcloud còn được cài hay không.
snap_installed() {
  command -v snap >/dev/null 2>&1 && snap list nextcloud >/dev/null 2>&1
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

# ===== 5. Xác nhận và kế hoạch =====
# Hỏi xác nhận bằng cách nhập UNINSTALL, trừ khi --yes/--dry-run.
confirm_uninstall() {
  local answer="" data_message="XÓA VĨNH VIỄN dữ liệu /var/snap/nextcloud"

  if ! snap_installed; then
    log "INFO" "Không tìm thấy Nextcloud Snap; không có gì để gỡ."
    return 0
  fi

  [[ "$DRY_RUN" -eq 1 || "$ASSUME_YES" -eq 1 ]] && return 0

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    data_message="giữ dữ liệu /var/snap/nextcloud"
  fi

  if ! exec 3<>/dev/tty; then
    die "Không có terminal để xác nhận. Dùng --yes trong CI/headless."
  fi

  log "INFO" "Đang chờ xác nhận: nhập UNINSTALL để gỡ."
  printf '\nCẢNH BÁO: thao tác sẽ gỡ Nextcloud Snap và %s.\n' "$data_message" >&3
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

  if ! snap_installed; then
    log "INFO" "Không có Nextcloud Snap; kế hoạch không có thay đổi."
    return 0
  fi

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    data_action="giữ dữ liệu /var/snap/nextcloud"
    cred_action="giữ ~/nextcloud-credentials.txt"
  fi

  log "INFO" "Kế hoạch: gỡ snap nextcloud; $data_action; $cred_action."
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
    [[ -n "$LAST_ERROR" ]] || LAST_ERROR="Bước thất bại: $name"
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

  log "INFO" "Gỡ Nextcloud Snap trên $(os_name) ($(uname -m))"
  log "INFO" "Log: $LOG_FILE"
  [[ "$(uname -s)" == Linux ]] || die "Script chỉ hỗ trợ Linux."
  if [[ "$EUID" -ne 0 ]] && ! command -v sudo >/dev/null 2>&1; then
    die "Cần chạy bằng root hoặc có sudo."
  fi
  [[ "$EUID" -ne 0 ]] || log "WARN" "Đang chạy bằng root; dữ liệu của root sẽ được xử lý."

  run_step "Xác nhận phạm vi gỡ cài đặt" confirm_uninstall
  run_step "Hiển thị kế hoạch" show_plan

  if [[ "$DRY_RUN" -eq 0 ]]; then
    run_step "Gỡ Nextcloud Snap" remove_nextcloud
    run_step "Dọn thông tin đăng nhập" remove_credentials
    run_step "Kiểm tra kết quả" verify_uninstall
  fi
}

main "$@"
