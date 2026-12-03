#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_NAME="$(basename "$0")"
SCRIPT_STARTED_AT="$(date +%s)"
OPENCLAW_VERSION="${OPENCLAW_VERSION:-latest}"
OPENCLAW_RUN_ONBOARD="${OPENCLAW_RUN_ONBOARD:-0}"
OPENCLAW_ONBOARD_MODE="${OPENCLAW_ONBOARD_MODE:-auto}"
OPENCLAW_INSTALL_VERBOSE="${OPENCLAW_INSTALL_VERBOSE:-0}"
OPENCLAW_DRY_RUN="${OPENCLAW_DRY_RUN:-0}"
OPENCLAW_MIN_FREE_MB="${OPENCLAW_MIN_FREE_MB:-768}"
OPENCLAW_WARN_MEMORY_MB="${OPENCLAW_WARN_MEMORY_MB:-768}"
LOG_DIR="${OPENCLAW_LOG_DIR:-}"
LOG_FILE=""
WORK_DIR=""
UPSTREAM_INSTALLER=""
LAST_STEP="Khởi tạo"
LAST_ERROR_COMMAND=""
LAST_ERROR_LINE=""

usage() {
  cat <<EOF
Sử dụng:
  ./${SCRIPT_NAME} [tùy chọn]

Tùy chọn:
  --version <phiên-bản>  Phiên bản OpenClaw, mặc định: latest
  --onboard              Onboarding tự động, chọn Skip for now
  --auto-onboard         Giống --onboard
  --interactive-onboard  Mở wizard onboarding để chọn thủ công
  --no-onboard           Chỉ cài OpenClaw, không onboarding (mặc định)
  --log-dir <thư-mục>    Thư mục lưu log
  --verbose              Hiện log chi tiết của installer chính thức
  --dry-run              Chỉ kiểm tra và mô phỏng, không cài đặt
  -h, --help             Hiện trợ giúp

Biến môi trường tương đương:
  OPENCLAW_VERSION
  OPENCLAW_RUN_ONBOARD=0|1
  OPENCLAW_ONBOARD_MODE=auto|interactive
  OPENCLAW_LOG_DIR
  OPENCLAW_INSTALL_VERBOSE=0|1
  OPENCLAW_DRY_RUN=0|1
  OPENCLAW_MIN_FREE_MB=768
  OPENCLAW_WARN_MEMORY_MB=768
EOF
}

log() {
  local level="$1"
  shift
  printf '[%s] [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$*"
}

die() {
  if [[ -z "$LAST_ERROR_COMMAND" ]]; then
    LAST_ERROR_LINE="${BASH_LINENO[0]:-không xác định}"
    LAST_ERROR_COMMAND="$*"
  fi
  log "ERROR" "$*"
  return 1
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --version)
        [[ $# -ge 2 ]] || {
          printf 'Lỗi: --version cần một giá trị.\n' >&2
          exit 2
        }
        OPENCLAW_VERSION="$2"
        shift 2
        ;;
      --onboard|--auto-onboard)
        OPENCLAW_RUN_ONBOARD=1
        OPENCLAW_ONBOARD_MODE=auto
        shift
        ;;
      --interactive-onboard)
        OPENCLAW_RUN_ONBOARD=1
        OPENCLAW_ONBOARD_MODE=interactive
        shift
        ;;
      --no-onboard)
        OPENCLAW_RUN_ONBOARD=0
        shift
        ;;
      --log-dir)
        [[ $# -ge 2 ]] || {
          printf 'Lỗi: --log-dir cần một giá trị.\n' >&2
          exit 2
        }
        LOG_DIR="$2"
        shift 2
        ;;
      --verbose)
        OPENCLAW_INSTALL_VERBOSE=1
        shift
        ;;
      --dry-run)
        OPENCLAW_DRY_RUN=1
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

  [[ "$OPENCLAW_RUN_ONBOARD" =~ ^[01]$ ]] ||
    die "OPENCLAW_RUN_ONBOARD chỉ nhận 0 hoặc 1."
  [[ "$OPENCLAW_ONBOARD_MODE" =~ ^(auto|interactive)$ ]] ||
    die "OPENCLAW_ONBOARD_MODE chỉ nhận auto hoặc interactive."
  [[ "$OPENCLAW_INSTALL_VERBOSE" =~ ^[01]$ ]] ||
    die "OPENCLAW_INSTALL_VERBOSE chỉ nhận 0 hoặc 1."
  [[ "$OPENCLAW_DRY_RUN" =~ ^[01]$ ]] ||
    die "OPENCLAW_DRY_RUN chỉ nhận 0 hoặc 1."
  [[ "$OPENCLAW_MIN_FREE_MB" =~ ^[0-9]+$ ]] ||
    die "OPENCLAW_MIN_FREE_MB phải là số nguyên không âm."
  [[ "$OPENCLAW_WARN_MEMORY_MB" =~ ^[0-9]+$ ]] ||
    die "OPENCLAW_WARN_MEMORY_MB phải là số nguyên không âm."
}

