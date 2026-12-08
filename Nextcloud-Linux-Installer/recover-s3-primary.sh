#!/usr/bin/env bash
#
# Khôi phục dữ liệu từ bucket S3 Primary của Nextcloud khi đã mất database.
#
# Cách hoạt động:
#   - Liệt kê toàn bộ object trong bucket.
#   - Đọc metadata x-amz-meta-original-path / original-storage / mimetype mà
#     Nextcloud ghi kèm mỗi object (nếu bản Nextcloud có hỗ trợ).
#   - Dựng lại cây thư mục và tải object về đĩa.
#   - Object không có metadata được đưa vào _unnamed/ với tên urn:oid.
#
# Mặc định chỉ liệt kê (inventory). Chỉ tải khi truyền --download.
#
# Ví dụ:
#   NEXTCLOUD_S3_BUCKET='ngobao-nextcloud-s3-primary' \
#   NEXTCLOUD_S3_ACCESS_KEY='...' \
#   NEXTCLOUD_S3_SECRET_KEY='...' \
#   NEXTCLOUD_S3_HOSTNAME='s3-hn1-api.longvan.vn' \
#   NEXTCLOUD_S3_PATH_STYLE='true' \
#   ./recover-s3-primary.sh --inventory
#
#   ... ./recover-s3-primary.sh --download --output ~/nextcloud-recovered
#

set -Eeuo pipefail

BUCKET="${NEXTCLOUD_S3_BUCKET:-}"
ACCESS_KEY="${NEXTCLOUD_S3_ACCESS_KEY:-}"
SECRET_KEY="${NEXTCLOUD_S3_SECRET_KEY:-}"
HOSTNAME="${NEXTCLOUD_S3_HOSTNAME:-}"
REGION="${NEXTCLOUD_S3_REGION:-eu-west-1}"
PORT="${NEXTCLOUD_S3_PORT:-}"
USE_SSL="${NEXTCLOUD_S3_USE_SSL:-true}"
PATH_STYLE="${NEXTCLOUD_S3_PATH_STYLE:-false}"
SIGNATURE="${NEXTCLOUD_S3_SIGNATURE:-v4}"

MODE="inventory"
OUTPUT_DIR="./nextcloud-recovered"
LIMIT=0
DRY_RUN=0
TMP_DIR=""
MANIFEST=""
TOTAL=0
DONE=0
SKIPPED=0
FAILED=0

usage() {
  cat <<EOF
Sử dụng:
  ${0##*/} [--inventory | --download] [tùy chọn]

Mặc định: --inventory (chỉ liệt kê, không tải).

Tùy chọn:
  --inventory         Chỉ tạo manifest CSV, không tải object
  --download          Tải object và dựng lại cây thư mục
  --output <dir>      Thư mục nhận dữ liệu (mặc định: $OUTPUT_DIR)
  --limit <n>         Chỉ xử lý n tối đa n object (để thử trước)
  --dry-run           Với --download: in việc sẽ làm, không tải
  -h, --help          Hiện trợ giúp

Biến môi trường:
  NEXTCLOUD_S3_BUCKET, NEXTCLOUD_S3_ACCESS_KEY, NEXTCLOUD_S3_SECRET_KEY
  NEXTCLOUD_S3_HOSTNAME, NEXTCLOUD_S3_REGION, NEXTCLOUD_S3_PORT
  NEXTCLOUD_S3_USE_SSL, NEXTCLOUD_S3_PATH_STYLE, NEXTCLOUD_S3_SIGNATURE

Yêu cầu: aws CLI v2, python3.
EOF
}

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --inventory) MODE="inventory" ;;
      --download) MODE="download" ;;
      --output)
        shift
        [[ $# -gt 0 ]] || die "--output cần giá trị."
        OUTPUT_DIR="$1"
        ;;
      --limit)
        shift
        [[ "${1:-}" =~ ^[0-9]+$ ]] || die "--limit cần số."
        LIMIT=$((10#$1))
        ;;
      --dry-run) DRY_RUN=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "Tham số không hợp lệ: $1" ;;
    esac
    shift
  done
}

validate() {
  [[ -n "$BUCKET" ]] || die "Thiếu NEXTCLOUD_S3_BUCKET."
  [[ -n "$ACCESS_KEY" && -n "$SECRET_KEY" ]] ||
    die "Thiếu NEXTCLOUD_S3_ACCESS_KEY / NEXTCLOUD_S3_SECRET_KEY."
  command -v aws >/dev/null 2>&1 || die "Cần cài aws CLI v2."
  command -v python3 >/dev/null 2>&1 || die "Cần python3."

  if [[ -n "$HOSTNAME" && "$HOSTNAME" =~ ^https?:// ]]; then
    die "NEXTCLOUD_S3_HOSTNAME chỉ nhận hostname, không kèm scheme."
  fi
  case "$USE_SSL" in true | false) ;; *) die "NEXTCLOUD_S3_USE_SSL phải là true/false." ;; esac
  case "$PATH_STYLE" in true | false) ;; *) die "NEXTCLOUD_S3_PATH_STYLE phải là true/false." ;; esac
  case "$SIGNATURE" in v2 | v4) ;; *) die "NEXTCLOUD_S3_SIGNATURE phải là v2/v4." ;; esac
}

