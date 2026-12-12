#!/usr/bin/env bash

set -Eeuo pipefail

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

SCRIPT_STARTED_AT="$(now_ms)"
KEEP_DATA="${OPENCLAW_UNINSTALL_KEEP_DATA:-0}"
REMOVE_NODE="${OPENCLAW_UNINSTALL_REMOVE_NODE:-0}"
ASSUME_YES="${OPENCLAW_UNINSTALL_YES:-0}"
DRY_RUN="${OPENCLAW_UNINSTALL_DRY_RUN:-0}"
LOG_DIR="${OPENCLAW_UNINSTALL_LOG_DIR:-}"
LOG_FILE=""
LAST_STEP="Khởi tạo"
LAST_ERROR_COMMAND=""
LAST_ERROR_LINE=""

usage() {
  cat <<EOF
Sử dụng:
  ./${SCRIPT_NAME} [tùy chọn]

Mặc định:
  - Gỡ Gateway service
  - Xóa state, cấu hình và workspace của OpenClaw
  - Gỡ OpenClaw CLI khỏi npm global
  - Giữ lại Node.js

Tùy chọn:
  --keep-data      Chỉ gỡ Gateway service và CLI; giữ state/workspace
  --remove-node    Gỡ cả Node.js sau khi gỡ OpenClaw (có thể ảnh hưởng ứng dụng khác)
  --yes, -y        Không hỏi xác nhận
  --dry-run        Chỉ hiện kế hoạch, không xóa hoặc gỡ cài đặt
  -h, --help       Hiện trợ giúp

Biến môi trường tương đương:
  OPENCLAW_UNINSTALL_KEEP_DATA=0|1
  OPENCLAW_UNINSTALL_REMOVE_NODE=0|1
  OPENCLAW_UNINSTALL_YES=0|1
  OPENCLAW_UNINSTALL_DRY_RUN=0|1
  OPENCLAW_UNINSTALL_LOG_DIR
EOF
}

log() {
  local level="$1"
  shift
  printf '[%s] [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S.%3N')" "$level" "$*"
}

die() {
  if [[ -z "$LAST_ERROR_COMMAND" ]]; then
    LAST_ERROR_LINE="${BASH_LINENO[0]:-không xác định}"
    LAST_ERROR_COMMAND="$*"
  fi
  log "ERROR" "$*"
  exit 1
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --keep-data)
        KEEP_DATA=1
        shift
        ;;
      --remove-node)
        REMOVE_NODE=1
        shift
        ;;
      --yes|-y)
        ASSUME_YES=1
        shift
        ;;
      --dry-run)
        DRY_RUN=1
        shift
        ;;
      -h|--help)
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
    die "OPENCLAW_UNINSTALL_KEEP_DATA chỉ nhận 0 hoặc 1."
  [[ "$REMOVE_NODE" =~ ^[01]$ ]] ||
    die "OPENCLAW_UNINSTALL_REMOVE_NODE chỉ nhận 0 hoặc 1."
  [[ "$ASSUME_YES" =~ ^[01]$ ]] ||
    die "OPENCLAW_UNINSTALL_YES chỉ nhận 0 hoặc 1."
  [[ "$DRY_RUN" =~ ^[01]$ ]] ||
    die "OPENCLAW_UNINSTALL_DRY_RUN chỉ nhận 0 hoặc 1."
}

init_logging() {
  local timestamp
  timestamp="$(date '+%Y%m%d-%H%M%S')"

  if [[ -z "$LOG_DIR" ]]; then
    if [[ "$EUID" -eq 0 ]]; then
      LOG_DIR="/var/log/openclaw-uninstaller"
    else
      LOG_DIR="${XDG_STATE_HOME:-${HOME}/.local/state}/openclaw-uninstaller"
    fi
  fi

  umask 077
  mkdir -p "$LOG_DIR" || {
    printf 'Không thể tạo thư mục log: %s\n' "$LOG_DIR" >&2
    exit 1
  }

  LOG_FILE="${LOG_DIR}/uninstall-${timestamp}-$$.log"
  touch "$LOG_FILE" || {
    printf 'Không thể tạo file log: %s\n' "$LOG_FILE" >&2
    exit 1
  }

  exec > >(tee -a "$LOG_FILE") 2>&1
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

run_as_root() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    die "Cần quyền root để gỡ package hệ thống nhưng không tìm thấy sudo."
  fi
}