init_logging() {
  local timestamp
  timestamp="$(date '+%Y%m%d-%H%M%S')"

  if [[ -z "$LOG_DIR" ]]; then
    if [[ "${EUID}" -eq 0 ]]; then
      LOG_DIR="/var/log/openclaw-installer"
    else
      LOG_DIR="${XDG_STATE_HOME:-${HOME}/.local/state}/openclaw-installer"
    fi
  fi

  umask 077
  mkdir -p "$LOG_DIR" || {
    printf 'Không thể tạo thư mục log: %s\n' "$LOG_DIR" >&2
    exit 1
  }

  LOG_FILE="${LOG_DIR}/install-${timestamp}-$$.log"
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

available_mb() {
  local path="$1"
  df -Pk "$path" 2>/dev/null | awk 'NR == 2 { print int($4 / 1024) }'
}

check_free_space() {
  local label="$1"
  local path="$2"
  local free_mb

  free_mb="$(available_mb "$path")"
  [[ "$free_mb" =~ ^[0-9]+$ ]] || {
    log "WARN" "Không đọc được dung lượng trống của ${label}: ${path}"
    return 0
  }

  if ((free_mb < OPENCLAW_MIN_FREE_MB)); then
    die "${label} chỉ còn ${free_mb} MB; cần ít nhất ${OPENCLAW_MIN_FREE_MB} MB để cài đặt an toàn."
  fi

  log "INFO" "Dung lượng trống ${label}: ${free_mb} MB (${path})"
}

prepare_systemd_user_environment() {
  local runtime_dir
  runtime_dir="/run/user/$(id -u)"

  [[ "$OPENCLAW_RUN_ONBOARD" -eq 1 ]] || return 0
  command -v systemctl >/dev/null 2>&1 || {
    log "WARN" "Không tìm thấy systemctl; tùy chọn cài Gateway daemon có thể không hoạt động."
    return 0
  }

  if [[ -z "${XDG_RUNTIME_DIR:-}" && -d "$runtime_dir" ]]; then
    export XDG_RUNTIME_DIR="$runtime_dir"
    log "INFO" "Đã đặt XDG_RUNTIME_DIR=${runtime_dir} cho systemd user."
  fi

  if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "${runtime_dir}/bus" ]]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=${runtime_dir}/bus"
  fi

  if ! systemctl --user show-environment >/dev/null 2>&1; then
    log "WARN" "systemd user chưa khả dụng; cài OpenClaw vẫn tiếp tục nhưng bước cài daemon có thể thất bại."
    log "WARN" "Trên VPS, thường cần: sudo loginctl enable-linger \"$(id -un)\""
  fi
}

