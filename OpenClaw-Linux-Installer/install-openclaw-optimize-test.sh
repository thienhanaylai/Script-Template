#!/usr/bin/env bash
#
# [THỬ NGHIỆM] Trình cài OpenClaw một lệnh cho Linux.
# Cài openclaw@latest bằng npm, không hỏi lựa chọn, không chạy onboarding,
# cấu hình Gateway và cài Control UI service.
#
# Bản này giống install-openclaw.sh nhưng thêm tối ưu tốc độ:
#   - Tải install.sh chính thức ở nền, song song với kiểm tra Node.js.
#   - Hỏi phiên bản mới nhất trên npm ở nền, không chặn bước cài.
#   - Bỏ --verify của installer chính thức (script tự verify CLI + Control UI);
#     đặt OPENCLAW_UPSTREAM_VERIFY=1 để bật lại.
#   - Lần cài đầu tạo openclaw.json rỗng rồi ghi trực tiếp, bỏ 1 lần CLI (~5s).
#   - apt-get update chỉ chạy một lần cho cả lượt cài.
#   - Đọc node/npm/openclaw --version một lần rồi dùng lại cho tổng kết.
#   - Node đã đạt chuẩn thì cài thẳng bằng npm (bỏ preamble của installer chính
#     thức); lỗi thì quay lại installer chính thức. Tắt bằng OPENCLAW_DIRECT_NPM=0.
#   - Chi tiết ghi thêm thời gian cài npm, cài Gateway service và chờ Control UI.
#   - Chờ Control UI 0.5 giây/lần trong 10 giây đầu.
#   - Mở firewall chạy nền, song song với cài/khởi động Gateway.
#   - OPENCLAW_SKIP_IF_CURRENT=1: máy đã đúng bản mới nhất thì bỏ npm install và
#     dùng lại systemd unit (chỉ restart), phù hợp khi cài lại/khôi phục.
# Chưa dùng cho production; so sánh timing với bản chính trước khi thay.
#
#   curl -fsSL --proto '=https' --tlsv1.2 \
#     https://raw.githubusercontent.com/thienhanaylai/Script-Template/main/OpenClaw-Linux-Installer/install-openclaw-optimize-test.sh | bash
#

# Dừng khi lệnh lỗi, biến trống hoặc pipeline lỗi; ERR trap áp dụng cả trong hàm.
set -Eeuo pipefail

# ===== 1. Cấu hình cố định =====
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
  if ((ms < 0)); then
    ms=0
  fi
  if ((ms < 1000)); then
    printf '%sms' "$ms"
    return
  fi
  tenths=$(( (ms + 50) / 100 ))
  printf '%d.%ds' "$((tenths / 10))" "$((tenths % 10))"
}

STARTED_AT="$(now_ms)"
TARGET_VERSION="latest" # luôn cài bản mới nhất
OPENCLAW_LATEST=""
MIN_FREE_MB=768         # dung lượng trống tối thiểu cho HOME
MIN_TMP_MB=256          # TMPDIR chỉ cần chỗ cho npm/curl giải nén tạm
WARN_MEMORY_MB=768      # cảnh báo khi RAM + swap thấp hơn
GATEWAY_PORT="${OPENCLAW_GATEWAY_PORT:-18789}"
GATEWAY_BIND="${OPENCLAW_GATEWAY_BIND:-lan}"
GATEWAY_HOST="${OPENCLAW_PUBLIC_HOST:-}"
GATEWAY_URL=""
GATEWAY_AUTH_MODE=""
GATEWAY_SECRET=""
GATEWAY_CREDENTIAL_FILE=""
OPEN_FIREWALL="${OPENCLAW_OPEN_FIREWALL:-1}" # 1 = tự mở port Gateway
# Origin phụ cho Control UI (domain/reverse proxy), cách nhau bởi dấu phẩy hoặc khoảng trắng.
EXTRA_ORIGINS="${OPENCLAW_ALLOWED_ORIGINS:-}"
# Bind LAN + HTTP: trình duyệt không có WebCrypto nên OpenClaw yêu cầu ghép nối
# thiết bị. 1 = bật chế độ tương thích cũ (tắt kiểm tra device auth) — chỉ dùng
# khi thật sự cần, mặc định để 0 và duyệt thiết bị bằng `openclaw devices approve`.
ALLOW_INSECURE_UI="${OPENCLAW_ALLOW_INSECURE_UI:-0}"
GATEWAY_ALLOWED_ORIGINS=()
FIREWALL_NOTE=""

# --- Tối ưu tốc độ (bản thử nghiệm) ---
# Cache kết quả apt-get update để pkg() không cập nhật lại nhiều lần.
APT_UPDATED=0
# Tải installer chính thức ở nền, song song với các bước kiểm tra Node/curl.
DOWNLOAD_PID=""
CURL_LOG=""
# npm view openclaw version chạy nền từ bước kiểm tra Node.js.
LATEST_PID=""
LATEST_LOG=""
# Phiên bản đọc 1 lần rồi dùng lại cho tổng kết (tránh gọi CLI lần nữa).
NODE_VERSION_FULL=""
NPM_VERSION_FULL=""
OPENCLAW_VERSION_FULL=""
# Bỏ --verify của installer chính thức: script đã tự verify CLI + Control UI.
UPSTREAM_VERIFY="${OPENCLAW_UPSTREAM_VERIFY:-0}"
# Node đã đạt chuẩn thì cài thẳng bằng npm, bỏ phần preamble của installer chính
# thức; lỗi thì quay lại installer chính thức.
DIRECT_NPM="${OPENCLAW_DIRECT_NPM:-1}"
# Chạy lại trên máy đã cài đúng bản: bỏ npm install và dùng lại systemd unit.
SKIP_IF_CURRENT="${OPENCLAW_SKIP_IF_CURRENT:-0}"
GATEWAY_RESTART=0
GATEWAY_UNIT_MARKER="$HOME/.openclaw/.installer-unit-version"
# Firewall chạy nền song song với bước cài Gateway service.
FIREWALL_PID=""
FIREWALL_NOTE_FILE=""

# Trạng thái dùng chung cho log, dọn dẹp và báo cáo lỗi.
LOG_FILE=""
WORK_DIR=""
UPSTREAM=""
LAST_STEP="Khởi tạo"
LAST_ERROR=""
STEP_TIMES=()

# ===== 2. Ghi log và báo lỗi =====
# In một dòng log có thời gian, cấp độ và nội dung.
log() {
  local level="$1"
  shift
  printf '[%s] [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S.%3N')" "$level" "$*"
}

# Ghi lý do lỗi rồi dừng script; trap EXIT sẽ in báo cáo và gợi ý khắc phục.
die() {
  [[ -n "$LAST_ERROR" ]] || LAST_ERROR="$*"
  log "ERROR" "$*"
  exit 1
}

# Tạo file log riêng và nhân đôi output ra màn hình lẫn file.
init_logging() {
  local dir
  if [[ "$EUID" -eq 0 ]]; then
    dir="/var/log/openclaw-installer"
  else
    dir="${XDG_STATE_HOME:-$HOME/.local/state}/openclaw-installer"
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
  exec > >(tee -a "$LOG_FILE") 2>&1
}

# ===== 3. Thông tin hệ thống và kiểm tra trước khi cài =====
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

# Dừng nếu filesystem chứa đường dẫn không đủ dung lượng trống.
check_space() {
  local label="$1" path="$2" min="${3:-$MIN_FREE_MB}" mb
  mb="$(df -Pk "$path" 2>/dev/null | awk 'NR == 2 { print int($4 / 1024) }')"
  [[ "$mb" =~ ^[0-9]+$ ]] || {
    log "WARN" "Không đọc được dung lượng trống của ${label}."
    return 0
  }
  ((mb >= min)) || die "${label} chỉ còn ${mb} MB; cần tối thiểu ${min} MB."
  log "INFO" "Dung lượng trống ${label}: ${mb} MB"
}

