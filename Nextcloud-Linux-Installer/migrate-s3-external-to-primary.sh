#!/usr/bin/env bash
#
# Chuyển instance Nextcloud hiện tại từ local primary + S3 External
# sang S3 Primary Storage.
#
# Mặc định chỉ kiểm tra. Chỉ thực hiện khi truyền --apply --yes.
# Mount global /S3 được chép vào thư mục /S3 của user sở hữu dữ liệu.
# Object nguồn S3 External không bị xóa.
#
# Ví dụ:
#   sudo NEXTCLOUD_S3_BUCKET=... \
#     NEXTCLOUD_S3_ACCESS_KEY=... \
#     NEXTCLOUD_S3_SECRET_KEY=... \
#     NEXTCLOUD_S3_HOSTNAME=s3.example.com \
#     NEXTCLOUD_S3_REGION=HN \
#     NEXTCLOUD_S3_PATH_STYLE=true \
#     NEXTCLOUD_MIGRATION_OWNER_USER=admin \
#     ./migrate-s3-external-to-primary.sh --apply --yes
#

set -Eeuo pipefail

STARTED_AT="$(date +%s%3N 2>/dev/null || date +%s000)"
CONFIG_PHP="${NEXTCLOUD_CONFIG_PHP:-/var/snap/nextcloud/current/nextcloud/config/config.php}"
DATA_DIR="${NEXTCLOUD_DATA_DIR:-/var/snap/nextcloud/common/nextcloud/data}"
MOUNT_POINT="${NEXTCLOUD_S3_MOUNT:-/S3}"
OWNER_USER="${NEXTCLOUD_MIGRATION_OWNER_USER:-admin}"
OBJECT_PREFIX="${NEXTCLOUD_S3_OBJECT_PREFIX:-urn:oid:}"
BACKUP_DIR="${NEXTCLOUD_MIGRATION_BACKUP_DIR:-$HOME/nextcloud-s3-migration-backup-$(date '+%Y%m%d-%H%M%S')}"
SNAP_COMMON="${NEXTCLOUD_SNAP_COMMON:-/var/snap/nextcloud/common}"
SNAP_PHP="${NEXTCLOUD_SNAP_PHP:-/snap/nextcloud/current/bin/run-php}"
LOG_FILE=""
HELPER=""
CONFIG_BACKUP=""
CONFIG_MODIFIED=0
MAINTENANCE_ON=0
MIGRATION_STARTED=0
APPLY=0
ASSUME_YES=0

S3_BUCKET="${NEXTCLOUD_S3_BUCKET:-}"
S3_KEY="${NEXTCLOUD_S3_ACCESS_KEY:-}"
S3_SECRET="${NEXTCLOUD_S3_SECRET_KEY:-}"
S3_HOSTNAME="${NEXTCLOUD_S3_HOSTNAME:-}"
S3_REGION="${NEXTCLOUD_S3_REGION:-}"
S3_PORT="${NEXTCLOUD_S3_PORT:-}"
S3_USE_SSL="${NEXTCLOUD_S3_USE_SSL:-true}"
S3_PATH_STYLE="${NEXTCLOUD_S3_PATH_STYLE:-true}"
S3_AUTOCREATE="${NEXTCLOUD_S3_AUTOCREATE:-false}"
S3_SIGNATURE="${NEXTCLOUD_S3_SIGNATURE:-v4}"

usage() {
  cat <<'USAGE'
Usage:
  migrate-s3-external-to-primary.sh [--dry-run]
  migrate-s3-external-to-primary.sh --apply --yes

Options:
  --dry-run     Chỉ kiểm tra instance, mount và cấu hình đích (mặc định)
  --apply       Thực hiện chuyển đổi
  --yes         Xác nhận không tương tác
  -h, --help    Hiển thị trợ giúp

Biến bắt buộc khi --apply:
  NEXTCLOUD_S3_BUCKET
  NEXTCLOUD_S3_ACCESS_KEY
  NEXTCLOUD_S3_SECRET_KEY

Biến thường dùng:
  NEXTCLOUD_MIGRATION_OWNER_USER=admin
  NEXTCLOUD_S3_MOUNT=/S3
  NEXTCLOUD_S3_OBJECT_PREFIX=urn:oid:
  NEXTCLOUD_MIGRATION_BACKUP_DIR=/path/to/backup
USAGE
}