preflight_environment() {
  local arch temp_dir state_dir memory_mb swap_mb usable_memory_mb npm_prefix ldd_info

  [[ -n "${HOME:-}" ]] || die "Biến HOME chưa được thiết lập."
  [[ -d "$HOME" ]] || die "Thư mục HOME không tồn tại: ${HOME}"
  [[ -r "$HOME" && -w "$HOME" && -x "$HOME" ]] ||
    die "Thư mục HOME phải cho phép đọc, ghi và truy cập: ${HOME}"

  temp_dir="${TMPDIR:-/tmp}"
  [[ -d "$temp_dir" ]] || die "Thư mục tạm không tồn tại: ${temp_dir}"
  [[ -w "$temp_dir" && -x "$temp_dir" ]] ||
    die "Thư mục tạm không ghi được: ${temp_dir}"

  state_dir="${OPENCLAW_HOME:-${HOME}/.openclaw}"
  if [[ -e "$state_dir" && ! -d "$state_dir" ]]; then
    die "Đường dẫn state OpenClaw tồn tại nhưng không phải thư mục: ${state_dir}"
  fi
  if [[ -d "$state_dir" && ! -w "$state_dir" ]]; then
    die "Thư mục state OpenClaw không ghi được: ${state_dir}"
  fi

  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64|aarch64|arm64)
      log "INFO" "Kiến trúc được hỗ trợ: ${arch}"
      ;;
    armv6*|armv7*)
      die "OpenClaw/Node.js hiện không hỗ trợ Linux ARM 32-bit (${arch}); cần hệ điều hành 64-bit."
      ;;
    *)
      log "WARN" "Kiến trúc ${arch} chưa nằm trong danh sách x64/ARM64 được kiểm chứng."
      ;;
  esac

  check_free_space "HOME" "$HOME"
  if [[ "$(df -P "$HOME" 2>/dev/null | awk 'NR == 2 { print $1 }')" != \
        "$(df -P "$temp_dir" 2>/dev/null | awk 'NR == 2 { print $1 }')" ]]; then
    check_free_space "thư mục tạm" "$temp_dir"
  fi

  if [[ -r /proc/meminfo ]]; then
    memory_mb="$(awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo)"
    swap_mb="$(awk '/^SwapFree:/ { print int($2 / 1024) }' /proc/meminfo)"
    memory_mb="${memory_mb:-0}"
    swap_mb="${swap_mb:-0}"
    usable_memory_mb=$((memory_mb + swap_mb))
    if ((usable_memory_mb < OPENCLAW_WARN_MEMORY_MB)); then
      log "WARN" "RAM khả dụng + swap chỉ khoảng ${usable_memory_mb} MB; npm có thể bị hệ thống dừng do thiếu bộ nhớ."
    else
      log "INFO" "RAM khả dụng + swap: khoảng ${usable_memory_mb} MB."
    fi
  fi

  if [[ "$EUID" -ne 0 ]] && command -v npm >/dev/null 2>&1; then
    npm_prefix="$(npm prefix -g 2>/dev/null || true)"
    if [[ -n "$npm_prefix" && -d "$npm_prefix" && ! -w "$npm_prefix" ]]; then
      log "WARN" "npm global prefix không ghi được: ${npm_prefix}"
      log "INFO" "Installer chính thức sẽ thử chuyển sang prefix của user."
    fi
  fi

  if command -v ldd >/dev/null 2>&1; then
    ldd_info="$(ldd --version 2>&1 || true)"
    if grep -qi musl <<<"$ldd_info"; then
      log "WARN" "Phát hiện Linux musl/Alpine; installer sẽ kiểm tra thêm Node.js và SQLite."
    fi
  fi

  prepare_systemd_user_environment
}

run_as_root() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    die "Cần quyền root để cài gói hệ thống nhưng không tìm thấy sudo."
  fi
}

install_curl() {
  command -v curl >/dev/null 2>&1 && return 0

  log "WARN" "Không tìm thấy curl; đang cài curl và CA certificates."

  if command -v apt-get >/dev/null 2>&1; then
    run_as_root env DEBIAN_FRONTEND=noninteractive apt-get update
    run_as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates
  elif command -v dnf >/dev/null 2>&1; then
    run_as_root dnf install -y curl ca-certificates
  elif command -v yum >/dev/null 2>&1; then
    run_as_root yum install -y curl ca-certificates
  elif command -v pacman >/dev/null 2>&1; then
    run_as_root pacman -Sy --noconfirm --needed curl ca-certificates
  elif command -v apk >/dev/null 2>&1; then
    run_as_root apk add --no-cache curl ca-certificates
  elif command -v zypper >/dev/null 2>&1; then
    run_as_root zypper --non-interactive install curl ca-certificates
  else
    die "Không tìm thấy package manager được hỗ trợ để cài curl."
  fi

  command -v curl >/dev/null 2>&1 ||
    die "Đã chạy package manager nhưng curl vẫn chưa khả dụng."
}