confirm_uninstall() {
  local answer=""
  local data_message="XÓA state, cấu hình và workspace"
  local node_message="giữ Node.js"

  [[ "$DRY_RUN" -eq 1 || "$ASSUME_YES" -eq 1 ]] && return 0

  if [[ "$KEEP_DATA" -eq 1 ]]; then
    data_message="giữ state và workspace"
  fi
  if [[ "$REMOVE_NODE" -eq 1 ]]; then
    node_message="GỠ CẢ NODE.JS"
  fi

  if ! exec 3<>/dev/tty; then
    die "Không có terminal để xác nhận. Dùng --yes trong CI/headless."
  fi

  printf '\nCẢNH BÁO: thao tác sẽ gỡ OpenClaw, %s và %s.\n' \
    "$data_message" "$node_message" >&3
  printf 'Nhập UNINSTALL để tiếp tục: ' >&3
  IFS= read -r answer <&3 || true
  exec 3>&-

  [[ "$answer" == "UNINSTALL" ]] ||
    die "Đã hủy gỡ cài đặt."
}

repair_before_uninstall() {
  if ! command -v openclaw >/dev/null 2>&1; then
    log "WARN" "Không tìm thấy openclaw; bỏ qua doctor và sẽ dùng npx để cleanup."
    return 0
  fi

  prepare_user_session
  if timeout 120 openclaw doctor --fix --non-interactive; then
    log "INFO" "OpenClaw doctor hoàn tất."
  else
    log "WARN" "OpenClaw doctor gặp lỗi; vẫn tiếp tục quy trình uninstall."
  fi
}

# Phiên SSH/root thường thiếu user bus, khiến systemctl --user và bước teardown
# Gateway của CLI thất bại dù service vẫn gỡ được bằng tay.
prepare_user_session() {
  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "$XDG_RUNTIME_DIR/bus" ]]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
  fi
  return 0
}

# Dừng Gateway và unit còn sót; mọi lỗi đều bỏ qua vì đây là bước dọn dẹp.
stop_gateway_leftovers() {
  local units="${HOME}/.config/systemd/user"

  [[ "$DRY_RUN" -eq 1 ]] && return 0
  prepare_user_session

  if command -v openclaw >/dev/null 2>&1; then
    timeout 60 openclaw gateway stop >/dev/null 2>&1 || true
  fi
  if command -v systemctl >/dev/null 2>&1; then
    timeout 60 systemctl --user disable --now 'openclaw*' >/dev/null 2>&1 || true
  fi
  pkill -f 'openclaw.*gateway' >/dev/null 2>&1 || true

  if [[ -d "$units" ]]; then
    rm -f "${units}"/openclaw*.service "${units}"/openclaw*.socket 2>/dev/null || true
  fi
  run_as_root rm -f /etc/systemd/system/openclaw*.service 2>/dev/null || true
  if command -v systemctl >/dev/null 2>&1; then
    timeout 30 systemctl --user daemon-reload >/dev/null 2>&1 || true
    timeout 30 run_as_root systemctl daemon-reload >/dev/null 2>&1 || true
  fi
}

# Dọn state/workspace khi CLI từ chối vì teardown service thất bại.
manual_cleanup_state() {
  local state="${OPENCLAW_HOME:-$HOME/.openclaw}"

  [[ "$DRY_RUN" -eq 1 ]] && return 0
  [[ "$KEEP_DATA" -eq 1 ]] && return 0
  if [[ -e "$state" ]]; then
    if [[ -x "$state/tools/node/bin/node" ]]; then
      log "WARN" "Node.js user-space trong $state/tools/node cũng bị xoá theo state."
    fi
    rm -rf -- "$state" && log "INFO" "Đã xoá state/workspace: $state"
  fi
}

run_openclaw_uninstall() {
  local command_prefix=()
  local scopes=(--service)
  local args=()

  if [[ "$KEEP_DATA" -eq 0 ]]; then
    scopes+=(--state --workspace)
  fi

  # Dừng Gateway trước để CLI không bị kẹt vì service còn giữ database.
  stop_gateway_leftovers

  if command -v openclaw >/dev/null 2>&1; then
    command_prefix=(openclaw)
  elif command -v npx >/dev/null 2>&1; then
    command_prefix=(npx -y openclaw)
    log "WARN" "Dùng npx vì OpenClaw CLI không có trong PATH."
  else
    log "WARN" "Không có openclaw/npx; dọn service và state bằng tay."
    manual_cleanup_state
    return 0
  fi

  args=(uninstall "${scopes[@]}")
  if [[ "$DRY_RUN" -eq 1 ]]; then
    args+=(--dry-run)
    "${command_prefix[@]}" "${args[@]}" ||
      log "WARN" "CLI uninstall (dry-run) trả lỗi."
    return 0
  fi

  args+=(--yes --non-interactive)
  if timeout 300 "${command_prefix[@]}" "${args[@]}"; then
    log "INFO" "CLI đã gỡ Gateway service và dữ liệu."
    return 0
  fi

  # CLI từ chối khi teardown service lỗi (thiếu user bus, unit kẹt...).
  # Không để lỗi này chặn phần còn lại: dọn service + state bằng tay.
  log "WARN" "CLI uninstall thất bại; dọn Gateway service và state bằng tay."
  stop_gateway_leftovers
  manual_cleanup_state
  return 0
}