setup_aws() {
  export AWS_ACCESS_KEY_ID="$ACCESS_KEY"
  export AWS_SECRET_ACCESS_KEY="$SECRET_KEY"
  export AWS_DEFAULT_REGION="$REGION"
  export AWS_PAGER=""

  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/nc-recover.XXXXXX")"
  trap 'rm -rf "$TMP_DIR"' EXIT

  # Cấu hình tạm để không ghi vào ~/.aws của người dùng.
  local config="$TMP_DIR/aws-config"
  {
    printf '[default]\n'
    printf 's3 =\n'
    if [[ "$PATH_STYLE" == "true" ]]; then
      printf '    addressing_style = path\n'
    fi
    if [[ "$SIGNATURE" == "v2" ]]; then
      printf '    signature_version = s3v2\n'
    fi
  } >"$config"
  export AWS_CONFIG_FILE="$config"
}

aws_args() {
  AWS_ARGS=()
  if [[ -n "$HOSTNAME" ]]; then
    local scheme="https"
    [[ "$USE_SSL" == "false" ]] && scheme="http"
    local port="${PORT:-443}"
    [[ "$USE_SSL" == "false" && -z "$PORT" ]] && port=80
    AWS_ARGS+=(--endpoint-url "${scheme}://${HOSTNAME}:${port}")
  fi
  AWS_ARGS+=(--region "$REGION")
  return 0
}

# In mỗi key một dòng. Key của Primary luôn là urn:oid:<id> nên an toàn.
list_keys() {
  aws "${AWS_ARGS[@]}" s3api list-objects-v2 \
    --bucket "$BUCKET" --output json |
    python3 -c '
import json, sys
data = json.load(sys.stdin)
for item in data.get("Contents") or []:
    key = item.get("Key", "")
    if key:
        print(key)
'
}

# In: size, content-type, storage-class, original-path, original-storage
object_info() {
  local key="$1"
  aws "${AWS_ARGS[@]}" s3api head-object \
    --bucket "$BUCKET" --key "$key" --output json 2>>"$TMP_DIR/object-errors.log" |
    python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    print("\t\t\t\t")
    sys.exit(0)
meta = data.get("Metadata") or {}
def clean(value):
    return str(value or "").replace("\t", " ").replace("\n", " ").replace("\r", " ")
fields = [
    data.get("ContentLength", ""),
    data.get("ContentType", ""),
    data.get("StorageClass", ""),
    meta.get("original-path") or meta.get("original_path") or "",
    meta.get("original-storage") or meta.get("original_storage") or "",
]
print("\t".join(clean(value) for value in fields))
' 2>>"$TMP_DIR/object-errors.log" || printf '\t\t\t\t\n'
}

ext_for_type() {
  case "${1,,}" in
    application/pdf) printf '.pdf' ;;
    application/zip) printf '.zip' ;;
    application/gzip) printf '.gz' ;;
    application/json) printf '.json' ;;
    application/xml | text/xml) printf '.xml' ;;
    text/plain) printf '.txt' ;;
    text/html) printf '.html' ;;
    text/csv) printf '.csv' ;;
    text/markdown) printf '.md' ;;
    image/jpeg) printf '.jpg' ;;
    image/png) printf '.png' ;;
    image/gif) printf '.gif' ;;
    image/webp) printf '.webp' ;;
    image/svg+xml) printf '.svg' ;;
    video/mp4) printf '.mp4' ;;
    audio/mpeg) printf '.mp3' ;;
    application/vnd.openxmlformats-officedocument.wordprocessingml.document) printf '.docx' ;;
    application/vnd.openxmlformats-officedocument.spreadsheetml.sheet) printf '.xlsx' ;;
    application/vnd.openxmlformats-officedocument.presentationml.presentation) printf '.pptx' ;;
    application/msword) printf '.doc' ;;
    application/vnd.ms-excel) printf '.xls' ;;
    *) printf '' ;;
  esac
}

# Làm sạch đường dẫn tương đối lấy từ metadata.
safe_relpath() {
  local path="$1"
  path="${path#/}"
  path="${path//$'\t'/ }"
  path="${path//$'\n'/ }"
  path="${path//$'\r'/ }"
  path="$(printf '%s' "$path" | awk -F/ '{
    out = ""
    for (i = 1; i <= NF; i++) {
      part = $i
      if (part == "" || part == "." || part == "..") continue
      out = (out == "" ? part : out "/" part)
    }
    print out
  }')"
  printf '%s' "$path"
}