download_installer() {
  WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/openclaw-install.XXXXXXXX")"
  UPSTREAM_INSTALLER="${WORK_DIR}/openclaw-install.sh"

  curl \
    --fail \
    --location \
    --silent \
    --show-error \
    --retry 3 \
    --retry-delay 2 \
    --connect-timeout 20 \
    --max-time 120 \
    --proto '=https' \
    --tlsv1.2 \
    https://openclaw.ai/install.sh \
    --output "$UPSTREAM_INSTALLER"

  [[ -s "$UPSTREAM_INSTALLER" ]] ||
    die "Installer tải về bị rỗng."

  if command -v sha256sum >/dev/null 2>&1; then
    log "INFO" "SHA-256 installer: $(sha256sum "$UPSTREAM_INSTALLER" | awk '{print $1}')"
  fi
}

node_meets_security_floor() {
  local raw_version="${1#v}"
  local major minor patch

  [[ "$raw_version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]] || return 1
  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  patch="${BASH_REMATCH[3]}"

  if [[ "$major" -eq 24 ]]; then
    ((minor > 22 || (minor == 22 && patch >= 1)))
  elif [[ "$major" -eq 26 ]]; then
    ((minor > 12 || (minor == 12 && patch >= 1)))
  else
    ((major > 26 && major % 2 == 0))
  fi
}

upgrade_node_with_nvm() {
  local major="$1"
  local nvm_dir="${NVM_DIR:-${HOME}/.nvm}"
  local nvm_script="${nvm_dir}/nvm.sh"
  local source_exit

  [[ -s "$nvm_script" ]] ||
    die "Node.js cần nâng cấp nhưng không tìm thấy nvm.sh tại ${nvm_script}."

  log "INFO" "Đang nâng Node.js ${major}.x bằng nvm."

  set +u
  # shellcheck source=/dev/null
  source "$nvm_script"
  source_exit=$?
  set -u

  [[ "$source_exit" -eq 0 ]] ||
    die "Không thể nạp nvm từ ${nvm_script}."

  nvm install "$major" --latest-npm ||
    die "nvm không thể cài bản Node.js ${major}.x mới nhất."
  nvm use "$major" ||
    die "nvm không thể kích hoạt Node.js ${major}.x."
  nvm alias default "$major" ||
    die "nvm không thể đặt Node.js ${major}.x làm mặc định."

  hash -r
}

upgrade_system_node() {
  log "INFO" "Đang nâng Node.js bằng package manager hệ thống."

  if command -v apt-get >/dev/null 2>&1; then
    run_as_root env DEBIAN_FRONTEND=noninteractive apt-get update
    run_as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --only-upgrade nodejs
  elif command -v dnf >/dev/null 2>&1; then
    run_as_root dnf upgrade -y nodejs
  elif command -v yum >/dev/null 2>&1; then
    run_as_root yum update -y nodejs
  elif command -v pacman >/dev/null 2>&1; then
    run_as_root pacman -Sy --noconfirm nodejs npm
  elif command -v apk >/dev/null 2>&1; then
    run_as_root apk upgrade nodejs npm
  elif command -v zypper >/dev/null 2>&1; then
    run_as_root zypper --non-interactive update nodejs
  else
    die "Không tìm thấy package manager hỗ trợ để nâng Node.js."
  fi

  hash -r
}

ensure_secure_node() {
  local raw_version version major node_path

  command -v node >/dev/null 2>&1 || {
    log "INFO" "Node.js chưa được cài; installer chính thức sẽ cài bản an toàn."
    return 0
  }

  raw_version="$(node --version)"
  if node_meets_security_floor "$raw_version"; then
    log "INFO" "Node.js đã đạt mức vá bảo mật: ${raw_version}."
    return 0
  fi

  version="${raw_version#v}"
  [[ "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]] ||
    die "Không đọc được phiên bản Node.js: ${raw_version}"
  major="${BASH_REMATCH[1]}"
  node_path="$(command -v node)"

  if [[ "$major" -ne 24 && "$major" -ne 26 ]]; then
    log "WARN" "Node.js ${raw_version} không được hỗ trợ; installer chính thức sẽ xử lý nâng cấp."
    return 0
  fi

  log "WARN" "Node.js ${raw_version} thấp hơn mức vá bảo mật yêu cầu."

  if [[ "$OPENCLAW_DRY_RUN" -eq 1 ]]; then
    log "INFO" "[dry-run] Sẽ nâng Node.js ${major}.x trước khi cài OpenClaw."
    return 0
  fi

  if [[ "$node_path" == "${HOME}/.nvm/"* || -s "${NVM_DIR:-${HOME}/.nvm}/nvm.sh" ]]; then
    upgrade_node_with_nvm "$major"
  else
    upgrade_system_node
  fi

  raw_version="$(node --version)"
  node_meets_security_floor "$raw_version" ||
    die "Sau khi nâng cấp, Node.js vẫn là ${raw_version}. Cần Node 24.22.1+ hoặc 26.12.1+."

  log "INFO" "Đã nâng Node.js lên ${raw_version} ($(command -v node))."
}

install_openclaw() {
  local args=(
    --install-method npm
    --version "$OPENCLAW_VERSION"
    --verify
    --no-prompt
    --no-onboard
  )

  if [[ "$OPENCLAW_INSTALL_VERBOSE" -eq 1 ]]; then
    args+=(--verbose)
    export OPENCLAW_NPM_LOGLEVEL=notice
  fi

  if [[ "$OPENCLAW_DRY_RUN" -eq 1 ]]; then
    args+=(--dry-run)
  fi

  bash "$UPSTREAM_INSTALLER" "${args[@]}"
}

run_automatic_onboarding() {
  local args=(
    onboard
    --non-interactive
    --accept-risk
    --mode local
    --agent-name main
    --auth-choice skip
    --gateway-bind loopback
    --gateway-port 18789
    --install-daemon
    --daemon-runtime node
    --node-manager npm
    --skip-channels
    --skip-skills
    --skip-search
    --skip-ui
    --skip-hooks
    --skip-health
  )

  command -v openclaw >/dev/null 2>&1 ||
    die "Không tìm thấy lệnh openclaw để chạy onboarding."

  log "WARN" "Tự động chấp nhận cảnh báo bảo mật OpenClaw (--accept-risk)."
  log "INFO" "Cấu hình mặc định: agent=main, gateway=local, bind=loopback, port=18789."
  log "INFO" "Bỏ qua model/auth để cấu hình sau bằng: openclaw onboard"

  if openclaw "${args[@]}"; then
    log "INFO" "Onboarding tự động và cài daemon hoàn tất."
  else
    LAST_ERROR_COMMAND="openclaw onboard --non-interactive --accept-risk"
    return 1
  fi
}

run_interactive_onboarding() {
  local exit_code
  local script_help

  command -v openclaw >/dev/null 2>&1 ||
    die "Không tìm thấy lệnh openclaw để chạy onboarding."

  if ! exec 3<>/dev/tty; then
    die "Onboarding cần terminal tương tác. Dùng --no-onboard trong CI/headless."
  fi

  log "INFO" "Đang chạy: openclaw onboard --install-daemon"

  if command -v script >/dev/null 2>&1; then
    script_help="$(script --help 2>&1 || true)"
  else
    script_help=""
  fi

  if [[ "$script_help" == *"--return"* ]]; then
    # util-linux script tạo pseudo-TTY nhưng vẫn chuyển output qua logger.
    if script -q -e -c "openclaw onboard --install-daemon" /dev/null <&3; then
      exit_code=0
    else
      exit_code=$?
      LAST_ERROR_COMMAND="openclaw onboard --install-daemon"
    fi
  else
    # Fallback: chuyển cả stdin/stdout/stderr trực tiếp qua terminal.
    if openclaw onboard --install-daemon <&3 >&3 2>&3; then
      exit_code=0
    else
      exit_code=$?
      LAST_ERROR_COMMAND="openclaw onboard --install-daemon"
    fi
  fi

  exec 3>&-
  return "$exit_code"
}

run_onboarding() {
  case "$OPENCLAW_ONBOARD_MODE" in
    auto)
      run_automatic_onboarding
      ;;
    interactive)
      run_interactive_onboarding
      ;;
  esac
}

refresh_path() {
  local npm_prefix=""
  export PATH="${HOME}/.local/bin:${HOME}/.npm-global/bin:${PATH}"

  if command -v npm >/dev/null 2>&1; then
    npm_prefix="$(npm prefix -g 2>/dev/null || true)"
    if [[ -n "$npm_prefix" && -d "${npm_prefix}/bin" ]]; then
      export PATH="${npm_prefix}/bin:${PATH}"
    fi
  fi

  hash -r
}

verify_node() {
  local raw_version version major minor patch

  command -v node >/dev/null 2>&1 ||
    die "Không tìm thấy lệnh node sau khi cài đặt."

  raw_version="$(node --version)"
  version="${raw_version#v}"

  if [[ ! "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]]; then
    die "Không đọc được phiên bản Node.js: ${raw_version}"
  fi

  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  patch="${BASH_REMATCH[3]}"

  if [[ "$major" -eq 24 ]]; then
    if ((minor < 16)); then
      die "Node.js ${raw_version} quá cũ; OpenClaw cần Node 24.16.0+."
    fi
    if ((minor < 22 || (minor == 22 && patch < 1))); then
      die "Node.js ${raw_version} chưa đạt mức vá bảo mật 24.22.1+."
    fi
  elif [[ "$major" -eq 26 ]]; then
    if ((minor < 1)); then
      die "Node.js ${raw_version} quá cũ; OpenClaw cần Node 26.1.0+."
    fi
    if ((minor < 12 || (minor == 12 && patch < 1))); then
      die "Node.js ${raw_version} chưa đạt mức vá bảo mật 26.12.1+."
    fi
  elif ((major > 26 && major % 2 == 0)); then
    log "WARN" "Node.js ${raw_version} là LTS mới hơn; dựa vào OpenClaw để kiểm tra tương thích."
  else
    die "Node.js ${raw_version} không thuộc dòng LTS được OpenClaw hỗ trợ."
  fi

  log "INFO" "Node.js hợp lệ: ${raw_version} ($(command -v node))"
}

verify_openclaw() {
  local version

  command -v openclaw >/dev/null 2>&1 ||
    die "Không tìm thấy lệnh openclaw sau khi cài đặt."

  version="$(openclaw --version)"
  [[ -n "$version" ]] ||
    die "Lệnh openclaw --version không trả về kết quả."

  log "INFO" "OpenClaw hợp lệ: ${version} ($(command -v openclaw))"
}

run_step() {
  local name="$1"
  shift
  local started_at elapsed exit_code

  LAST_STEP="$name"
  started_at="$(date +%s)"
  log "INFO" "Bắt đầu: ${name}"

  if "$@"; then
    elapsed=$(( $(date +%s) - started_at ))
    log "INFO" "Hoàn tất: ${name} (${elapsed}s)"
  else
    exit_code=$?
    elapsed=$(( $(date +%s) - started_at ))
    if [[ -z "$LAST_ERROR_COMMAND" ]]; then
      LAST_ERROR_LINE="${BASH_LINENO[0]:-không xác định}"
      LAST_ERROR_COMMAND="Bước thất bại: ${name}"
    fi
    log "ERROR" "Thất bại: ${name} (${elapsed}s, exit=${exit_code})"
    return "$exit_code"
  fi
}

value_or_na() {
  local command_name="$1"
  shift

  if command -v "$command_name" >/dev/null 2>&1; then
    "$@" 2>/dev/null || printf 'có lệnh nhưng không đọc được phiên bản'
  else
    printf 'chưa cài/không tìm thấy trong PATH'
  fi
}

log_contains() {
  local pattern="$1"
  [[ -r "$LOG_FILE" ]] && LC_ALL=C grep -Eiq -- "$pattern" "$LOG_FILE"
}

print_failure_hint() {
  printf 'Gợi ý      : %s\n' "$1"
}

print_failure_diagnosis() {
  local found=0

  if log_contains 'Failed to connect to bus|systemctl --user.*(failed|unavailable|error)|systemd user services unavailable|XDG_RUNTIME_DIR.*(unset|missing|required)|DBUS_SESSION_BUS_ADDRESS.*(unset|missing|required)'; then
    print_failure_hint "Daemon không truy cập được systemd user. Thử: sudo loginctl enable-linger \"$(id -un)\"; đăng nhập lại rồi chạy openclaw gateway install."
    found=1
  fi

  if log_contains 'EACCES|EPERM|Permission denied|permission denied'; then
    print_failure_hint "Kiểm tra quyền HOME/state và npm prefix bằng: npm prefix -g. Không chạy toàn bộ installer bằng sudo; dùng prefix user nếu cần."
    found=1
  fi

  if log_contains 'ENOSPC|No space left on device|not enough space|insufficient space'; then
    print_failure_hint "Giải phóng dung lượng trên HOME, npm cache và TMPDIR; kiểm tra bằng: df -h \"\$HOME\" \"${TMPDIR:-/tmp}\"."
    found=1
  fi

  if log_contains 'ENOMEM|heap out of memory|JavaScript heap|(^|[^A-Za-z])Killed([^A-Za-z]|$)|exit (code )?137'; then
    print_failure_hint "Tiến trình có thể thiếu RAM. Đóng ứng dụng khác hoặc thêm swap rồi chạy lại."
    found=1
  fi

  if log_contains 'Could not resolve host|Temporary failure in name resolution|EAI_AGAIN|ENOTFOUND'; then
    print_failure_hint "Kiểm tra DNS và kết nối tới openclaw.ai, registry.npmjs.org."
    found=1
  elif log_contains 'ECONNRESET|ETIMEDOUT|network timeout|Failed to connect|Connection timed out|socket hang up'; then
    print_failure_hint "Kiểm tra Internet, proxy/firewall và cấu hình npm proxy; sau đó chạy lại."
    found=1
  fi

  if log_contains 'certificate problem|CERT_|unable to get local issuer|SSL certificate|TLS (handshake|error)|self.signed certificate|certificate verify'; then
    print_failure_hint "Kiểm tra ngày giờ hệ thống và cài/cập nhật gói ca-certificates."
    found=1
  fi

  if log_contains 'ETARGET|E404|No matching version|notarget'; then
    print_failure_hint "Phiên bản/tag hoặc npm registry không hợp lệ. Kiểm tra: npm view openclaw@\"${OPENCLAW_VERSION}\" version."
    found=1
  fi

  if log_contains 'EINTEGRITY|integrity checksum|checksum.*(failed|mismatch)'; then
    print_failure_hint "Cache hoặc gói tải về lỗi. Chạy npm cache verify, kiểm tra registry rồi thử lại."
    found=1
  fi

  if log_contains 'Could not get lock|Unable to acquire the dpkg frontend lock|/var/lib/(dpkg|apt)/.*lock|another app is currently holding'; then
    print_failure_hint "Package manager đang bị khóa bởi tiến trình khác. Chờ apt/dnf/yum hoàn tất rồi chạy lại; không xóa lock khi tiến trình còn hoạt động."
    found=1
  fi

  if log_contains 'node-gyp|sharp.*(build|install).*failed|g\+\+.*not found|make.*not found|C\+\+ compiler'; then
    print_failure_hint "Native dependency cần build tool. Cài build-essential (Debian/Ubuntu) hoặc Development Tools (RPM) rồi thử lại."
    found=1
  fi

  if log_contains 'openclaw: command not found|openclaw.*not found in PATH|Không tìm thấy lệnh openclaw'; then
    print_failure_hint "Thêm npm global bin vào PATH: export PATH=\"\$(npm prefix -g)/bin:\$PATH\" rồi mở terminal mới."
    found=1
  fi

  if log_contains 'EADDRINUSE|address already in use|port 18789.*(use|busy|occupied)'; then
    print_failure_hint "Port Gateway 18789 đang được dùng. Kiểm tra bằng ss -ltnp hoặc dừng Gateway cũ trước khi cài daemon."
    found=1
  fi

  if log_contains 'SQLite.*(unsafe|unsupported|too old)|WAL-reset'; then
    print_failure_hint "Node.js đang liên kết SQLite không tương thích. Dùng Node chính thức/NVM hoặc host glibc theo hướng dẫn OpenClaw."
    found=1
  fi

  if ((found == 0)); then
    print_failure_hint "Xem 100 dòng log cuối ở lệnh bên trên; chạy lại với --verbose nếu chưa thấy nguyên nhân."
  fi
}

print_summary() {
  local exit_code="$1"
  local elapsed status node_result npm_result openclaw_result

  elapsed=$(( $(date +%s) - SCRIPT_STARTED_AT ))
  node_result="$(value_or_na node node --version)"
  npm_result="$(value_or_na npm npm --version)"
  openclaw_result="$(value_or_na openclaw openclaw --version)"

  if [[ "$OPENCLAW_DRY_RUN" -eq 1 && "$exit_code" -eq 0 ]]; then
    status="MÔ PHỎNG THÀNH CÔNG (chưa thay đổi hệ thống)"
  elif [[ "$exit_code" -eq 0 ]]; then
    status="THÀNH CÔNG"
  else
    status="THẤT BẠI (exit=${exit_code})"
  fi

  printf '\n'
  printf '%s\n' '================= KẾT QUẢ CÀI ĐẶT ================='
  printf 'Trạng thái : %s\n' "$status"
  printf 'Hệ điều hành: %s\n' "$(os_name)"
  printf 'Node.js    : %s\n' "$node_result"
  printf 'npm        : %s\n' "$npm_result"
  printf 'OpenClaw   : %s\n' "$openclaw_result"
  printf 'Thời gian  : %ss\n' "$elapsed"
  printf 'Log        : %s\n' "$LOG_FILE"

  if [[ "$exit_code" -ne 0 ]]; then
    printf 'Bước lỗi   : %s\n' "$LAST_STEP"
    [[ -n "$LAST_ERROR_LINE" ]] &&
      printf 'Dòng lỗi   : %s\n' "$LAST_ERROR_LINE"
    [[ -n "$LAST_ERROR_COMMAND" ]] &&
      printf 'Lệnh lỗi   : %s\n' "$LAST_ERROR_COMMAND"
    printf 'Xem log    : tail -n 100 %q\n' "$LOG_FILE"
    print_failure_diagnosis
  elif [[ "$OPENCLAW_DRY_RUN" -eq 0 && "$OPENCLAW_RUN_ONBOARD" -eq 1 ]]; then
    if [[ "$OPENCLAW_ONBOARD_MODE" == "auto" ]]; then
      printf 'Onboarding : Tự động chọn Skip for now, không hỏi tương tác\n'
      printf 'Gateway    : Local, loopback, port 18789; daemon đã cài\n'
      printf 'Model/Auth : Chưa cấu hình; chạy openclaw onboard khi cần\n'
    else
      printf 'Onboarding : Đã chạy wizard tương tác và cài daemon\n'
    fi
  elif [[ "$OPENCLAW_DRY_RUN" -eq 0 ]]; then
    printf 'Onboarding : Đã bỏ qua (mặc định)\n'
    printf 'Tùy chọn   : Chạy openclaw onboard khi muốn cấu hình\n'
  fi

  printf '%s\n' '======================================================='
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
  refresh_path
  print_summary "$exit_code"

  if [[ -n "$WORK_DIR" && -d "$WORK_DIR" ]]; then
    rm -rf -- "$WORK_DIR"
  fi

  exit "$exit_code"
}

main() {
  parse_args "$@"

  if [[ -z "${HOME:-}" ]]; then
    printf 'Lỗi: biến HOME chưa được thiết lập.\n' >&2
    exit 1
  fi

  init_logging

  trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
  trap on_exit EXIT

  log "INFO" "Khởi tạo trình cài đặt và ghi log."
  log "INFO" "Hệ điều hành: $(os_name)"
  log "INFO" "Kiến trúc: $(uname -m)"
  log "INFO" "OpenClaw yêu cầu: ${OPENCLAW_VERSION}"
  log "INFO" "File log: ${LOG_FILE}"

  [[ "$(uname -s)" == "Linux" ]] ||
    die "Script này chỉ hỗ trợ Linux."

  if [[ "$EUID" -eq 0 ]]; then
    log "WARN" "Script đang chạy bằng root; OpenClaw sẽ được cài cho tài khoản root."
  fi

  run_step "Kiểm tra môi trường và tài nguyên" preflight_environment
  run_step "Chuẩn bị curl/HTTPS" install_curl
  run_step "Kiểm tra bản vá bảo mật Node.js" ensure_secure_node
  run_step "Tải installer OpenClaw chính thức" download_installer
  run_step "Cài Node.js LTS và OpenClaw" install_openclaw

  if [[ "$OPENCLAW_DRY_RUN" -eq 0 ]]; then
    refresh_path
    run_step "Kiểm tra Node.js" verify_node
    run_step "Kiểm tra OpenClaw" verify_openclaw
    if [[ "$OPENCLAW_RUN_ONBOARD" -eq 1 ]]; then
      run_step "Onboarding và cài Gateway daemon" run_onboarding
    fi
  fi
}

main "$@"