remove_openclaw_cli() {
  local npm_prefix="" root="" bin="" removed=0

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ chạy: npm rm -g openclaw"
    return 0
  fi

  if command -v npm >/dev/null 2>&1; then
    npm_prefix="$(npm prefix -g 2>/dev/null || true)"
    if npm list -g --depth=0 openclaw >/dev/null 2>&1; then
      npm rm -g openclaw ||
        log "WARN" "npm rm -g openclaw thất bại; sẽ xoá tay phần còn lại."
    else
      log "WARN" "Không tìm thấy package openclaw trong npm global."
    fi
    hash -r
  else
    log "WARN" "Không có npm trong PATH; xoá CLI còn sót bằng tay."
  fi

  # Fallback: npm có thể bỏ sót binary/symlink hoặc node_modules trên máy đã
  # gỡ dở; dọn nốt để lần chạy sau không thấy openclaw trong PATH.
  for bin in "$HOME/.openclaw/bin/openclaw" \
    "${npm_prefix:+$npm_prefix/bin/openclaw}" \
    /usr/local/bin/openclaw /usr/bin/openclaw; do
    [[ -n "$bin" ]] || continue
    [[ -e "$bin" || -L "$bin" ]] || continue
    if run_as_root rm -f -- "$bin"; then
      log "INFO" "Đã xoá binary: $bin"
      removed=1
    fi
  done
  for root in "${npm_prefix:+$npm_prefix/lib/node_modules}" \
    /usr/local/lib/node_modules /usr/lib/node_modules; do
    [[ -n "$root" && -d "$root/openclaw" ]] || continue
    if run_as_root rm -rf -- "$root/openclaw"; then
      log "INFO" "Đã xoá package: $root/openclaw"
      removed=1
    fi
  done
  hash -r
  ((removed == 0)) || log "INFO" "Đã dọn phần còn lại của OpenClaw CLI."
}