build_dest() {
  local key="$1" orig_path="$2" orig_storage="$3" content_type="$4"
  local user="_shared" rel ext base name n

  if [[ -n "$orig_storage" ]]; then
    case "$orig_storage" in
      object::user:*) user="${orig_storage#object::user:}" ;;
      *) user="_shared" ;;
    esac
  fi

  rel="$(safe_relpath "$orig_path")"
  if [[ -n "$rel" ]]; then
    # Bỏ tiền tố files/ để cây thư mục giống thư mục Files của user.
    if [[ "$rel" == files/* ]]; then
      rel="${rel#files/}"
    fi
    printf '%s/%s/%s' "$OUTPUT_DIR" "$user" "$rel"
    return
  fi

  base="${key##*:}"
  ext="$(ext_for_type "$content_type")"
  name="${base:-object}${ext}"
  [[ -n "${base:-}" ]] || name="object${ext}"
  printf '%s/_unnamed/%s' "$OUTPUT_DIR" "$name"
}

download_one() {
  local key="$1" dest="$2" expected_size="$3"
  local dest_dir actual

  dest_dir="$(dirname "$dest")"
  mkdir -p "$dest_dir"

  # Tránh ghi đè nếu có nhiều object cùng đường dẫn gốc.
  local candidate="$dest" n=1
  while [[ -e "$candidate" ]]; do
    candidate="${dest}.dup${n}"
    n=$((n + 1))
  done

  if ((DRY_RUN)); then
    log "Sẽ tải: $key -> $candidate"
    return 0
  fi

  if ! aws "${AWS_ARGS[@]}" s3api get-object \
    --bucket "$BUCKET" --key "$key" "$candidate" --output json >/dev/null 2>"$TMP_DIR/err"; then
    log "WARN: không tải được $key: $(tr '\n' ' ' <"$TMP_DIR/err" | cut -c1-200)"
    rm -f "$candidate"
    return 1
  fi

  actual="$(stat -c '%s' "$candidate" 2>/dev/null || wc -c <"$candidate")"
  if [[ -n "$expected_size" && "$actual" != "$expected_size" ]]; then
    log "WARN: kích thước lệch $key (mong đợi $expected_size, nhận $actual)"
  fi
  return 0
}

main() {
  parse_args "$@"
  validate
  setup_aws
  aws_args

  local keys_file="$TMP_DIR/keys.txt"
  local list_errors="$TMP_DIR/list-errors.log"
  log "Liệt kê object trong bucket: $BUCKET"
  if ! list_keys >"$keys_file" 2>"$list_errors"; then
    die "Không liệt kê được bucket: $(head -n 3 "$list_errors" | tr '\n' ' ' | cut -c1-500)"
  fi
  TOTAL="$(wc -l <"$keys_file" | tr -d ' ')"
  [[ "$TOTAL" -gt 0 ]] || die "Bucket không có object nào."

  if ((LIMIT > 0 && LIMIT < TOTAL)); then
    TOTAL="$LIMIT"
  fi
  log "Tìm thấy $TOTAL object sẽ xử lý."

  mkdir -p "$OUTPUT_DIR"
  MANIFEST="$OUTPUT_DIR/manifest.csv"
  printf 'key,size,content_type,storage_class,original_storage,original_path,restored_to\n' >"$MANIFEST"

  local key size ctype sclass opath ostorage dest
  while IFS= read -r key; do
    key="${key%$'\r'}"
    ((LIMIT > 0 && DONE >= LIMIT)) && break
    DONE=$((DONE + 1))

    IFS=$'\t' read -r size ctype sclass opath ostorage <<<"$(object_info "$key")"
    dest="$(build_dest "$key" "$opath" "$ostorage" "$ctype")"

    printf '"%s",%s,"%s","%s","%s","%s","%s"\n' \
      "$key" "${size:-0}" "$ctype" "$sclass" "$ostorage" "$opath" "$dest" >>"$MANIFEST"

    log "[$DONE/$TOTAL] $key -> ${dest#"$OUTPUT_DIR"/}"

    if [[ "$MODE" == "download" ]]; then
      if download_one "$key" "$dest" "$size"; then
        :
      else
        FAILED=$((FAILED + 1))
      fi
    else
      SKIPPED=$((SKIPPED + 1))
    fi
  done <"$keys_file"

  if [[ -s "$TMP_DIR/object-errors.log" ]]; then
    log "WARN" "Một số object không đọc được metadata ($(grep -c . "$TMP_DIR/object-errors.log") dòng lỗi)."
    tail -n 3 "$TMP_DIR/object-errors.log" | sed 's/^/  /'
  fi

  printf '\n=== KẾT QUẢ ===\n'
  printf 'Bucket      : %s\n' "$BUCKET"
  printf 'Object      : %s\n' "$DONE"
  printf 'Manifest    : %s\n' "$MANIFEST"
  if [[ "$MODE" == "download" ]]; then
    if ((DRY_RUN)); then
      printf 'Chế độ      : dry-run, chưa tải file\n'
    else
      printf 'Đã tải      : %s\n' "$((DONE - FAILED))"
      printf 'Lỗi         : %s\n' "$FAILED"
      printf 'Thư mục     : %s\n' "$OUTPUT_DIR"
    fi
    printf '\nLưu ý: tên/thư mục dựa trên metadata do Nextcloud ghi lúc upload.\n'
    printf 'File đổi tên sau đó có thể còn đường dẫn cũ; file không có metadata\n'
    printf 'nằm trong _unnamed/ dưới tên urn:oid.\n'
  else
    printf 'Chế độ      : chỉ liệt kê (dùng --download để tải)\n'
  fi
}

main "$@"