# Kiểm tra sớm các điều kiện có thể làm hỏng quá trình cài.
preflight_environment() {
  local arch tmp state mem swap total npm_prefix ldd_info

  # HOME và thư mục tạm phải tồn tại và ghi được.
  [[ -n "${HOME:-}" && -d "$HOME" ]] || die "HOME không hợp lệ: ${HOME:-<trống>}."
  [[ -r "$HOME" && -w "$HOME" && -x "$HOME" ]] || die "HOME cần quyền đọc/ghi/truy cập: $HOME."
  tmp="${TMPDIR:-/tmp}"
  [[ -d "$tmp" && -w "$tmp" && -x "$tmp" ]] || die "Thư mục tạm không ghi được: $tmp."

  # Thư mục state OpenClaw (nếu đã có) phải là thư mục ghi được.
  state="${OPENCLAW_HOME:-$HOME/.openclaw}"
  [[ ! -e "$state" || -d "$state" ]] || die "State path không phải thư mục: $state."
  [[ ! -d "$state" || -w "$state" ]] || die "State path không ghi được: $state."

  # Chỉ x64/ARM64 được hỗ trợ; ARM 32-bit chắc chắn thất bại.
  arch="$(uname -m)"
  case "$arch" in
    x86_64 | amd64 | aarch64 | arm64) log "INFO" "Kiến trúc: $arch" ;;
    armv6* | armv7*) die "Linux ARM 32-bit ($arch) không được OpenClaw/Node.js hỗ trợ." ;;
    *) log "WARN" "Kiến trúc $arch chưa được kiểm chứng." ;;
  esac

  local pm
  for pm in apt-get dnf yum pacman apk zypper; do
    if command -v "$pm" >/dev/null 2>&1; then
      log "INFO" "Package manager: $pm."
      break
    fi
  done

  # Kiểm tra HOME và TMPDIR nếu chúng nằm trên filesystem khác nhau.
  check_space "HOME" "$HOME"
  if [[ "$(df -P "$HOME" 2>/dev/null | awk 'NR == 2 { print $1 }')" != \
    "$(df -P "$tmp" 2>/dev/null | awk 'NR == 2 { print $1 }')" ]]; then
    check_space "TMPDIR" "$tmp" "$MIN_TMP_MB"
  fi

  # RAM + swap thấp dễ khiến npm bị hệ thống dừng giữa chừng.
  if [[ -r /proc/meminfo ]]; then
    mem="$(awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo)"
    swap="$(awk '/^SwapFree:/ { print int($2 / 1024) }' /proc/meminfo)"
    total=$(( ${mem:-0} + ${swap:-0} ))
    if ((total >= WARN_MEMORY_MB)); then
      log "INFO" "RAM khả dụng + swap: khoảng ${total} MB."
    else
      log "WARN" "RAM + swap chỉ khoảng ${total} MB; npm có thể bị dừng do thiếu bộ nhớ."
    fi
  fi

  # npm global prefix không ghi được thường gây EACCES; chỉ cảnh báo vì
  # installer chính thức có thể tự chuyển sang prefix của user.
  if [[ "$EUID" -ne 0 ]] && command -v npm >/dev/null 2>&1; then
    npm_prefix="$(npm prefix -g 2>/dev/null || true)"
    if [[ -n "$npm_prefix" && -d "$npm_prefix" && ! -w "$npm_prefix" ]]; then
      log "WARN" "npm global prefix không ghi được: $npm_prefix (installer sẽ thử prefix user)."
    fi
  fi

  # Alpine/musl cần kiểm tra thêm Node.js và SQLite.
  if command -v ldd >/dev/null 2>&1; then
    ldd_info="$(ldd --version 2>&1 || true)"
    if grep -qi musl <<<"$ldd_info"; then
      log "WARN" "Phát hiện musl/Alpine; installer sẽ kiểm tra Node.js và SQLite."
    fi
  fi
}

# ===== 4. Quyền root, package manager và curl =====
# Chạy lệnh với quyền root: trực tiếp nếu là root, ngược lại dùng sudo.
run_as_root() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
  else
    die "Cần quyền root nhưng không tìm thấy sudo."
  fi
}

# Cập nhật danh sách gói đúng 1 lần cho cả lượt cài.
apt_refresh() {
  [[ "$APT_UPDATED" == "1" ]] && return 0
  run_as_root env DEBIAN_FRONTEND=noninteractive apt-get update ||
    die "Không cập nhật được danh sách gói apt."
  APT_UPDATED=1
}

# Cài (install) hoặc nâng cấp (upgrade) gói bằng package manager sẵn có.
pkg() {
  local action="$1"
  shift
  local -a cmd
  if command -v apt-get >/dev/null 2>&1; then
    apt_refresh
    if [[ "$action" == install ]]; then
      cmd=(apt-get install -y)
    else
      cmd=(apt-get install -y --only-upgrade)
    fi
  elif command -v dnf >/dev/null 2>&1; then
    if [[ "$action" == install ]]; then cmd=(dnf install -y); else cmd=(dnf upgrade -y); fi
  elif command -v yum >/dev/null 2>&1; then
    if [[ "$action" == install ]]; then cmd=(yum install -y); else cmd=(yum upgrade -y); fi
  elif command -v pacman >/dev/null 2>&1; then
    cmd=(pacman -Sy --noconfirm --needed)
  elif command -v apk >/dev/null 2>&1; then
    if [[ "$action" == install ]]; then cmd=(apk add --no-cache); else cmd=(apk upgrade); fi
  elif command -v zypper >/dev/null 2>&1; then
    if [[ "$action" == install ]]; then cmd=(zypper --non-interactive install); else cmd=(zypper --non-interactive update); fi
  else
    die "Không tìm thấy package manager được hỗ trợ."
  fi
  run_as_root "${cmd[@]}" "$@"
}

# Cài curl + CA certificates nếu máy chưa có curl.
install_curl() {
  if command -v curl >/dev/null 2>&1; then
    return 0
  fi
  log "WARN" "Chưa có curl; đang cài curl và ca-certificates."
  pkg install curl ca-certificates
  command -v curl >/dev/null 2>&1 || die "Đã cài nhưng vẫn không thấy curl."
}

# ===== 5. Kiểm tra và nâng Node.js =====
# Phân loại Node.js: 0 = đạt chuẩn, 1 = cần nâng cấp, 2 = ngoài dòng hỗ trợ.
node_status() {
  local v="${1#v}" major minor patch
  [[ "$v" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]] || return 2
  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  patch="${BASH_REMATCH[3]}"

  if [[ "$major" -eq 24 ]]; then
    if ((minor > 22 || (minor == 22 && patch >= 1))); then return 0; fi
    return 1
  elif [[ "$major" -eq 26 ]]; then
    if ((minor > 12 || (minor == 12 && patch >= 1))); then return 0; fi
    return 1
  elif ((major > 26 && major % 2 == 0)); then
    return 0
  fi
  return 2
}

# Nâng Node.js cùng dòng phiên bản bằng NVM.
upgrade_node_with_nvm() {
  local major="$1" script="${NVM_DIR:-$HOME/.nvm}/nvm.sh"
  [[ -s "$script" ]] || die "Không thấy nvm.sh tại $script."

  log "INFO" "Nâng Node.js ${major}.x bằng nvm."
  set +u
  # shellcheck source=/dev/null
  if ! source "$script"; then
    set -u
    die "Không nạp được nvm từ $script."
  fi
  set -u

  nvm install "$major" --latest-npm || die "nvm không cài được Node.js ${major}.x."
  nvm use "$major" || die "nvm không kích hoạt được Node.js ${major}.x."
  nvm alias default "$major" || die "nvm không đặt được Node.js ${major}.x làm mặc định."
  hash -r
}