now_ms() {
  date +%s%3N 2>/dev/null || date +%s000
}

format_duration() {
  local ms="$1" tenths
  if ((ms < 1000)); then
    printf '%sms' "$ms"
  else
    tenths=$(( (ms + 50) / 100 ))
    printf '%d.%ds' "$((tenths / 10))" "$((tenths % 10))"
  fi
}

log() {
  local level="$1"
  shift
  printf '[%s] [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$*"
}

die() {
  log "ERROR" "$*"
  exit 1
}

as_root() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

php_escape() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\'/\\\'}"
  printf '%s' "$value"
}

normalize_bool() {
  case "${1,,}" in
    1 | true | yes | on) printf 'true' ;;
    0 | false | no | off) printf 'false' ;;
    *) return 1 ;;
  esac
}

validate_bucket() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] &&
    [[ "$1" != *".."* ]] &&
    [[ ! "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

validate_config() {
  [[ -n "$S3_BUCKET" && -n "$S3_KEY" && -n "$S3_SECRET" ]] ||
    die "Cần NEXTCLOUD_S3_BUCKET, NEXTCLOUD_S3_ACCESS_KEY và NEXTCLOUD_S3_SECRET_KEY."
  validate_bucket "$S3_BUCKET" ||
    die "Tên bucket không hợp lệ: $S3_BUCKET."
  if [[ -n "$S3_HOSTNAME" ]]; then
    [[ "$S3_HOSTNAME" != http://* && "$S3_HOSTNAME" != https://* &&
      "$S3_HOSTNAME" != */* ]] ||
      die "NEXTCLOUD_S3_HOSTNAME chỉ nhận hostname, không kèm scheme/đường dẫn."
    [[ "$S3_HOSTNAME" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] ||
      die "NEXTCLOUD_S3_HOSTNAME không hợp lệ."
  fi
  [[ "$S3_PORT" == "" || "$S3_PORT" =~ ^[0-9]+$ ]] ||
    die "NEXTCLOUD_S3_PORT phải là số."
  if [[ -n "$S3_PORT" ]]; then
    ((10#$S3_PORT >= 1 && 10#$S3_PORT <= 65535)) ||
      die "NEXTCLOUD_S3_PORT phải trong khoảng 1-65535."
  fi
  S3_USE_SSL="$(normalize_bool "$S3_USE_SSL")" ||
    die "NEXTCLOUD_S3_USE_SSL không hợp lệ."
  S3_PATH_STYLE="$(normalize_bool "$S3_PATH_STYLE")" ||
    die "NEXTCLOUD_S3_PATH_STYLE không hợp lệ."
  S3_AUTOCREATE="$(normalize_bool "$S3_AUTOCREATE")" ||
    die "NEXTCLOUD_S3_AUTOCREATE không hợp lệ."
  case "${S3_SIGNATURE,,}" in
    v2 | 2) S3_SIGNATURE="v2" ;;
    v4 | 4 | latest) S3_SIGNATURE="v4" ;;
    *) die "NEXTCLOUD_S3_SIGNATURE chỉ nhận v2 hoặc v4." ;;
  esac
  [[ -n "$OBJECT_PREFIX" && "$OBJECT_PREFIX" != /* &&
    "$OBJECT_PREFIX" != *".."* &&
    "$OBJECT_PREFIX" =~ ^[A-Za-z0-9._-][A-Za-z0-9._:/-]*$ ]] ||
    die "NEXTCLOUD_S3_OBJECT_PREFIX không hợp lệ."
}

init_logging() {
  local dir
  if [[ "$EUID" -eq 0 ]]; then
    dir="/var/log/nextcloud-s3-migration"
  else
    dir="${XDG_STATE_HOME:-$HOME/.local/state}/nextcloud-s3-migration"
  fi
  umask 077
  mkdir -p "$dir" || die "Không tạo được thư mục log: $dir"
  LOG_FILE="$dir/migrate-$(date '+%Y%m%d-%H%M%S')-$$.log"
  touch "$LOG_FILE" || die "Không tạo được file log: $LOG_FILE"
  exec > >(tee -a "$LOG_FILE") 2>&1
}

snap_installed() {
  command -v snap >/dev/null 2>&1 &&
    snap list nextcloud >/dev/null 2>&1
}

occ() {
  as_root nextcloud.occ "$@"
}

preflight() {
  local status mounts
  snap_installed || die "Chưa cài Nextcloud Snap."
  as_root test -s "$CONFIG_PHP" || die "Không tìm thấy config.php: $CONFIG_PHP"
  status="$(occ status)" || die "Không đọc được trạng thái Nextcloud."
  grep -q 'installed: true' <<<"$status" ||
    die "Nextcloud chưa ở trạng thái installed: true."
  grep -q "'objectstore'" "$CONFIG_PHP" &&
    die "config.php đã có objectstore; instance có thể đã dùng S3 Primary."
  [[ -d "$DATA_DIR" ]] || die "Không tìm thấy data directory: $DATA_DIR"
  [[ "$MOUNT_POINT" =~ ^/[A-Za-z0-9._/-]+$ && "$MOUNT_POINT" != "/" &&
    "$MOUNT_POINT" != *".."* ]] ||
    die "NEXTCLOUD_S3_MOUNT không hợp lệ."
  grep -q "'files_external'" "$CONFIG_PHP" ||
    log "WARN" "Không thấy chuỗi files_external trong config.php; vẫn tiếp tục kiểm tra mount."
  mounts="$(occ files_external:list 2>/dev/null || true)"
  grep -qF -- "$MOUNT_POINT" <<<"$mounts" ||
    die "Không tìm thấy S3 External mount tại $MOUNT_POINT."
}

prompt_missing_config() {
  [[ "$APPLY" -eq 1 ]] || return 0
  [[ -n "$S3_BUCKET" ]] || read -r -p "S3 Primary bucket: " S3_BUCKET
  [[ -n "$S3_KEY" ]] || read -r -p "S3 Primary Access Key ID: " S3_KEY
  [[ -n "$S3_SECRET" ]] || read -r -p "S3 Primary Secret Access Key: " S3_SECRET
  if [[ -z "$S3_HOSTNAME" ]]; then
    read -r -p "S3 endpoint hostname (Enter nếu Amazon): " S3_HOSTNAME
  fi
  if [[ -z "$S3_REGION" ]]; then
    read -r -p "S3 region (có thể bỏ trống): " S3_REGION
  fi
  if [[ -z "$S3_PORT" ]]; then
    S3_PORT="443"
  fi
}

build_objectstore_block() {
  printf '%s\n' \
    "  'objectstore' => [" \
    "    'class' => '\\\\OC\\\\Files\\\\ObjectStore\\\\S3'," \
    "    'arguments' => [" \
    "      'bucket' => '$(php_escape "$S3_BUCKET")'," \
    "      'key' => '$(php_escape "$S3_KEY")'," \
    "      'secret' => '$(php_escape "$S3_SECRET")'," \
    "      'objectPrefix' => '$(php_escape "$OBJECT_PREFIX")',"
  [[ -n "$S3_HOSTNAME" ]] &&
    printf "      'hostname' => '%s',\n" "$(php_escape "$S3_HOSTNAME")"
  [[ -n "$S3_REGION" ]] &&
    printf "      'region' => '%s',\n" "$(php_escape "$S3_REGION")"
  [[ -n "$S3_PORT" ]] &&
    printf "      'port' => %s,\n" "$S3_PORT"
  [[ "$S3_SIGNATURE" == v2 ]] &&
    printf "      'legacy_auth' => true,\n"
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

backup_instance() {
  mkdir -p "$BACKUP_DIR" || die "Không tạo được backup directory: $BACKUP_DIR"
  CONFIG_BACKUP="$BACKUP_DIR/config.php"
  as_root cp -p "$CONFIG_PHP" "$CONFIG_BACKUP" ||
    die "Không backup được config.php."
  log "INFO" "Đang export database và dữ liệu Nextcloud vào: $BACKUP_DIR"
  if ! as_root sh -c 'cd "$1" && nextcloud.export' sh "$BACKUP_DIR" \
    >"$BACKUP_DIR/nextcloud-export.log" 2>&1; then
    die "nextcloud.export thất bại; chưa thay đổi instance. Xem $BACKUP_DIR/nextcloud-export.log"
  fi
  log "INFO" "Backup hoàn tất: $BACKUP_DIR"
}

write_objectstore() {
  local block tmp edited
  block="$(build_objectstore_block)"
  tmp="$(mktemp)"
  edited="$(mktemp)"
  as_root cat "$CONFIG_PHP" >"$tmp" ||
    die "Không đọc được config.php."
  if ! BLOCK="$block" awk '
    /^\);[[:space:]]*$/ && !done { print ENVIRON["BLOCK"]; done = 1 }
    { print }
    END { if (!done) exit 3 }
  ' "$tmp" >"$edited"; then
    rm -f "$tmp" "$edited"
    die "Không chèn được objectstore vào config.php."
  fi
  CONFIG_MODIFIED=1
  as_root tee "$CONFIG_PHP" >/dev/null <"$edited" ||
    {
      rm -f "$tmp" "$edited"
      die "Không ghi được objectstore vào config.php."
    }
  rm -f "$tmp" "$edited"
}

create_helper() {
  HELPER="$(as_root mktemp "$SNAP_COMMON/nextcloud-s3-migration.XXXXXX.php")" ||
    die "Không tạo được PHP migration helper."
  as_root chmod 644 "$HELPER"
  as_root tee "$HELPER" >/dev/null <<'PHP'
<?php
declare(strict_types=1);

define('OC_CONSOLE', 1);
require_once '/snap/nextcloud/current/htdocs/lib/base.php';

$phase = getenv('NC_MIGRATION_PHASE') ?: 'check';
$mountName = trim((string)(getenv('NC_MIGRATION_MOUNT') ?: '/S3'), '/');
$owner = (string)(getenv('NC_MIGRATION_OWNER') ?: 'admin');
$localMount = trim((string)(getenv('NC_MIGRATION_LOCAL_MOUNT') ?: '__nextcloud_s3_local'), '/');
$stagingName = trim((string)(getenv('NC_MIGRATION_STAGING') ?: '.s3-primary-migration'), '/');
$dataDir = rtrim((string)(getenv('NC_MIGRATION_DATA_DIR') ?: '/var/snap/nextcloud/common/nextcloud/data'), '/');
$dirs = ['files', 'files_versions', 'files_trashbin', 'uploads'];

function say(string $message): void {
    fwrite(STDOUT, $message . PHP_EOL);
}

function fail(string $message): never {
    fwrite(STDERR, $message . PHP_EOL);
    exit(1);
}

function childTarget(\OCP\Files\Folder $folder, string $name): string {
    return rtrim($folder->getPath(), '/') . '/' . $name;
}

function ensureFolder(\OCP\Files\Folder $parent, string $name): \OCP\Files\Folder {
    if ($parent->nodeExists($name)) {
        $node = $parent->get($name);
        if (!$node instanceof \OCP\Files\Folder) {
            fail('Đích đã tồn tại nhưng không phải thư mục: ' . $childTarget($parent, $name));
        }
        return $node;
    }
    return $parent->newFolder($name);
}

function moveChildren(
    \OCP\Files\Folder $source,
    \OCP\Files\Folder $target,
    bool $execute,
    string $label
): int {
    $count = 0;
    foreach ($source->getDirectoryListing() as $node) {
        $name = $node->getName();
        if ($target->nodeExists($name)) {
            fail("Xung đột file/thư mục tại {$label}/{$name}; dừng để không ghi đè.");
        }
        if ($execute) {
            $node->move(childTarget($target, $name));
        }
        $count++;
        say(($execute ? 'Đã chuyển: ' : 'Sẽ chuyển: ') . "{$label}/{$name}");
    }
    return $count;
}

function copyChildren(
    \OCP\Files\Folder $source,
    \OCP\Files\Folder $target,
    bool $execute,
    string $label
): int {
    $count = 0;
    foreach ($source->getDirectoryListing() as $node) {
        $name = $node->getName();
        if ($target->nodeExists($name)) {
            fail("Xung đột file/thư mục tại {$label}/{$name}; dừng để không ghi đè.");
        }
        if ($execute) {
            $copied = $node->copy(childTarget($target, $name));
            try {
                $copied->touch($node->getMTime());
            } catch (\Throwable) {
                // Nội dung đã copy; mtime không làm hỏng migration.
            }
        }
        $count++;
        say(($execute ? 'Đã chép: ' : 'Sẽ chép: ') . "{$label}/{$name}");
    }
    return $count;
}

$server = \OC::$server;
$root = $server->get(\OCP\Files\IRootFolder::class);
$users = $server->get(\OCP\IUserManager::class);
$mountManager = \OC\Files\Filesystem::getMountManager();

if ($phase === 'finalize') {
    try {
        $ownerFolder = $root->getUserFolder($owner);
        if ($ownerFolder->nodeExists($mountName)) {
            fail('Đích /' . $mountName . ' đã tồn tại sau khi xóa external mount.');
        }
        if (!$ownerFolder->nodeExists($stagingName)) {
            fail('Không thấy thư mục staging: ' . $stagingName);
        }
        $ownerFolder->get($stagingName)->move(childTarget($ownerFolder, $mountName));
        say('FINALIZE_DONE');
        exit(0);
    } catch (\Throwable $e) {
        fail('Không hoàn tất thư mục /' . $mountName . ': ' . $e->getMessage());
    }
}

try {
    $localStorage = new \OC\Files\Storage\Local(['datadir' => $dataDir]);
    $mountManager->addMount(new \OC\Files\Mount\MountPoint($localStorage, '/' . $localMount));
} catch (\Throwable $e) {
    fail('Không mount được dữ liệu local cũ: ' . $e->getMessage());
}

$userIds = [];
$users->callForAllUsers(function (\OCP\IUser $user) use (&$userIds): void {
    $userIds[] = $user->getUID();
});
sort($userIds);

if (!$users->get($owner)) {
    fail('Không tìm thấy user nhận dữ liệu global: ' . $owner);
}

$total = 0;
foreach ($userIds as $uid) {
    $userFolder = $root->getUserFolder($uid);
    foreach ($dirs as $dir) {
        $sourcePath = $localMount . '/' . $uid . '/' . $dir;
        if (!$root->nodeExists($sourcePath)) {
            continue;
        }
        $source = $root->get($sourcePath);
        if (!$source instanceof \OCP\Files\Folder) {
            continue;
        }
        if ($dir === 'files') {
            $target = $userFolder;
        } else {
            $targetPath = $uid . '/' . $dir;
            $target = $root->nodeExists($targetPath)
                ? $root->get($targetPath)
                : $root->newFolder($targetPath);
            if (!$target instanceof \OCP\Files\Folder) {
                fail('Không tạo được đích primary: ' . $targetPath);
            }
        }
        $total += moveChildren($source, $target, $phase === 'migrate', "$uid/$dir");
    }
}

$ownerFolder = $root->getUserFolder($owner);
if (!$ownerFolder->nodeExists($mountName)) {
    fail("Không thấy mount external /$mountName trong user $owner.");
}
$external = $ownerFolder->get($mountName);
if (!$external instanceof \OCP\Files\Folder) {
    fail("Mount external /$mountName không phải thư mục.");
}

if ($phase === 'check') {
    if ($ownerFolder->nodeExists($stagingName)) {
        fail("Thư mục staging đã tồn tại: $stagingName. Không chạy tiếp để tránh ghi đè.");
    }
    foreach ($external->getDirectoryListing() as $node) {
        $total++;
        say('Sẽ chép: ' . "$owner/$mountName/" . $node->getName());
    }
} else {
    if ($ownerFolder->nodeExists($stagingName)) {
        fail("Thư mục staging đã tồn tại: $stagingName. Không chạy tiếp để tránh ghi đè.");
    }
    $staging = $ownerFolder->newFolder($stagingName);
    $total += copyChildren($external, $staging, true, "$owner/$mountName");
}

say(($phase === 'migrate' ? 'MIGRATION_DONE:' : 'CHECK_DONE:') . $total);
PHP
}

run_helper() {
  local phase="$1" php_cmd
  php_cmd="NC_MIGRATION_PHASE=$(printf '%q' "$phase")"
  php_cmd+=" NC_MIGRATION_MOUNT=$(printf '%q' "$MOUNT_POINT")"
  php_cmd+=" NC_MIGRATION_OWNER=$(printf '%q' "$OWNER_USER")"
  php_cmd+=" NC_MIGRATION_LOCAL_MOUNT=$(printf '%q' "__nextcloud-s3-local-$$")"
  php_cmd+=" NC_MIGRATION_STAGING=$(printf '%q' ".s3-primary-migration-$$")"
  php_cmd+=" NC_MIGRATION_DATA_DIR=$(printf '%q' "$DATA_DIR")"
  php_cmd+=" $(printf '%q' "$SNAP_PHP") $(printf '%q' "$HELPER")"
  as_root snap run --shell nextcloud.occ -c "$php_cmd"
}

find_mount_id() {
  occ files_external:list 2>/dev/null | awk -F'|' -v point="$MOUNT_POINT" '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    {
      for (i = 1; i <= NF; i++) {
        if (trim($i) == point && i > 1) {
          id = trim($(i - 1))
          if (id ~ /^[0-9]+$/) { print id; exit }
        }
      }
    }
  '
}

remove_external_mount() {
  local id="$1"
  [[ -n "$id" ]] || die "Không xác định được Mount ID của $MOUNT_POINT."
  occ files_external:delete "$id" ||
    die "Không xóa được mount external ID $id. Dữ liệu đã chuyển một phần; giữ maintenance mode để xử lý."
}

finalize_helper() {
  local php_cmd
  php_cmd="NC_MIGRATION_PHASE=finalize"
  php_cmd+=" NC_MIGRATION_OWNER=$(printf '%q' "$OWNER_USER")"
  php_cmd+=" NC_MIGRATION_MOUNT=$(printf '%q' "$MOUNT_POINT")"
  php_cmd+=" NC_MIGRATION_STAGING=$(printf '%q' ".s3-primary-migration-$$")"
  php_cmd+=" $(printf '%q' "$SNAP_PHP") $(printf '%q' "$HELPER")"
  as_root snap run --shell nextcloud.occ -c "$php_cmd" >/dev/null
}

cleanup() {
  local code=$? elapsed
  set +e
  if [[ -n "$HELPER" ]]; then
    as_root rm -f "$HELPER" >/dev/null 2>&1 || true
  fi
  if ((code == 0)); then
    ((MAINTENANCE_ON)) && occ maintenance:mode --off >/dev/null 2>&1 || true
  elif ((MIGRATION_STARTED == 0)); then
    if ((CONFIG_MODIFIED)) && [[ -n "$CONFIG_BACKUP" ]]; then
      as_root cp -p "$CONFIG_BACKUP" "$CONFIG_PHP" >/dev/null 2>&1 || true
      log "WARN" "Đã cố khôi phục config.php vì migration chưa bắt đầu."
    fi
    ((MAINTENANCE_ON)) && occ maintenance:mode --off >/dev/null 2>&1 || true
  else
    log "ERROR" "Migration thất bại sau khi đã chuyển dữ liệu; giữ maintenance mode."
    log "ERROR" "Khôi phục theo backup: $BACKUP_DIR"
  fi
  elapsed=$(( $(date +%s%3N 2>/dev/null || date +%s000) - STARTED_AT ))
  log "INFO" "Thời gian: $(format_duration "$elapsed")"
  printf 'Log: %s\n' "$LOG_FILE"
  exit "$code"
}

main() {
  local mount_id status
  while (($# > 0)); do
    case "$1" in
      --dry-run) APPLY=0 ;;
      --apply) APPLY=1 ;;
      --yes) ASSUME_YES=1 ;;
      -h | --help) usage; return 0 ;;
      *) usage >&2; return 2 ;;
    esac
    shift
  done

  init_logging
  trap cleanup EXIT
  log "INFO" "Kiểm tra chuyển S3 External -> S3 Primary."
  preflight
  if ((APPLY)); then
    prompt_missing_config
    validate_config
  fi

  if ((APPLY)) && ((ASSUME_YES == 0)); then
    printf 'CẢNH BÁO: instance sẽ chuyển sang S3 Primary và bật maintenance mode.\n'
    read -r -p "Gõ MIGRATE để tiếp tục: " confirmation
    [[ "$confirmation" == MIGRATE ]] || die "Đã hủy."
  fi

  if (( ! APPLY )); then
    log "INFO" "Dry-run đạt. Dùng --apply --yes để thực hiện."
    return 0
  fi

  backup_instance
  occ maintenance:mode --on
  MAINTENANCE_ON=1
  create_helper
  write_objectstore
  occ status >/dev/null ||
    die "Nextcloud không đọc được config.php sau khi thêm objectstore."
  run_helper check >/dev/null
  MIGRATION_STARTED=1
  run_helper migrate
  mount_id="$(find_mount_id)"
  remove_external_mount "$mount_id"
  finalize_helper
  status="$(occ status)" || die "Không đọc được trạng thái Nextcloud sau migration."
  grep -q 'installed: true' <<<"$status" ||
    die "Nextcloud chưa xác minh được sau migration."
  log "INFO" "Chuyển đổi S3 External -> S3 Primary hoàn tất."
  log "INFO" "Object nguồn S3 External được giữ nguyên, chưa xóa."
}

main "$@"
