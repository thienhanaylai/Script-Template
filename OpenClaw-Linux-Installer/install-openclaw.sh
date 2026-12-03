#!/usr/bin/env bash

# Chế độ an toàn: dừng khi lệnh lỗi, biến chưa khai báo hoặc pipeline thất bại;
# ERR trap được kế thừa trong hàm và subshell để ghi đúng vị trí lỗi.
set -Eeuo pipefail

# Cấu hình cố định: script luôn cài bản mới nhất, yêu cầu tối thiểu 768 MB
# dung lượng trống và cảnh báo khi tổng RAM khả dụng + swap dưới 768 MB.
SCRIPT_STARTED_AT="$(date +%s)"
TARGET_VERSION="latest"
MIN_FREE_MB=768
WARN_MEMORY_MB=768

# Trạng thái dùng chung để ghi log, dọn file tạm và in lỗi chính xác khi thoát.
LOG_FILE=""
WORK_DIR=""
UPSTREAM_INSTALLER=""
LAST_STEP="Khởi tạo"
LAST_ERROR_COMMAND=""
LAST_ERROR_LINE=""

# In một dòng log có thời gian, cấp độ và nội dung.
log() {
  local level="$1"
  shift
  printf '[%s] [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$*"
}

# Ghi nhận nguyên nhân lỗi đầu tiên rồi trả về mã thất bại.
die() {
  if [[ -z "$LAST_ERROR_COMMAND" ]]; then
    LAST_ERROR_LINE="${BASH_LINENO[0]:-không xác định}"
    LAST_ERROR_COMMAND="$*"
  fi
  log "ERROR" "$*"
  return 1
}

# Tạo file log riêng cho lần chạy hiện tại và chuyển toàn bộ stdout/stderr
# đồng thời ra màn hình và vào file bằng tee.
init_logging() {
  local timestamp log_dir
  timestamp="$(date '+%Y%m%d-%H%M%S')"

  if [[ "${EUID}" -eq 0 ]]; then
    log_dir="/var/log/openclaw-installer"
  else
    log_dir="${XDG_STATE_HOME:-${HOME}/.local/state}/openclaw-installer"
  fi

  umask 077
  mkdir -p "$log_dir" || {
    printf 'Không thể tạo thư mục log: %s\n' "$log_dir" >&2
    exit 1
  }

  LOG_FILE="${log_dir}/install-${timestamp}-$$.log"
  touch "$LOG_FILE" || {
    printf 'Không thể tạo file log: %s\n' "$LOG_FILE" >&2
    exit 1
  }

  exec > >(tee -a "$LOG_FILE") 2>&1
}

# Đọc tên hệ điều hành thân thiện từ /etc/os-release.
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

# Trả về dung lượng còn trống của một filesystem theo đơn vị MB.
available_mb() {
  local path="$1"
  df -Pk "$path" 2>/dev/null | awk 'NR == 2 { print int($4 / 1024) }'
}

# Dừng cài đặt sớm nếu filesystem không đủ dung lượng tối thiểu.
check_free_space() {
  local label="$1"
  local path="$2"
  local free_mb

  free_mb="$(available_mb "$path")"
  [[ "$free_mb" =~ ^[0-9]+$ ]] || {
    log "WARN" "Không đọc được dung lượng trống của ${label}: ${path}"
    return 0
  }

  if ((free_mb < MIN_FREE_MB)); then
    die "${label} chỉ còn ${free_mb} MB; cần ít nhất ${MIN_FREE_MB} MB để cài đặt an toàn."
  fi

  log "INFO" "Dung lượng trống ${label}: ${free_mb} MB (${path})"
}

# Kiểm tra trước khi cài: HOME/TMPDIR, quyền ghi, kiến trúc CPU, dung lượng,
# RAM/swap, npm global prefix và môi trường musl/Alpine.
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
    if ((usable_memory_mb < WARN_MEMORY_MB)); then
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
}

# Chạy lệnh cần quyền quản trị: dùng trực tiếp khi là root, nếu không dùng sudo.
run_as_root() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    die "Cần quyền root để cài gói hệ thống nhưng không tìm thấy sudo."
  fi
}

# Cài curl và CA certificates bằng package manager sẵn có nếu máy chưa có curl.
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

# Tải installer chính thức của OpenClaw qua HTTPS vào thư mục tạm.
# Kết nối được retry và có timeout để tránh treo vô thời hạn.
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

# Kiểm tra Node.js có đạt mức vá bảo mật yêu cầu hay không.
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

# Nâng Node.js cùng dòng phiên bản bằng NVM và đặt làm phiên bản mặc định.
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

# Nâng Node.js bằng package manager của hệ điều hành khi không dùng NVM.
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