# Phát hiện Node.js hiện tại; nâng nếu chưa đạt mức vá bảo mật.
ensure_secure_node() {
  local raw major status=0 script="${NVM_DIR:-$HOME/.nvm}/nvm.sh"

  if ! command -v node >/dev/null 2>&1; then
    log "INFO" "Chưa có Node.js; installer chính thức sẽ cài."
    return 0
  fi

  raw="$(node --version)"
  node_status "$raw" || status=$?
  if ((status == 0)); then
    log "INFO" "Node.js đạt mức bảo mật: $raw."
    return 0
  fi
  if ((status == 2)); then
    log "INFO" "Node.js $raw ngoài dòng 24/26; installer chính thức sẽ cài Node 24 LTS."
    return 0
  fi

  log "WARN" "Node.js $raw thấp hơn mức vá bảo mật."
  major="${raw#v}"
  major="${major%%.*}"
  if [[ -s "$script" || "$(command -v node)" == "$HOME/.nvm/"* ]]; then
    upgrade_node_with_nvm "$major"
  else
    pkg upgrade nodejs
    hash -r
  fi

  raw="$(node --version)"
  status=0
  node_status "$raw" || status=$?
  ((status == 0)) || die "Sau nâng cấp Node.js vẫn là $raw (cần 24.22.1+ hoặc 26.12.1+)."
  log "INFO" "Đã nâng Node.js lên $raw."
}

# ===== 6. Tải installer chính thức =====
# Bắt đầu tải install.sh ở nền ngay sau bước curl, song song với kiểm tra Node.js.
start_installer_download() {
  WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/openclaw-install.XXXXXXXX")"
  UPSTREAM="$WORK_DIR/openclaw-install.sh"
  CURL_LOG="$WORK_DIR/curl.log"

  log "INFO" "Bắt đầu tải installer từ openclaw.ai ở nền."
  curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 --max-time 120 \
    --proto '=https' --tlsv1.2 https://openclaw.ai/install.sh -o "$UPSTREAM" \
    >/dev/null 2>"$CURL_LOG" &
  DOWNLOAD_PID=$!
}

# Chờ tiến trình tải ở nền, rồi ghi SHA-256 vào log.
download_installer() {
  if [[ -z "$UPSTREAM" ]]; then
    start_installer_download
  fi

  if [[ -n "$DOWNLOAD_PID" ]]; then
    log "INFO" "Chờ tiến trình tải installer hoàn tất..."
    if ! wait "$DOWNLOAD_PID"; then
      DOWNLOAD_PID=""
      if [[ -s "$CURL_LOG" ]]; then
        printf '%s\n' '--- Lỗi tải installer (curl) ---' >&2
        tail -n 20 "$CURL_LOG" | sed 's/^/  /' >&2
      fi
      die "Không tải được installer từ openclaw.ai."
    fi
    DOWNLOAD_PID=""
    log "INFO" "Đã tải xong installer."
  fi

  [[ -s "$UPSTREAM" ]] || die "Installer tải về bị rỗng."
  if command -v sha256sum >/dev/null 2>&1; then
    log "INFO" "SHA-256 installer: $(sha256sum "$UPSTREAM" | awk '{print $1}')"
  fi
}

# ===== 7. Chạy installer chính thức =====
# Dừng Gateway của bản cài cũ: doctor --fix trong installer chính thức
# không migrate/đọc được SQLite khi Gateway còn giữ database.
stop_existing_gateway() {
  local out=""
  command -v openclaw >/dev/null 2>&1 || return 0
  log "INFO" "Thấy OpenClaw đã cài; dừng Gateway cũ trước khi cập nhật."
  out="$(timeout 60 openclaw gateway stop 2>&1 || true)"
  [[ -z "$out" ]] || log "INFO" "Gateway cũ: $(printf '%s' "$out" | head -n 1)"

  # Chỉ chạy doctor khi có state cũ; lỗi ở đây không chặn, installer chính thức sẽ thử lại.
  if [[ -d "${OPENCLAW_HOME:-$HOME/.openclaw}" ]]; then
    out="$(timeout 120 openclaw doctor --fix 2>&1 || true)"
    if grep -Eiq 'doctor failed|failed to|error' <<<"$out"; then
      log "WARN" "openclaw doctor --fix báo lỗi trên state cũ; installer chính thức sẽ chạy lại."
    fi
  fi
}

# Cố định: npm, latest, không prompt và không onboarding.
install_openclaw() {
  local rc=0 t0=""
  local -a args=(--install-method npm --version "$TARGET_VERSION" --no-prompt --no-onboard)
  stop_existing_gateway
  log "INFO" "Cài OpenClaw $TARGET_VERSION (không prompt, không onboarding)."
  OPENCLAW_LATEST="$(wait_latest_version)"
  [[ -z "$OPENCLAW_LATEST" ]] ||
    log "INFO" "OpenClaw mới nhất trên npm: $OPENCLAW_LATEST."

  # Chạy lại trên máy đã đúng bản: bỏ hẳn npm install (phần tốn thời gian nhất).
  if [[ "$SKIP_IF_CURRENT" == "1" ]] && command -v openclaw >/dev/null 2>&1; then
    local current="" latest_num=""
    current="$(version_number "$(openclaw --version 2>/dev/null || true)")"
    latest_num="$(version_number "$OPENCLAW_LATEST")"
    if [[ -n "$current" && -n "$latest_num" && "$current" == "$latest_num" ]]; then
      log "INFO" "OpenClaw $current đã là bản mới nhất; bỏ bước cài npm."
      return 0
    fi
  fi

  # Node đã đạt chuẩn thì cài thẳng bằng npm (đúng lệnh mà installer chính thức
  # chạy ở bước cuối) để bỏ phần dò OS/mật độ build tools/Node của nó.
  # Lỗi bất kỳ thì quay lại installer chính thức, nên không mất tính năng.
  if [[ "$DIRECT_NPM" == "1" ]] && command -v npm >/dev/null 2>&1 &&
    node_status "$(node --version 2>/dev/null || true)"; then
    log "INFO" "Node đã đạt chuẩn; cài trực tiếp: npm install -g openclaw@${TARGET_VERSION}."
    t0="$(now_ms)"
    set +e
    npm_config_fund=false npm_config_audit=false npm_config_progress=false \
      npm install -g --no-fund --no-audit --loglevel=error \
      "openclaw@${TARGET_VERSION}" >"$WORK_DIR/npm-direct.log" 2>&1
    rc=$?
    set -e
    mark_time "Cài OpenClaw: npm tải + cài" "$t0"
    if ((rc == 0)); then
      log "INFO" "npm đã cài xong openclaw@${TARGET_VERSION}."
      return 0
    fi
    log "WARN" "npm cài trực tiếp lỗi (exit=$rc); quay lại installer chính thức."
    tail -n 20 "$WORK_DIR/npm-direct.log" 2>/dev/null | sed 's/^/  /' || true
  fi

  # Installer chính thức tự chạy verify_installation (openclaw --version +
  # gateway status/start). Script này đã tự verify CLI và Control UI nên bỏ
  # --verify; đặt OPENCLAW_UPSTREAM_VERIFY=1 để bật lại.
  if [[ "$UPSTREAM_VERIFY" == "1" ]]; then
    args+=(--verify)
  fi

  set +e
  npm_config_fund=false npm_config_audit=false npm_config_progress=false \
    npm_config_update_notifier=false \
    OPENCLAW_NO_PROMPT=1 OPENCLAW_NO_ONBOARD=1 bash "$UPSTREAM" "${args[@]}"
  rc=$?
  set -e
  if ((rc != 0)); then
    printf '%s\n' '--- 40 dòng cuối output installer chính thức ---' >&2
    tail -n 40 "$LOG_FILE" | sed 's/^/  /' >&2
    # Máy đã có đúng bản OpenClaw: lỗi thường đến từ "doctor --fix" trên state cũ,
    # CLI vẫn dùng được nên tiếp tục cấu hình Gateway thay vì bỏ cả lần cài.
    local installed=""
    installed="$(openclaw --version 2>/dev/null || true)"
    if [[ -n "$installed" && -n "$OPENCLAW_LATEST" && "$installed" == *"$OPENCLAW_LATEST"* ]]; then
      log "WARN" "Installer chính thức lỗi nhưng OpenClaw $installed đã có sẵn; tiếp tục cấu hình Gateway."
      return 0
    fi
    die "Installer chính thức thất bại (exit=$rc); xem log: $LOG_FILE"
  fi
}