remove_nodejs() {
  local node_path=""
  local packages=()

  [[ "$REMOVE_NODE" -eq 1 ]] || return 0

  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ gỡ package Node.js bằng package manager hệ thống."
    return 0
  fi

  if ! command -v node >/dev/null 2>&1; then
    log "INFO" "Node.js không có trong PATH; không cần gỡ."
    return 0
  fi

  node_path="$(command -v node)"
  case "$node_path" in
    "${HOME}/.nvm/"*|"${HOME}/.local/"*|"${HOME}/.openclaw/"*)
      die "Node.js tại ${node_path} là bản user-local; không tự động xóa. Hãy dùng trình quản lý đã cài nó."
      ;;
  esac

  if command -v apt-get >/dev/null 2>&1; then
    run_as_root env DEBIAN_FRONTEND=noninteractive apt-get remove -y nodejs
  elif command -v dnf >/dev/null 2>&1; then
    run_as_root dnf remove -y nodejs
  elif command -v yum >/dev/null 2>&1; then
    run_as_root yum remove -y nodejs
  elif command -v pacman >/dev/null 2>&1; then
    pacman -Q nodejs >/dev/null 2>&1 && packages+=(nodejs)
    pacman -Q npm >/dev/null 2>&1 && packages+=(npm)
    ((${#packages[@]} > 0)) ||
      die "Không tìm thấy package nodejs/npm do pacman quản lý."
    run_as_root pacman -R --noconfirm "${packages[@]}"
  elif command -v apk >/dev/null 2>&1; then
    apk info -e nodejs >/dev/null 2>&1 && packages+=(nodejs)
    apk info -e npm >/dev/null 2>&1 && packages+=(npm)
    ((${#packages[@]} > 0)) ||
      die "Không tìm thấy package nodejs/npm do apk quản lý."
    run_as_root apk del "${packages[@]}"
  elif command -v zypper >/dev/null 2>&1; then
    run_as_root zypper --non-interactive remove nodejs
  else
    die "Không tìm thấy package manager hỗ trợ để gỡ Node.js."
  fi

  hash -r
}

verify_uninstall() {
  local openclaw_path=""

  [[ "$DRY_RUN" -eq 1 ]] && return 0

  hash -r
  if command -v openclaw >/dev/null 2>&1; then
    openclaw_path="$(command -v openclaw)"
    die "OpenClaw vẫn còn tại ${openclaw_path}; có thể đây là bản cài từ nguồn khác."
  fi

  if [[ "$REMOVE_NODE" -eq 1 ]] && command -v node >/dev/null 2>&1; then
    die "Node.js vẫn còn tại $(command -v node)."
  fi

  log "INFO" "Không còn tìm thấy lệnh openclaw trong PATH."
}

run_step() {
  local name="$1"
  shift
  local started_at elapsed exit_code

  LAST_STEP="$name"
  started_at="$(now_ms)"
  log "INFO" "Bắt đầu: ${name}"

  if "$@"; then
    elapsed=$(( $(now_ms) - started_at ))
    log "INFO" "Hoàn tất: ${name} ($(format_duration "$elapsed"))"
  else
    exit_code=$?
    elapsed=$(( $(now_ms) - started_at ))
    if [[ -z "$LAST_ERROR_COMMAND" ]]; then
      LAST_ERROR_LINE="${BASH_LINENO[0]:-không xác định}"
      LAST_ERROR_COMMAND="Bước thất bại: ${name} (exit=${exit_code})"
    fi
    log "ERROR" "Thất bại: ${name} ($(format_duration "$elapsed"), exit=${exit_code})"
    return "$exit_code"
  fi
}

print_summary() {
  local exit_code="$1"
  local elapsed status openclaw_result node_result

  elapsed=$(( $(now_ms) - SCRIPT_STARTED_AT ))

  if command -v openclaw >/dev/null 2>&1; then
    openclaw_result="vẫn còn tại $(command -v openclaw)"
  else
    openclaw_result="không còn trong PATH"
  fi

  if command -v node >/dev/null 2>&1; then
    node_result="$(node --version 2>/dev/null || printf 'vẫn còn trong PATH')"
  else
    node_result="không còn trong PATH"
  fi

  if [[ "$DRY_RUN" -eq 1 && "$exit_code" -eq 0 ]]; then
    status="MÔ PHỎNG THÀNH CÔNG (chưa thay đổi hệ thống)"
  elif [[ "$exit_code" -eq 0 ]]; then
    status="THÀNH CÔNG"
  else
    status="THẤT BẠI (exit=${exit_code})"
  fi

  printf '\n'
  printf '%s\n' '=============== KẾT QUẢ GỠ CÀI ĐẶT ==============='
  printf 'Trạng thái : %s\n' "$status"
  printf 'Hệ điều hành: %s\n' "$(os_name)"
  printf 'OpenClaw   : %s\n' "$openclaw_result"
  printf 'Node.js    : %s\n' "$node_result"
  printf 'Thời gian  : %s\n' "$(format_duration "$elapsed")"
  printf 'Log        : %s\n' "$LOG_FILE"

  if [[ "$exit_code" -ne 0 ]]; then
    printf 'Bước lỗi   : %s\n' "$LAST_STEP"
    [[ -n "$LAST_ERROR_LINE" ]] &&
      printf 'Dòng lỗi   : %s\n' "$LAST_ERROR_LINE"
    [[ -n "$LAST_ERROR_COMMAND" ]] &&
      printf 'Lệnh lỗi   : %s\n' "$LAST_ERROR_COMMAND"
    printf 'Xem log    : tail -n 100 %q\n' "$LOG_FILE"
    if [[ -r "$LOG_FILE" ]]; then
      printf 'Log cuối   :\n'
      tail -n 20 "$LOG_FILE" | sed 's/^/  /'
    fi
  fi

  printf '%s\n' '===================================================='
}

on_error() {
  local exit_code="$1"
  local line="$2"
  local command="$3"

  if [[ -z "$LAST_ERROR_COMMAND" ]]; then
    LAST_ERROR_LINE="$line"
    LAST_ERROR_COMMAND="$command"
  fi

  log "ERROR" "Lỗi tại dòng ${line}, exit=${exit_code}: ${command}"
}

on_exit() {
  local exit_code="$?"

  set +e
  trap - ERR EXIT
  print_summary "$exit_code"
  exit "$exit_code"
}

main() {
  parse_args "$@"
  init_logging

  trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
  trap on_exit EXIT

  log "INFO" "Khởi tạo script gỡ OpenClaw, đo thời gian và ghi log."
  log "INFO" "Hệ điều hành: $(os_name)"
  log "INFO" "Kiến trúc: $(uname -m)"
  log "INFO" "File log: ${LOG_FILE}"

  [[ "$(uname -s)" == "Linux" ]] ||
    die "Script này chỉ hỗ trợ Linux."

  if [[ "$EUID" -eq 0 ]]; then
    log "WARN" "Script đang chạy bằng root; chỉ dữ liệu và service của root được xử lý."
  fi

  run_step "Xác nhận phạm vi gỡ cài đặt" confirm_uninstall

  if [[ "$DRY_RUN" -eq 0 ]]; then
    run_step "Chạy OpenClaw doctor" repair_before_uninstall
  fi

  run_step "Gỡ Gateway và dữ liệu OpenClaw" run_openclaw_uninstall
  run_step "Gỡ OpenClaw CLI" remove_openclaw_cli
  run_step "Xử lý Node.js" remove_nodejs
  run_step "Kiểm tra kết quả" verify_uninstall
}

main "$@"