# Phát hiện Node.js hiện tại và nâng cấp nếu phiên bản chưa đạt mức bảo mật.
# Nếu Node chưa tồn tại hoặc thuộc dòng không hỗ trợ, installer chính thức
# sẽ đảm nhiệm việc cài runtime phù hợp.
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

# Gọi installer chính thức với cấu hình cố định:
# npm + latest + verify + không prompt + không onboarding.
install_openclaw() {
  local args=(
    --install-method npm
    --version "$TARGET_VERSION"
    --verify
    --no-prompt
    --no-onboard
  )

  log "INFO" "Chế độ cài đặt: không hỏi lựa chọn, không chạy onboarding."
  OPENCLAW_NO_PROMPT=1 OPENCLAW_NO_ONBOARD=1 \
    bash "$UPSTREAM_INSTALLER" "${args[@]}"
}

# Làm mới PATH sau khi installer có thể đã tạo npm prefix hoặc binary mới.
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

# Xác minh Node.js sau cài đặt và từ chối phiên bản quá cũ/không hỗ trợ.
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

# Xác minh lệnh openclaw tồn tại và đọc được phiên bản.
verify_openclaw() {
  local version

  command -v openclaw >/dev/null 2>&1 ||
    die "Không tìm thấy lệnh openclaw sau khi cài đặt."

  version="$(openclaw --version)"
  [[ -n "$version" ]] ||
    die "Lệnh openclaw --version không trả về kết quả."

  log "INFO" "OpenClaw hợp lệ: ${version} ($(command -v openclaw))"
}

# Chạy một công việc, tự đo thời gian và lưu tên bước nếu có lỗi.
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

# Chạy lệnh lấy phiên bản; trả về mô tả thay thế nếu lệnh không tồn tại/lỗi.
value_or_na() {
  local command_name="$1"
  shift

  if command -v "$command_name" >/dev/null 2>&1; then
    "$@" 2>/dev/null || printf 'có lệnh nhưng không đọc được phiên bản'
  else
    printf 'chưa cài/không tìm thấy trong PATH'
  fi
}

# Kiểm tra file log có chứa một mẫu lỗi hay không.
log_contains() {
  local pattern="$1"
  [[ -r "$LOG_FILE" ]] && LC_ALL=C grep -Eiq -- "$pattern" "$LOG_FILE"
}

# In một dòng hướng dẫn khắc phục trong bảng kết quả.
print_failure_hint() {
  printf 'Gợi ý      : %s\n' "$1"
}

# Phân tích log để đưa ra hướng xử lý cho các lỗi phổ biến như quyền truy cập,
# hết dung lượng/RAM, mạng/DNS/TLS, npm cache, package lock và PATH.
print_failure_diagnosis() {
  local found=0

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
    print_failure_hint "Phiên bản/tag hoặc npm registry không hợp lệ. Kiểm tra: npm view openclaw@latest version."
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

  if log_contains 'SQLite.*(unsafe|unsupported|too old)|WAL-reset'; then
    print_failure_hint "Node.js đang liên kết SQLite không tương thích. Dùng Node chính thức/NVM hoặc host glibc theo hướng dẫn OpenClaw."
    found=1
  fi

  if ((found == 0)); then
    print_failure_hint "Xem 100 dòng log cuối bằng lệnh được in ở trên để xác định nguyên nhân."
  fi
}

# In trạng thái cuối cùng, phiên bản đã cài, tổng thời gian, đường dẫn log
# và chẩn đoán khi có lỗi.
print_summary() {
  local exit_code="$1"
  local elapsed status node_result npm_result openclaw_result

  elapsed=$(( $(date +%s) - SCRIPT_STARTED_AT ))
  node_result="$(value_or_na node node --version)"
  npm_result="$(value_or_na npm npm --version)"
  openclaw_result="$(value_or_na openclaw openclaw --version)"

  if [[ "$exit_code" -eq 0 ]]; then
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
  else
    printf 'Onboarding : Không chạy\n'
  fi

  printf '%s\n' '======================================================='
}

# Trap ERR: giữ lại dòng và lệnh gây lỗi đầu tiên để hiển thị ở cuối.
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

# Trap EXIT: in kết quả, xóa thư mục tải tạm và giữ nguyên exit code.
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

# Luồng chính: khởi tạo log, kiểm tra Linux/tài nguyên, chuẩn bị Node.js,
# tải và chạy installer, sau đó xác minh kết quả. Không chạy onboarding.
main() {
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
  log "INFO" "OpenClaw yêu cầu: ${TARGET_VERSION}"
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

  refresh_path
  run_step "Kiểm tra Node.js" verify_node
  run_step "Kiểm tra OpenClaw" verify_openclaw
}

main