# ===== 8. Xác minh sau cài đặt =====
# Làm mới PATH sau khi installer tạo npm prefix hoặc binary mới.
refresh_path() {
  local npm_prefix=""
  # Installer chính thức có thể cài Node vào $HOME/.openclaw/tools/node/bin
  # (nhánh RPM có Node hệ thống liên kết SQLite cũ) và CLI vào $HOME/.openclaw/bin.
  export PATH="${HOME}/.local/bin:${HOME}/.npm-global/bin:${HOME}/.openclaw/bin:${HOME}/.openclaw/tools/node/bin:${PATH}"

  if command -v npm >/dev/null 2>&1; then
    npm_prefix="$(npm prefix -g 2>/dev/null || true)"
    if [[ -n "$npm_prefix" && -d "${npm_prefix}/bin" ]]; then
      export PATH="${npm_prefix}/bin:${PATH}"
    fi
  fi
  hash -r
}

# Xác minh Node.js sau cài đặt.
verify_node() {
  local raw status=0
  command -v node >/dev/null 2>&1 || refresh_path
  command -v node >/dev/null 2>&1 || die "Không tìm thấy node sau cài đặt (đã kiểm tra \$HOME/.openclaw/tools/node/bin và npm prefix)."

  raw="$(node --version)"
  NODE_VERSION_FULL="$raw"
  node_status "$raw" || status=$?
  case "${status:-0}" in
    0) log "INFO" "Node.js hợp lệ: $raw ($(command -v node))" ;;
    1) die "Node.js $raw chưa đạt mức vá bảo mật (24.22.1+ hoặc 26.12.1+)." ;;
    *) die "Node.js $raw không thuộc dòng LTS được OpenClaw hỗ trợ." ;;
  esac

  # Đọc 1 lần cho tổng kết để không phải gọi npm lần nữa.
  if [[ -z "$NPM_VERSION_FULL" ]] && command -v npm >/dev/null 2>&1; then
    NPM_VERSION_FULL="$(npm --version 2>/dev/null || true)"
  fi
}

# Phiên bản openclaw mới nhất trên npm (nếu đọc được).
openclaw_latest_version() {
  timeout 30 npm view openclaw version 2>/dev/null | tail -n 1 | tr -d '\r' || true
}

# Chạy npm view ở nền để bước cài OpenClaw không phải chờ.
start_latest_lookup() {
  command -v npm >/dev/null 2>&1 || return 0
  LATEST_LOG="$(mktemp "${TMPDIR:-/tmp}/openclaw-latest.XXXXXXXX")"
  (timeout 30 npm view openclaw version 2>/dev/null | tail -n 1 | tr -d '\r' >"$LATEST_LOG") &
  LATEST_PID=$!
}

# Đọc kết quả npm view chạy nền; hết hạn thì hỏi lại trực tiếp.
wait_latest_version() {
  local ver=""
  if [[ -n "$LATEST_PID" ]]; then
    wait "$LATEST_PID" 2>/dev/null || true
    LATEST_PID=""
    [[ -s "$LATEST_LOG" ]] && ver="$(head -n 1 "$LATEST_LOG")"
  fi
  [[ -n "$ver" ]] || ver="$(openclaw_latest_version)"
  printf '%s' "$ver"
}

# Tách x.y.z khỏi chuỗi phiên bản: "OpenClaw 1.2.3 (abc)" -> "1.2.3".
version_number() {
  if [[ "$1" =~ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  fi
}

# Xác minh lệnh openclaw tồn tại và đọc được phiên bản.
verify_openclaw() {
  local version inst_ver latest_ver
  command -v openclaw >/dev/null 2>&1 || die "Không tìm thấy lệnh openclaw sau cài đặt."

  version="$(openclaw --version)"
  OPENCLAW_VERSION_FULL="$version"
  [[ -n "$version" ]] || die "Lệnh openclaw --version không trả về kết quả."
  [[ -n "$OPENCLAW_LATEST" ]] || OPENCLAW_LATEST="$(openclaw_latest_version)"
  [[ -n "$OPENCLAW_LATEST" ]] || OPENCLAW_LATEST="không kiểm tra được"
  log "INFO" "OpenClaw hợp lệ: $version ($(command -v openclaw))"

  inst_ver="$(version_number "$version")"
  latest_ver="$(version_number "$OPENCLAW_LATEST")"
  if [[ -n "$inst_ver" && -n "$latest_ver" && "$inst_ver" != "$latest_ver" ]]; then
    log "WARN" "OpenClaw $inst_ver nhưng npm có $latest_ver; chạy: npm i -g openclaw@latest"
  fi
}

# Đọc lại secret đã lưu từ lần chạy trước để không đổi mật khẩu ngoài ý muốn.
# Không dùng `config get` vì OpenClaw luôn che secret khi đọc config.
load_stored_gateway_credentials() {
  local file="${OPENCLAW_CREDENTIAL_FILE:-$HOME/.openclaw/control-ui-credentials.txt}" mode secret
  [[ -r "$file" ]] || return 1
  mode="$(sed -n 's/^Auth mode[[:space:]]*:[[:space:]]*//p' "$file" | head -n 1)"
  secret="$(sed -n 's/^Gateway secret[[:space:]]*:[[:space:]]*//p' "$file" | head -n 1)"
  [[ -n "$secret" ]] || return 1
  case "$mode" in
    token | password) ;;
    *) mode="password" ;;
  esac
  GATEWAY_AUTH_MODE="$mode"
  GATEWAY_SECRET="$secret"
  return 0
}

# Xác định IPv4 để tạo link Control UI.
detect_gateway_host() {
  local host=""
  if [[ -n "$GATEWAY_HOST" ]]; then
    printf '%s' "$GATEWAY_HOST"
    return 0
  fi
  if [[ "$GATEWAY_BIND" == loopback ]]; then
    printf '127.0.0.1'
    return 0
  fi
  host="$(ip -4 route get 1.1.1.1 2>/dev/null |
    awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}')"
  if [[ -z "$host" ]]; then
    host="$(hostname -I 2>/dev/null |
      awk '{for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit }}')"
  fi
  [[ -n "$host" ]] || host="127.0.0.1"
  printf '%s' "$host"
}

# Tạo shared secret mạnh cho Gateway password.
random_gateway_secret() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 24
  else
    od -An -N24 -tx1 /dev/urandom | tr -d ' \n'
  fi
}

# Kiểm tra cấu hình Gateway trước khi ghi.
validate_gateway_config() {
  [[ "$GATEWAY_PORT" =~ ^[0-9]+$ ]] ||
    die "OPENCLAW_GATEWAY_PORT phải là số: $GATEWAY_PORT."
  ((10#$GATEWAY_PORT >= 1024 && 10#$GATEWAY_PORT <= 65535)) ||
    die "OPENCLAW_GATEWAY_PORT phải trong khoảng 1024-65535: $GATEWAY_PORT."
  case "$GATEWAY_BIND" in
    loopback | lan | tailnet | auto) ;;
    *) die "OPENCLAW_GATEWAY_BIND không hợp lệ: $GATEWAY_BIND." ;;
  esac
  [[ "$OPEN_FIREWALL" == "0" || "$OPEN_FIREWALL" == "1" ]] ||
    die "OPENCLAW_OPEN_FIREWALL phải là 0 hoặc 1: $OPEN_FIREWALL."
  [[ "$ALLOW_INSECURE_UI" == "0" || "$ALLOW_INSECURE_UI" == "1" ]] ||
    die "OPENCLAW_ALLOW_INSECURE_UI phải là 0 hoặc 1: $ALLOW_INSECURE_UI."
  local origin
  for origin in $EXTRA_ORIGINS; do
    origin="${origin%,}"
    [[ -z "$origin" || "$origin" =~ ^https?://[^/]+/?$ ]] ||
      die "OPENCLAW_ALLOWED_ORIGINS phải là origin đầy đủ, vd https://ui.example.com: $origin."
  done
}

# Danh sách origin Control UI được phép: localhost, IP LAN và origin tự đặt.
# Không có dấu / ở cuối vì OpenClaw so khớp chính xác header Origin của trình duyệt.
build_gateway_origins() {
  local origin normalized
  local -a list=(
    "http://localhost:${GATEWAY_PORT}"
    "http://127.0.0.1:${GATEWAY_PORT}"
  )
  if [[ "$GATEWAY_HOST" != "127.0.0.1" && "$GATEWAY_HOST" != "localhost" ]]; then
    list+=("http://${GATEWAY_HOST}:${GATEWAY_PORT}")
  fi
  for origin in $EXTRA_ORIGINS; do
    origin="${origin%,}"
    origin="${origin%/}"
    [[ -n "$origin" ]] || continue
    list+=("$origin")
  done

  GATEWAY_ALLOWED_ORIGINS=()
  for origin in "${list[@]}"; do
    for normalized in "${GATEWAY_ALLOWED_ORIGINS[@]}"; do
      [[ "$normalized" == "$origin" ]] && continue 2
    done
    GATEWAY_ALLOWED_ORIGINS+=("$origin")
  done
}

# JSON array để truyền cho node hoặc `openclaw config set --strict-json`.
gateway_origins_json() {
  local origin sep=""
  printf '['
  for origin in "${GATEWAY_ALLOWED_ORIGINS[@]}"; do
    printf '%s"%s"' "$sep" "$origin"
    sep=","
  done
  printf ']'
}

# Cấu hình Gateway local và Control UI bằng config CLI chính thức.
configure_gateway() {
  EXTRA_ORIGINS="${EXTRA_ORIGINS//,/ }"
  validate_gateway_config
  GATEWAY_HOST="$(detect_gateway_host)"
  GATEWAY_URL="http://${GATEWAY_HOST}:${GATEWAY_PORT}/"
  build_gateway_origins

  if [[ -n "${OPENCLAW_GATEWAY_TOKEN:-}" ]]; then
    GATEWAY_AUTH_MODE="token"
    GATEWAY_SECRET="$OPENCLAW_GATEWAY_TOKEN"
  elif [[ -n "${OPENCLAW_GATEWAY_PASSWORD:-}" ]]; then
    GATEWAY_AUTH_MODE="password"
    GATEWAY_SECRET="$OPENCLAW_GATEWAY_PASSWORD"
  elif load_stored_gateway_credentials; then
    log "INFO" "Dùng lại Gateway secret đã lưu trong file credentials."
  else
    GATEWAY_AUTH_MODE="password"
    GATEWAY_SECRET="$(random_gateway_secret)"
  fi
  [[ -n "$GATEWAY_SECRET" ]] || die "Không tạo được Gateway secret."

  log "INFO" "Cấu hình Gateway Control UI tại $GATEWAY_URL ($GATEWAY_BIND)."
  log "INFO" "Origin Control UI được phép: ${GATEWAY_ALLOWED_ORIGINS[*]}."
  if [[ "$ALLOW_INSECURE_UI" == "1" && "$GATEWAY_BIND" != "loopback" ]]; then
    log "WARN" "HTTP LAN không có WebCrypto: đã tắt xác thực thiết bị (OPENCLAW_ALLOW_INSECURE_UI=0 để giữ). Dùng HTTPS/Tailscale nếu mở ra Internet."
  fi
  if [[ ! -f "$HOME/.openclaw/openclaw.json" ]]; then
    # Lần cài đầu: tạo file rỗng rồi ghi trực tiếp, bỏ một lần khởi động CLI
    # (~5 giây). Nếu bước sau lỗi, nhánh fallback vẫn tạo lại bằng CLI.
    log "INFO" "Chưa có openclaw.json; tạo file cấu hình rỗng."
    mkdir -p "$HOME/.openclaw"
    printf '{}\n' >"$HOME/.openclaw/openclaw.json" ||
      log "WARN" "Không tạo được openclaw.json; sẽ dùng openclaw config set."
  fi
  if apply_gateway_config_json && openclaw config validate; then
    log "INFO" "Đã ghi cấu hình Gateway vào openclaw.json."
    return 0
  fi

  # Fallback: mỗi lệnh CLI mất ~5 giây nhưng chắc chắn đi qua đúng schema.
  log "WARN" "Không ghi trực tiếp được openclaw.json; dùng openclaw config set."
  openclaw config set gateway.mode local
  openclaw config set gateway.port "$GATEWAY_PORT"
  openclaw config set gateway.bind "$GATEWAY_BIND"
  openclaw config set gateway.auth.mode "$GATEWAY_AUTH_MODE"
  if [[ "$GATEWAY_AUTH_MODE" == token ]]; then
    openclaw config set gateway.auth.token "$GATEWAY_SECRET" >/dev/null
    openclaw config unset gateway.auth.password >/dev/null 2>&1 || true
  else
    openclaw config set gateway.auth.password "$GATEWAY_SECRET" >/dev/null
    openclaw config unset gateway.auth.token >/dev/null 2>&1 || true
  fi
  openclaw config set gateway.controlUi.enabled true
  openclaw config set gateway.controlUi.allowedOrigins "$(gateway_origins_json)" --strict-json >/dev/null ||
    log "WARN" "Không ghi được gateway.controlUi.allowedOrigins bằng CLI; thêm tay vào openclaw.json."
  if [[ "$ALLOW_INSECURE_UI" == "1" && "$GATEWAY_BIND" != "loopback" ]]; then
    openclaw config set gateway.controlUi.allowInsecureAuth true >/dev/null ||
      log "WARN" "Không bật được allowInsecureAuth."
    openclaw config set gateway.controlUi.dangerouslyDisableDeviceAuth true >/dev/null ||
      log "WARN" "Không bật được dangerouslyDisableDeviceAuth; Control UI qua HTTP LAN có thể bị chặn."
  fi

  openclaw config validate ||
    die "Cấu hình Gateway không hợp lệ; chạy: openclaw config validate."
}

# Ghi cấu hình Gateway trực tiếp vào ~/.openclaw/openclaw.json, tránh 7 lần
# khởi động CLI (~5 giây mỗi lần). Trả khác 0 để caller quay lại dùng CLI.
apply_gateway_config_json() {
  local cfg="$HOME/.openclaw/openclaw.json"
  [[ -r "$cfg" ]] || return 1

  # shellcheck disable=SC2016  # ${port} là template literal của JavaScript
  OC_CFG="$cfg" OC_PORT="$GATEWAY_PORT" OC_BIND="$GATEWAY_BIND" \
    OC_AUTH="$GATEWAY_AUTH_MODE" OC_SECRET="$GATEWAY_SECRET" \
    OC_ORIGINS="$(gateway_origins_json)" \
    OC_INSECURE="$([[ "$ALLOW_INSECURE_UI" == "1" && "$GATEWAY_BIND" != "loopback" ]] && echo 1 || echo 0)" \
    node -e '
const fs = require("fs");
const file = process.env.OC_CFG;
const cfg = JSON.parse(fs.readFileSync(file, "utf8"));
const port = Number(process.env.OC_PORT);
cfg.gateway = cfg.gateway || {};
cfg.gateway.mode = "local";
cfg.gateway.port = port;
cfg.gateway.bind = process.env.OC_BIND;
cfg.gateway.auth = cfg.gateway.auth || {};
cfg.gateway.auth.mode = process.env.OC_AUTH;
if (process.env.OC_AUTH === "token") {
  cfg.gateway.auth.token = process.env.OC_SECRET;
  delete cfg.gateway.auth.password;
} else {
  cfg.gateway.auth.password = process.env.OC_SECRET;
  delete cfg.gateway.auth.token;
}
cfg.gateway.controlUi = cfg.gateway.controlUi || {};
cfg.gateway.controlUi.enabled = true;
// Giữ origin người dùng đã thêm tay và bổ sung localhost + IP LAN.
const origins = new Set(Array.isArray(cfg.gateway.controlUi.allowedOrigins) ? cfg.gateway.controlUi.allowedOrigins : []);
for (const origin of JSON.parse(process.env.OC_ORIGINS || "[]")) origins.add(origin);
cfg.gateway.controlUi.allowedOrigins = [...origins];
if (process.env.OC_INSECURE === "1") {
  cfg.gateway.controlUi.allowInsecureAuth = true;
  cfg.gateway.controlUi.dangerouslyDisableDeviceAuth = true;
}
fs.writeFileSync(file, JSON.stringify(cfg, null, 2) + "\n");
' 2>/dev/null || return 1
}

# Đọc trực tiếp openclaw.json (không gọi CLI) để chắc origin LAN đã được cho phép.
gateway_origin_allowed() {
  local cfg="$HOME/.openclaw/openclaw.json"
  [[ -r "$cfg" ]] || return 1
  OC_CFG="$cfg" OC_ORIGIN="http://${GATEWAY_HOST}:${GATEWAY_PORT}" node -e '
const fs = require("fs");
const cfg = JSON.parse(fs.readFileSync(process.env.OC_CFG, "utf8"));
const list = (cfg.gateway && cfg.gateway.controlUi && cfg.gateway.controlUi.allowedOrigins) || [];
process.exit(list.includes(process.env.OC_ORIGIN) ? 0 : 1);
' 2>/dev/null
}

# Lưu thông tin truy cập trong file chỉ user hiện tại đọc được.
write_gateway_credentials() {
  local file="${OPENCLAW_CREDENTIAL_FILE:-$HOME/.openclaw/control-ui-credentials.txt}"
  mkdir -p "$(dirname "$file")"
  (
    umask 077
    {
      printf 'Control UI : %s\n' "$GATEWAY_URL"
      printf 'Auth mode  : %s\n' "$GATEWAY_AUTH_MODE"
      printf 'Gateway secret: %s\n' "$GATEWAY_SECRET"
      printf 'Created    : %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    } >"$file"
    chmod 600 "$file"
  ) || die "Không ghi được thông tin Control UI: $file."
  GATEWAY_CREDENTIAL_FILE="$file"
}

# Kiểm tra systemd user manager (cần cho systemctl --user và Gateway service).
user_manager_ready() {
  systemctl --user show-environment >/dev/null 2>&1
}

# Phiên SSH/root có thể chưa có user manager hoặc /run/user/<uid>;
# thiếu thì mọi lệnh systemctl --user đều thất bại.
ensure_user_manager() {
  local uid dir
  local _attempt
  uid="$(id -u)"
  dir="${XDG_RUNTIME_DIR:-/run/user/$uid}"

  if [[ ! -d "$dir" ]]; then
    run_as_root install -d -m 0700 -o "$uid" -g "$(id -g)" "$dir" >/dev/null 2>&1 ||
      run_as_root install -d -m 0700 "$dir" >/dev/null 2>&1 || true
  fi
  user_manager_ready && return 0

  log "WARN" "systemd user manager chưa sẵn sàng; thử khởi động user@${uid}.service."
  run_as_root systemctl start "user@${uid}.service" >/dev/null 2>&1 || true
  for _attempt in {1..10}; do
    if user_manager_ready; then
      log "INFO" "systemd user manager đã sẵn sàng."
      return 0
    fi
    sleep 1
  done
  return 1
}

# In trạng thái unit và log systemd để biết Gateway service chết vì lý do gì.
gateway_service_diagnostics() {
  log "INFO" "Chẩn đoán Gateway service:"
  printf -- '--- openclaw gateway status ---\n'
  { openclaw gateway status 2>&1 | head -n 40; } || true
  printf -- '--- systemctl --user status ---\n'
  { systemctl --user status 'openclaw*' --no-pager -l 2>&1 | head -n 40; } || true
  printf -- '--- journalctl --user ---\n'
  { journalctl --user -u 'openclaw*' -n 40 --no-pager 2>&1; } || true
  printf -- '--- unit files ---\n'
  { find "$HOME/.config/systemd/user" -maxdepth 1 -name '*.service' -printf '%f\n' 2>/dev/null | head -n 20; } || true
}

# Cài Gateway service theo cơ chế chính thức của OpenClaw.
install_gateway_service() {
  local t0=""
  export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
  # Phiên SSH thường không có DBUS_SESSION_BUS_ADDRESS; thiếu nó thì systemctl --user
  # báo "Failed to connect to bus" và Gateway không cài được.
  if [[ -z "${DBUS_SESSION_BUS_ADDRESS:-}" && -S "$XDG_RUNTIME_DIR/bus" ]]; then
    export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
  fi
  ensure_user_manager ||
    log "WARN" "Không bật được systemd user manager; Gateway có thể không khởi động."
  # Giữ service chạy sau khi đóng SSH (systemd user + linger).
  if command -v loginctl >/dev/null 2>&1; then
    run_as_root loginctl enable-linger "$(id -un)" >/dev/null 2>&1 ||
      log "WARN" "Không bật được linger; Gateway có thể dừng khi đóng phiên SSH."
  fi
  # Dùng lại unit đã tạo bởi đúng phiên bản OpenClaw đang cài: bỏ 6-12 giây CLI.
  if [[ "$SKIP_IF_CURRENT" == "1" && -n "$OPENCLAW_VERSION_FULL" && -r "$GATEWAY_UNIT_MARKER" ]] &&
    compgen -G "$HOME/.config/systemd/user/openclaw*.service" >/dev/null; then
    local marker=""
    marker="$(cat "$GATEWAY_UNIT_MARKER" 2>/dev/null || true)"
    if [[ "$marker" == "$OPENCLAW_VERSION_FULL" ]]; then
      log "INFO" "Dùng lại Gateway service đã tạo cho $marker."
      GATEWAY_RESTART=1
      return 0
    fi
  fi

  t0="$(now_ms)"
  openclaw gateway install --force ||
    die "Không cài được Gateway service. Kiểm tra systemd user và XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR."
  mark_time "Gateway: cài service" "$t0"
  printf '%s\n' "$OPENCLAW_VERSION_FULL" >"$GATEWAY_UNIT_MARKER" 2>/dev/null || true
  systemctl --user daemon-reload >/dev/null 2>&1 || true
}

# Khởi động Gateway; unit vừa ghi có thể mất một nhịp để systemd nhận,
# nên thử lại vài lần trước khi báo lỗi.
start_gateway_service() {
  local attempt=1 out="" units=""

  # systemctl start trả về ngay; `openclaw gateway start` còn chờ Gateway sẵn sàng
  # và cộng thêm ~9 giây khởi động CLI. verify_gateway đã tự chờ Control UI.
  # Dùng command substitution thay pipeline: `... | grep -q` bị SIGPIPE (141)
  # dưới pipefail nên điều kiện có thể sai ngẫu nhiên.
  if command -v systemctl >/dev/null 2>&1; then
    units="$(systemctl --user list-unit-files 'openclaw*' 2>/dev/null || true)"
  fi
  if [[ "$units" == *openclaw* ]]; then
    # Dùng lại unit đã có: restart để nạp config mới thay vì start (no-op).
    local action="start"
    [[ "$GATEWAY_RESTART" == "1" ]] && action="restart"
    if systemctl --user "$action" 'openclaw*'; then
      log "INFO" "Đã $action Gateway qua systemd; chờ sẵn sàng ở bước xác minh."
      return 0
    fi
    log "WARN" "systemctl --user $action thất bại; thử openclaw gateway start."
  fi

  while ((attempt <= 3)); do
    if out="$(openclaw gateway start 2>&1)"; then
      [[ -z "$out" ]] || printf '%s\n' "$out"
      log "INFO" "Gateway service đã khởi động."
      return 0
    fi
    # start báo lỗi nhưng cổng đã phản hồi: gateway cũ vẫn đang chạy.
    if curl -fsS --max-time 3 "http://127.0.0.1:${GATEWAY_PORT}/" >/dev/null 2>&1; then
      log "WARN" "openclaw gateway start trả lỗi nhưng Control UI đã phản hồi; tiếp tục."
      [[ -z "$out" ]] || printf '%s\n' "$out" >&2
      return 0
    fi
    log "WARN" "Khởi động Gateway thất bại (lần ${attempt}/3); thử lại sau 2 giây."
    attempt=$((attempt + 1))
    sleep 2
  done

  [[ -z "$out" ]] || printf '%s\n' "$out" >&2
  gateway_service_diagnostics
  die "Không khởi động được Gateway service sau 3 lần; xem chẩn đoán bên trên."
}

# Mở port Gateway trên firewall để Control UI truy cập được từ ngoài.
allow_gateway_firewall() {
  local ufw_status=""

  if [[ "$OPEN_FIREWALL" != "1" ]]; then
    FIREWALL_NOTE="đã tắt (OPENCLAW_OPEN_FIREWALL=0)"
    log "INFO" "Bỏ qua mở firewall theo cấu hình."
    return 0
  fi
  if [[ "$GATEWAY_BIND" == "loopback" ]]; then
    FIREWALL_NOTE="không cần: chỉ bind loopback (dùng SSH tunnel)"
    log "INFO" "Gateway chỉ bind loopback; không mở cổng."
    return 0
  fi

  if command -v ufw >/dev/null 2>&1; then
    ufw_status="$(run_as_root ufw status 2>/dev/null || true)"
    if grep -qi '^Status: active' <<<"$ufw_status"; then
      if run_as_root ufw allow "${GATEWAY_PORT}/tcp" >/dev/null 2>&1; then
        FIREWALL_NOTE="đã mở TCP/${GATEWAY_PORT} trên UFW"
        log "INFO" "${FIREWALL_NOTE}."
      else
        FIREWALL_NOTE="CHƯA mở được; chạy: sudo ufw allow ${GATEWAY_PORT}/tcp"
        log "WARN" "Không mở được TCP/${GATEWAY_PORT} qua UFW."
      fi
      return 0
    fi
  fi

  if command -v firewall-cmd >/dev/null 2>&1 &&
    run_as_root firewall-cmd --state >/dev/null 2>&1; then
    if run_as_root firewall-cmd --permanent --add-port="${GATEWAY_PORT}/tcp" >/dev/null 2>&1 &&
      run_as_root firewall-cmd --reload >/dev/null 2>&1; then
      FIREWALL_NOTE="đã mở TCP/${GATEWAY_PORT} trên firewalld"
      log "INFO" "${FIREWALL_NOTE}."
    else
      FIREWALL_NOTE="CHƯA mở được; chạy: sudo firewall-cmd --permanent --add-port=${GATEWAY_PORT}/tcp && sudo firewall-cmd --reload"
      log "WARN" "Không mở được TCP/${GATEWAY_PORT} qua firewalld."
    fi
    return 0
  fi

  FIREWALL_NOTE="không thấy UFW/firewalld đang bật; không cần mở"
  log "INFO" "${FIREWALL_NOTE}."
}

# Mở firewall ở nền để chạy song song với bước cài/khởi động Gateway.
start_firewall_async() {
  FIREWALL_NOTE_FILE="$(mktemp "${TMPDIR:-/tmp}/openclaw-firewall.XXXXXX")"
  (
    allow_gateway_firewall
    printf '%s' "$FIREWALL_NOTE" >"$FIREWALL_NOTE_FILE"
  ) &
  FIREWALL_PID=$!
}

# Chờ firewall nền xong và lấy lại ghi chú cho phần tổng kết.
wait_firewall_async() {
  [[ -n "$FIREWALL_PID" ]] || return 0
  wait "$FIREWALL_PID" 2>/dev/null || true
  FIREWALL_PID=""
  if [[ -s "$FIREWALL_NOTE_FILE" ]]; then
    FIREWALL_NOTE="$(cat "$FIREWALL_NOTE_FILE")"
  fi
  rm -f -- "$FIREWALL_NOTE_FILE"
  FIREWALL_NOTE_FILE=""
}

# Chờ Control UI trả lời HTTP để xác nhận Gateway đã sẵn sàng.
verify_gateway() {
  local ok=0 i t0
  # 20 lần đầu chờ 0.5 giây (Gateway thường sẵn sàng sau ~1-2 giây).
  t0="$(now_ms)"
  for i in {1..70}; do
    if curl -fsS --max-time 3 "http://127.0.0.1:${GATEWAY_PORT}/" >/dev/null 2>&1; then
      ok=1
      break
    fi
    if ((i % 15 == 0)); then
      log "INFO" "Đang chờ Control UI phản hồi (lần thử ${i})..."
    fi
    if ((i <= 20)); then sleep 0.5; else sleep 1; fi
  done
  mark_time "Gateway: chờ Control UI" "$t0"
  if ((ok == 0)); then
    gateway_service_diagnostics
    die "Control UI chưa phản hồi sau 60 giây; kiểm tra: openclaw gateway status."
  fi
  log "INFO" "Control UI đã phản hồi: $GATEWAY_URL"

  # Page HTML vẫn tải được dù origin bị chặn; kiểm tra allowlist trong config.
  if [[ "$GATEWAY_BIND" != "loopback" ]]; then
    if gateway_origin_allowed; then
      log "INFO" "Origin ${GATEWAY_URL%/} đã nằm trong gateway.controlUi.allowedOrigins."
    else
      log "WARN" "Thiếu origin ${GATEWAY_URL%/} trong gateway.controlUi.allowedOrigins; Control UI sẽ báo \"Nguồn gốc trình duyệt không được phép\"."
    fi
  fi

  # Kiểm tra thêm qua IP LAN: loopback OK nhưng firewall/security group vẫn chặn.
  if [[ "$GATEWAY_BIND" != "loopback" && "$GATEWAY_HOST" != "127.0.0.1" ]]; then
    if curl -fsS --max-time 5 "http://${GATEWAY_HOST}:${GATEWAY_PORT}/" >/dev/null 2>&1; then
      log "INFO" "Control UI truy cập được qua ${GATEWAY_URL}."
    else
      log "WARN" "Control UI mới phản hồi trên loopback; nhiều khả năng firewall ngoài đang chặn TCP/${GATEWAY_PORT}."
    fi
  fi
}

# ===== 9. Đo thời gian từng bước =====
# Chạy một bước, đo thời gian theo mili-giây và ghi nhận bước lỗi nếu thất bại.
run_step() {
  local name="$1" start code elapsed
  shift
  LAST_STEP="$name"
  start="$(now_ms)"

  if "$@"; then
    elapsed=$(( $(now_ms) - start ))
    STEP_TIMES+=("$name|$elapsed")
    log "INFO" "OK: $name ($(format_duration "$elapsed"))"
  else
    code=$?
    elapsed=$(( $(now_ms) - start ))
    STEP_TIMES+=("$name|$elapsed")
    [[ -n "$LAST_ERROR" ]] || LAST_ERROR="Bước thất bại: $name (exit=$code)"
    log "ERROR" "$name thất bại: exit=$code ($(format_duration "$elapsed"))"
    return "$code"
  fi
}

# Ghi thời gian của bước con vào danh sách Chi tiết mà không đổi LAST_STEP.
mark_time() {
  local name="$1" start="$2"
  STEP_TIMES+=("$name|$(( $(now_ms) - start ))")
}

# ===== 10. Chẩn đoán lỗi và báo cáo =====
# Đọc phiên bản của một lệnh; trả mô tả thay thế nếu không có/lỗi.
ver_or() {
  local name="$1"
  shift
  if command -v "$name" >/dev/null 2>&1; then
    "$@" 2>/dev/null || printf 'không đọc được phiên bản'
  else
    printf 'chưa cài/không có trong PATH'
  fi
}

# Kiểm tra file log có chứa một mẫu lỗi hay không.
log_contains() {
  [[ -r "$LOG_FILE" ]] && LC_ALL=C grep -Eiq -- "$1" "$LOG_FILE"
}

# In gợi ý khắc phục dựa trên các mẫu lỗi phổ biến trong log.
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
EACCES|EPERM|Permission denied|permission denied=>Kiểm tra quyền HOME/state và npm prefix bằng: npm prefix -g. Không chạy cả installer bằng sudo.
ENOSPC|No space left on device|not enough space|insufficient space=>Giải phóng dung lượng trên HOME, npm cache và TMPDIR; kiểm tra bằng: df -h "$HOME" /tmp.
ENOMEM|heap out of memory|JavaScript heap|Killed|exit (code )?137=>Thiếu RAM khi cài; đóng bớt ứng dụng hoặc thêm swap rồi chạy lại.
Could not resolve host|Temporary failure in name resolution|EAI_AGAIN|ENOTFOUND=>Kiểm tra DNS và kết nối tới openclaw.ai, registry.npmjs.org.
ECONNRESET|ETIMEDOUT|network timeout|Failed to connect|Connection timed out|socket hang up=>Kiểm tra Internet, proxy/firewall và npm proxy rồi chạy lại.
certificate problem|CERT_|unable to get local issuer|SSL certificate|TLS (handshake|error)|self.signed certificate|certificate verify=>Kiểm tra ngày giờ hệ thống và cập nhật ca-certificates.
ETARGET|E404|No matching version|notarget=>Phiên bản/tag hoặc npm registry không hợp lệ; kiểm tra: npm view openclaw@latest version.
EINTEGRITY|integrity checksum|checksum.*(failed|mismatch)=>Cache/gói tải về lỗi; chạy npm cache verify rồi thử lại.
Could not get lock|Unable to acquire the dpkg frontend lock|/var/lib/(dpkg|apt)/.*lock|another app is currently holding=>Package manager đang bị khóa; chờ apt/dnf/yum hoàn tất rồi chạy lại.
node-gyp|sharp.*(build|install).*failed|g\+\+.*not found|make.*not found|C\+\+ compiler=>Thiếu build tool; cài build-essential (Debian/Ubuntu) hoặc Development Tools (RPM).
openclaw: command not found|openclaw.*not found in PATH|Không tìm thấy lệnh openclaw=>Thêm npm global bin vào PATH: export PATH="$(npm prefix -g)/bin:$PATH".
SQLite.*(unsafe|unsupported|too old)|WAL-reset=>Node.js liên kết SQLite không tương thích; dùng Node chính thức/NVM hoặc host glibc.
HINTS
  ((found)) || printf 'Gợi ý      : Xem 100 dòng log cuối để xác định nguyên nhân.\n'
}

# Rút gọn "OpenClaw 2026.12.10 (0f68edc)" thành "2026.12.10".
openclaw_version_short() {
  local raw="$1"
  if [[ "$raw" == OpenClaw\ * ]]; then
    raw="${raw#OpenClaw }"
    printf '%s' "${raw%% *}"
    return 0
  fi
  printf '%s' "$raw"
}

# In báo cáo cuối: trạng thái, phiên bản, thời gian, log và chẩn đoán.
print_summary() {
  local code="$1" status item oc_ver oc_note=""
  if ((code == 0)); then status="THÀNH CÔNG"; else status="THẤT BẠI (exit=$code)"; fi

  oc_ver="$(openclaw_version_short "${OPENCLAW_VERSION_FULL:-$(ver_or openclaw openclaw --version)}")"
  if [[ -n "$OPENCLAW_LATEST" && "$OPENCLAW_LATEST" != "không kiểm tra được" ]]; then
    if [[ "$oc_ver" == "$OPENCLAW_LATEST" ]]; then
      oc_note=" (mới nhất)"
    else
      oc_note=" (mới nhất: $OPENCLAW_LATEST)"
    fi
  fi

  printf '\n%s\n' '=========== KẾT QUẢ CÀI ĐẶT (OpenClaw) ==========='
  printf 'Trạng thái : %s\n' "$status"
  printf 'Hệ điều hành: %s (%s)\n' "$(os_name)" "$(uname -m)"
  printf 'Node.js    : %s\n' "${NODE_VERSION_FULL:-$(ver_or node node --version)}"
  printf 'npm        : %s\n' "${NPM_VERSION_FULL:-$(ver_or npm npm --version)}"
  printf 'OpenClaw   : %s%s\n' "$oc_ver" "$oc_note"
  # URL, tài khoản, mật khẩu và file credentials đặt liền nhau để dễ lấy tự động.
  [[ -z "$GATEWAY_URL" ]] || printf 'Control UI : %s\n' "$GATEWAY_URL"
  if ((code == 0)); then
    printf 'Tài khoản  : Gateway operator\n'
    [[ -z "$GATEWAY_SECRET" ]] || printf 'Mật khẩu   : %s\n' "$GATEWAY_SECRET"
    [[ -z "$GATEWAY_CREDENTIAL_FILE" ]] ||
      printf 'Lưu tại    : %s\n' "$GATEWAY_CREDENTIAL_FILE"
  fi
  printf 'HTTP port  : %s\n' "$GATEWAY_PORT"
  [[ -z "$FIREWALL_NOTE" ]] || printf 'Firewall   : %s\n' "$FIREWALL_NOTE"
  printf 'Thời gian  : %s\n' "$(format_duration "$(( $(now_ms) - STARTED_AT ))")"
  if ((code == 0)); then
    # Chỉ giữ hướng dẫn truy cập và duyệt thiết bị; bỏ phần bảo mật/lưu ý cho gọn.
    if [[ "$GATEWAY_BIND" == loopback ]]; then
      printf 'Truy cập   : ssh -N -L %s:127.0.0.1:%s user@server\n' \
        "$GATEWAY_PORT" "$GATEWAY_PORT"
    else
      printf 'Ghép nối   : lần đầu mở UI, chạy: openclaw devices approve --latest\n'
    fi
  fi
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
    printf 'Xem log    : tail -n 100 %q\n' "$LOG_FILE"
    print_failure_diagnosis
    if [[ -r "$LOG_FILE" ]]; then
      printf 'Log cuối   :\n'
      tail -n 20 "$LOG_FILE" | sed 's/^/  /'
    fi
  fi
  printf '%s\n' '=================================================='
}

# ===== 11. Trap và luồng chính =====
# Trap ERR: chỉ lưu/log lỗi đầu tiên; bỏ qua nếu die() đã ghi nguyên nhân.
on_error() {
  [[ -z "$LAST_ERROR" ]] || return 0
  LAST_ERROR="exit=$1 tại dòng $2: $3"
  log "ERROR" "Lỗi tại dòng $2, exit=$1: $3"
}

# Trap EXIT: in báo cáo, dọn thư mục tạm và giữ nguyên mã thoát.
on_exit() {
  local code=$?
  set +e
  trap - ERR EXIT
  # Dừng tiến trình tải/lookup còn chạy và xoá file tạm của chúng.
  [[ -z "$DOWNLOAD_PID" ]] || kill "$DOWNLOAD_PID" 2>/dev/null || true
  [[ -z "$LATEST_PID" ]] || kill "$LATEST_PID" 2>/dev/null || true
  [[ -z "$LATEST_LOG" || ! -f "$LATEST_LOG" ]] || rm -f -- "$LATEST_LOG"
  wait_firewall_async
  refresh_path
  print_summary "$code"
  [[ -z "$WORK_DIR" || ! -d "$WORK_DIR" ]] || rm -rf -- "$WORK_DIR"
  exit "$code"
}

# Luồng chính: log → preflight → curl → Node → tải → cài → xác minh.
main() {
  [[ -n "${HOME:-}" ]] || {
    printf 'Lỗi: HOME chưa được thiết lập.\n' >&2
    exit 1
  }

  init_logging
  trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
  trap on_exit EXIT

  log "INFO" "OpenClaw $TARGET_VERSION trên $(os_name) ($(uname -m))"
  log "INFO" "Log: $LOG_FILE"
  [[ "$(uname -s)" == Linux ]] || die "Script chỉ hỗ trợ Linux."
  [[ "$EUID" -ne 0 ]] || log "WARN" "Đang chạy bằng root; OpenClaw sẽ cài cho tài khoản root."

  run_step "Kiểm tra môi trường" preflight_environment
  run_step "Chuẩn bị curl" install_curl
  # Tối ưu: tải installer ở nền ngay từ đây, song song với kiểm tra Node.js.
  run_step "Bắt đầu tải installer" start_installer_download
  run_step "Kiểm tra Node.js" ensure_secure_node
  start_latest_lookup
  run_step "Tải installer OpenClaw" download_installer
  run_step "Cài OpenClaw" install_openclaw

  refresh_path
  run_step "Xác minh Node.js" verify_node
  run_step "Xác minh OpenClaw" verify_openclaw
  run_step "Cấu hình Control UI" configure_gateway
  run_step "Lưu thông tin Control UI" write_gateway_credentials
  # Firewall chạy nền song song với cài/khởi động/kiểm tra Gateway.
  start_firewall_async
  run_step "Cài Gateway service" install_gateway_service
  run_step "Khởi động Gateway" start_gateway_service
  run_step "Xác minh Gateway" verify_gateway
  wait_firewall_async
}

main
