#!/bin/bash
# macOS / bash 3.2. Default: read-only plan. --check: read-only preflight.
set -euo pipefail
export LC_ALL=C

MODE=dry-run
case "${1:-}" in
    '') ;;
    --check) MODE=check ;;
    --run) MODE=run ;;
    *) printf 'ERROR: usage: %s [--check|--run]\n' "$0" >&2; exit 1 ;;
esac
[ "$#" -le 1 ] || { printf 'ERROR: too many arguments\n' >&2; exit 1; }
if [ "$MODE" = check ]; then
    # Preserve the documented 0/1 interface even if a child utility returns 2+.
    check_exit() {
        local check_status=$?
        trap - EXIT
        if [ "$check_status" -ne 0 ]; then exit 1; fi
    }
    trap check_exit EXIT
fi

say() {
    # External printf, not the builtin: the builtin buffers output, so a
    # write to a broken log pipe could appear to succeed and let later
    # deletions run. The external command writes (and fails) per line.
    /usr/bin/printf '%s\n' "$*"
}
die() { say "ERROR: $*" >&2; exit 1; }

# Test-only substitution points. The USB_UPDATE_*_CMD variables exist so tests
# can pass fake commands; production runs must leave them unset. Built-in
# macOS commands are fixed to absolute paths below. gh is not a built-in
# macOS command, so it alone is resolved from PATH by default.
MOUNT_CMD=${USB_UPDATE_MOUNT_CMD:-/sbin/mount}
DISKUTIL_CMD=${USB_UPDATE_DISKUTIL_CMD:-/usr/sbin/diskutil}
DF_CMD=${USB_UPDATE_DF_CMD:-/bin/df}
STAT_CMD=${USB_UPDATE_STAT_CMD:-/usr/bin/stat}
SHASUM_CMD=${USB_UPDATE_SHASUM_CMD:-/usr/bin/shasum}
CP_CMD=${USB_UPDATE_CP_CMD:-/bin/cp}
MV_CMD=${USB_UPDATE_MV_CMD:-/bin/mv}
SYNC_CMD=${USB_UPDATE_SYNC_CMD:-/bin/sync}
TEE_CMD=${USB_UPDATE_TEE_CMD:-/usr/bin/tee}
GH_CMD=${USB_UPDATE_GH_CMD:-gh}
TR_CMD=${USB_UPDATE_TR_CMD:-/usr/bin/tr}
FIND_CMD=${USB_UPDATE_FIND_CMD:-/usr/bin/find}
MKTEMP_CMD=${USB_UPDATE_MKTEMP_CMD:-/usr/bin/mktemp}
DIRNAME_CMD=${USB_UPDATE_DIRNAME_CMD:-/usr/bin/dirname}
MKDIR_CMD=${USB_UPDATE_MKDIR_CMD:-/bin/mkdir}
RMDIR_CMD=${USB_UPDATE_RMDIR_CMD:-/bin/rmdir}
DATE_CMD=${USB_UPDATE_DATE_CMD:-/bin/date}

# Refuse names containing a byte outside printable ASCII (non-ASCII or
# control characters). Such names are refused instead of being folded,
# so case-insensitive comparison below only ever sees ASCII.
reject_non_ascii_name() {
    local stripped
    stripped=$(printf '%s' "$1" | "$TR_CMD" -d ' -~')
    [ -z "$stripped" ] || die "non-ASCII or non-printable name refused: $1"
}
lower_ascii() {
    printf '%s' "$1" | "$TR_CMD" '[:upper:]' '[:lower:]'
}
sanitize_display() {
    # Replace each byte outside printable ASCII with '?' so control
    # characters in a skipped name stay visible in the SKIP: line.
    local rest=$1 out='' ch
    while [ -n "$rest" ]; do
        ch=${rest:0:1}
        rest=${rest#?}
        case "$ch" in
            [[:print:]]) out="$out$ch" ;;
            *) out="${out}?" ;;
        esac
    done
    printf '%s' "$out"
}
file_device() { "$STAT_CMD" -f '%d' "$1"; }
file_inode() { "$STAT_CMD" -f '%i' "$1"; }
canonical_has_identity() {
    # True when any ancestor of the canonical path $1 (itself, then each
    # parent up to /) has device $2 and inode $3. Comparing identities
    # instead of spellings also matches a path whose case differs from
    # the mount point on a case-insensitive filesystem, where pwd -P
    # keeps the case as typed and a string prefix test would miss it.
    local current=$1 wanted_device=$2 wanted_inode=$3 device inode
    while :; do
        device=$(file_device "$current") ||
            die "cannot check device of path: $current"
        inode=$(file_inode "$current") ||
            die "cannot check inode of path: $current"
        if [ "$device" = "$wanted_device" ] && [ "$inode" = "$wanted_inode" ]; then
            return 0
        fi
        [ "$current" != / ] || return 1
        current=${current%/*}
        [ -n "$current" ] || current=/
    done
}

[ -n "${USB_ROOT:-}" ] || die 'USB_ROOT is required (set USB_ROOT to the USB mount point)'
# mount(8) prints mount points without a trailing slash; normalize here so
# the mount-point check and the TMPDIR-on-USB check compare like with like.
while [ "${#USB_ROOT}" -gt 1 ]; do
    case "$USB_ROOT" in
        */) USB_ROOT=${USB_ROOT%/} ;;
        *) break ;;
    esac
done

SOURCE_DIR=${WINDOWS_SOURCE_DIR:-}
REPO=NoahBSakane/bootkit-linux
RUN_ID=${BOOTKIT_RUN_ID:-}
GH_ACCOUNT=${GH_ACCOUNT:-NoahBSakane}
if [ -n "${USB_UPDATE_LOG:-}" ]; then
    LOG=$USB_UPDATE_LOG
else
    [ -n "${HOME:-}" ] || die 'HOME is required when USB_UPDATE_LOG is not set'
    LOG="$HOME/Library/Logs/bootkit-usb-update/usb-update-$("$DATE_CMD" '+%Y%m%d-%H%M%S').log"
fi
# The log path must be absolute and contain no '.' or '..' component,
# whether or not any such component exists. A '..' after a folder that
# does not exist yet would escape the ancestor resolved in --run mode,
# and the mkdir -p there would create that folder and reach the USB.
case "$LOG" in
    /*) ;;
    *) die "log path must be absolute: $LOG" ;;
esac
case "/$LOG/" in
    */./*|*/../*) die "log path must not contain '.' or '..' components: $LOG" ;;
esac
RESERVE=$((10 * 1024 * 1024 * 1024))
# Conservative fallback when both remote artifact sizes cannot be verified.
ARTIFACT_CAP=$((16 * 1024 * 1024 * 1024))
ARTIFACT_MAX=$ARTIFACT_CAP
INTERNAL_RESERVE=$((5 * 1024 * 1024 * 1024))
WIN_NAMES=('')
WIN_HASHES=('')
WIN_COUNT=0
WIN_SKIP_COUNT=0
WIN_TOTAL_BYTES=0
WIN_REMOVE=('')
WIN_REMOVE_COUNT=0
if [ -n "${WINDOWS_REMOVE:-}" ]; then
    case "$WINDOWS_REMOVE" in
        *$'\n'*|*$'\r'*|*$'\t'*)
            die 'invalid WINDOWS_REMOVE value: contains newline, carriage return or tab' ;;
    esac
    # A value of only spaces means "not specified". Without this, read -a
    # yields an empty array and expanding its count is unsafe under set -u
    # in bash 3.2.
    if [ -z "$(printf '%s' "$WINDOWS_REMOVE" | "$TR_CMD" -d ' ')" ]; then
        WINDOWS_REMOVE=
    fi
fi
if [ -n "${WINDOWS_REMOVE:-}" ]; then
    read -r -a _win_remove <<< "$WINDOWS_REMOVE"
    WIN_REMOVE_COUNT=${#_win_remove[@]}
    for ((_ri = 0; _ri < WIN_REMOVE_COUNT; _ri++)); do
        _name=${_win_remove[$_ri]}
        reject_non_ascii_name "$_name"
        case "$_name" in
            *~*) die "invalid WINDOWS_REMOVE name (must not contain ~): $_name" ;;
        esac
        case "$_name" in
            ''|.*|*.partial-*|*/*) die "invalid WINDOWS_REMOVE name: $_name" ;;
            -*) die "invalid WINDOWS_REMOVE name (must not start with -): $_name" ;;
            *.iso) ;;
            *) die "invalid WINDOWS_REMOVE name (must end with .iso): $_name" ;;
        esac
        WIN_REMOVE[_ri]=$_name
    done
fi
ARTIFACTS=(bootkit-linux-iso-amd64 bootkit-linux-iso-arm64)
NEW_BOOTKIT=('')
NEW_COUNT=0
TOTAL_COPIES=2
TMP_WORK=
PARTIAL=
CURRENT_ARTIFACT=
LOG_TEE_PID=
LOG_FIFO=
LOG_FIFO_DIR=

size_bytes() { "$STAT_CMD" -f '%z' "$1"; }
hash_file() { "$SHASUM_CMD" -a 256 "$1" | /usr/bin/awk '{print $1}'; }
free_bytes() { "$DF_CMD" -Pk "$1" | /usr/bin/awk 'END {printf "%.0f\n", $4 * 1024}'; }
disk_location_status() {
    # Read diskutil info from stdin so fixtures can exercise the same parser.
    /usr/bin/awk -v expected="$1" '
        /^[[:space:]]*(Device Location|Internal):/ {
            key = $0
            sub(/:.*/, "", key)
            sub(/^[[:space:]]*/, "", key)
            value = $0
            sub(/^[^:]*:[[:space:]]*/, "", value)
            sub(/[[:space:]]*$/, "", value)
            if ((key == "Device Location" && value == "Internal") ||
                (key == "Internal" && value == "Yes")) inside = 1
            else if ((key == "Device Location" && value == "External") ||
                     (key == "Internal" && value == "No")) outside = 1
            else unknown = 1
        }
        END {
            if (unknown) print "unrecognized Device Location or Internal value"
            else if (inside && outside) print "conflicting Device Location/Internal values"
            else if (!inside && !outside) print "Device Location and Internal fields are missing"
            else if (outside && expected == "Internal") print "disk is external"
            else if (inside && expected == "External") print "disk is internal"
            else exit 0
            exit 1
        }'
}
require_internal_disk() {
    local info reason
    info=$("$DISKUTIL_CMD" info "$1") || die "cannot read diskutil info for TMPDIR device: $1"
    reason=$(printf '%s\n' "$info" | disk_location_status Internal) ||
        die "TMPDIR must be on an internal disk: $reason"
}
require_external_disk() {
    local info reason
    info=$("$DISKUTIL_CMD" info "$1") || die "cannot read diskutil info for USB device: $1"
    reason=$(printf '%s\n' "$info" | disk_location_status External) ||
        die "run requires an external disk: $reason"
}
require_space() {
    local available
    available=$(free_bytes "$1")
    case "$available" in ''|*[!0-9]*) die "cannot read free space: $1" ;; esac
    say "Space: $1 available=$available required=$2 bytes"
    [ "$available" -ge "$2" ] || die "insufficient space: $1 (available=$available required=$2 bytes)"
}
gh_user() {
    local token
    token=$("$GH_CMD" auth token -u "$GH_ACCOUNT") || die "GitHub authentication failed: $GH_ACCOUNT"
    [ -n "$token" ] || die 'empty GitHub token'
    GH_TOKEN="$token" "$GH_CMD" "$@"
}
resolve_run_id() {
    if [ -z "$RUN_ID" ]; then
        RUN_ID=$(gh_user api \
            "repos/$REPO/actions/workflows/build-iso.yml/runs?branch=main&status=success&per_page=1" \
            --jq '.workflow_runs[0].id') ||
            die "cannot find latest successful build-iso run on main in $REPO"
    fi
    [[ "$RUN_ID" =~ ^[0-9]+$ ]] || die "invalid GitHub Actions run ID: $RUN_ID"
    say "Run ID: $RUN_ID"
}
artifact_available() {
    local result
    result=$(gh_user api "repos/$REPO/actions/runs/$RUN_ID/artifacts?per_page=100" --paginate \
        --jq ".artifacts[] | select(.name == \"$1\" and .expired == false) | .id")
    [[ "$result" =~ ^[0-9]+$ ]] || die "artifact missing, expired or ambiguous: $1"
}
artifact_max_bytes() {
    local sizes maximum
    if sizes=$(gh_user api "repos/$REPO/actions/runs/$RUN_ID/artifacts?per_page=100" --paginate \
        --jq '.artifacts[] | select(.expired == false) | [.name, .size_in_bytes] | @tsv') &&
        maximum=$(printf '%s\n' "$sizes" | /usr/bin/awk -F '\t' -v names="${ARTIFACTS[*]}" '
            BEGIN { n = split(names, expected, " "); for (i = 1; i <= n; i++) wanted[expected[i]] = 1 }
            $1 in wanted {
                if (NF != 2 || $2 !~ /^[0-9]+$/ || $2 <= 0 || seen[$1]++) invalid = 1
                count++
                if ($2 > maximum) maximum = $2
            }
            END {
                if (invalid || count != n) exit 1
                printf "%.0f\n", maximum
            }'); then
        ARTIFACT_MAX=$maximum
        say "Capacity artifacts: two verified size_in_bytes; M=$ARTIFACT_MAX bytes (maximum ZIP size)"
    else
        say "WARNING: artifact size lookup failed or two valid artifacts not found; fallback M=$ARTIFACT_MAX bytes (16GiB)"
    fi
}
mounted() {
    [ -x "$MOUNT_CMD" ] || die "missing mount command: $MOUNT_CMD"
    # Pass the mount point through the environment: awk -v would interpret
    # backslash escapes in a path, ENVIRON does not.
    "$MOUNT_CMD" | USB_UPDATE_USB_ROOT="$USB_ROOT" /usr/bin/awk \
        'index($0, " on " ENVIRON["USB_UPDATE_USB_ROOT"] " (") {found=1} END {exit !found}'
}
safe_target() {
    [ ! -L "$1" ] || die "symlink target refused: $1"
    [ ! -e "$1" ] || [ -f "$1" ] || die "non-file target refused: $1"
}
log_sync() {
    # Synchronous pre-change log record (run mode only). Append the line
    # with a foreground tee that this shell waits for, and echo it to
    # the original stdout (fd 10). The tee writes to /dev/fd/12, the one
    # descriptor opened on $LOG before anything touched the USB, never
    # to the $LOG path again: replacing that path mid-run (for example
    # by the mv below landing on a case-variant spelling of it) cannot
    # redirect later records into the replaced file. Success means the
    # record reached the log; on failure exit before the caller replaces
    # or deletes anything on the USB. The background tee only mirrors
    # the full output stream to the same descriptor; its liveness is
    # never the gate for a USB change.
    # USB_UPDATE_LOG_SYNC=1 tags this foreground invocation for the
    # recording process; a real tee ignores the variable.
    if ! /usr/bin/printf '%s\n' "$1" | USB_UPDATE_LOG_SYNC=1 "$TEE_CMD" -a /dev/fd/12 >&10; then
        /usr/bin/printf 'ERROR: log write failed before USB change: %s\n' "$LOG" >&11
        exit 1
    fi
}
check_tree() {
    [ -d "$USB_ROOT" ] || die "USB is not mounted: $USB_ROOT"
    [ ! -L "$USB_ROOT" ] || die "symlink USB_ROOT refused: $USB_ROOT"
    if mounted; then
        :
    elif [ "$MODE" = run ]; then
        die "USB_ROOT is not a mount point: $USB_ROOT"
    else
        say "Mock/read-only USB_ROOT override: $USB_ROOT"
    fi
    local sub
    for sub in ISO ISO/installer ISO/live; do
        [ -d "$USB_ROOT/$sub" ] && [ ! -L "$USB_ROOT/$sub" ] || die "missing directory or symlink: $USB_ROOT/$sub"
    done
    if [ "$MODE" = run ]; then
        require_external_disk "$USB_ROOT"
    fi
}
plan() {
    say "Mode: $MODE; USB_ROOT=$USB_ROOT"
    say "Log: $LOG"
    if [ -n "$SOURCE_DIR" ]; then
        say "COPY: Windows ISOs listed in $SOURCE_DIR/SHA256SUMS -> ISO/installer/"
        if [ "$WIN_REMOVE_COUNT" -gt 0 ]; then
            say 'DELETE only after ALL Windows destination SHA256 checks pass:'
            local _i _name file
            for ((_i = 0; _i < WIN_REMOVE_COUNT; _i++)); do
                _name=${WIN_REMOVE[$_i]}
                file="$USB_ROOT/ISO/installer/$_name"
                if [ -f "$file" ] && [ ! -L "$file" ]; then
                    say "DELETE: $file size=$(size_bytes "$file") bytes"
                else
                    say "DELETE if present (regular file only): $file"
                fi
            done
        fi
    else
        say 'SKIP: Windows ISO copy (WINDOWS_SOURCE_DIR is not set)'
    fi
    say 'COPY: two bootkit artifacts, one at a time -> ISO/live/ (same names overwrite)'
    say 'DELETE only after BOTH bootkit destination SHA256 checks pass:'
    say 'DELETE: obsolete ISO/live/bootkit-linux-*.iso; keep the two downloaded ISO names'
    local file
    for file in "$USB_ROOT"/ISO/live/bootkit-linux-*.iso; do
        [ -e "$file" ] || [ -L "$file" ] || continue
        say "OLD BOOTKIT CANDIDATE (keep if same as a new ISO): $file"
    done
    say 'KEEP: all files not listed above; only the ISO copies and deletions shown above are changed'
    say 'TEMP: one internal TMPDIR/bootkit-usb.XXXXXX; cleanup only after artifact can be downloaded again'
    say "Capacity USB: Windows source bytes (when WINDOWS_SOURCE_DIR is set) + M (maximum artifact ZIP size; fallback $ARTIFACT_MAX) + $RESERVE reserve"
    say "Capacity internal: 2 * M (ZIP + extracted ISO) + $INTERNAL_RESERVE reserve"
}
load_windows_manifest() {
    local manifest="$SOURCE_DIR/SHA256SUMS" line digest separator filename trimmed_name source actual source_bytes i lower_name lower_filename
    [ -d "$SOURCE_DIR" ] && [ ! -L "$SOURCE_DIR" ] || die "missing Windows source directory or symlink: $SOURCE_DIR"
    [ -f "$manifest" ] && [ ! -L "$manifest" ] || die "missing source SHA256SUMS or symlink: $manifest"
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            *$'\r') die "invalid SHA256SUMS line (CR): $line" ;;
        esac
        [ -n "$line" ] || continue
        [ "${#line}" -ge 66 ] || die "invalid SHA256SUMS line: $line"
        digest=${line:0:64}
        separator=${line:64:2}
        filename=${line:66}
        [[ "$digest" =~ ^[a-fA-F0-9]{64}$ ]] || die "invalid SHA256SUMS digest: $line"
        if [ "$separator" != '  ' ] && [ "$separator" != ' *' ]; then
            die "invalid SHA256SUMS separator: $line"
        fi
        case "$filename" in ./*) filename=${filename#./} ;; esac
        trimmed_name=$filename
        while :; do
            case "$trimmed_name" in
                *' '|*$'\t'|*.) trimmed_name=${trimmed_name%?} ;;
                *) break ;;
            esac
        done
        [ -n "$trimmed_name" ] || die "invalid SHA256SUMS line (empty filename): $line"
        lower_filename=$(lower_ascii "$trimmed_name")
        case "$lower_filename" in
            *.iso)
                [ "$trimmed_name" = "$filename" ] ||
                    die "invalid SHA256SUMS line (trailing characters after .iso): $line"
                ;;
            *) say "SKIP: $(sanitize_display "$filename")"; WIN_SKIP_COUNT=$((WIN_SKIP_COUNT + 1)); continue ;;
        esac
        case "$filename" in
            *.iso) ;;
            *) die "invalid Windows ISO name (must end with .iso): $filename" ;;
        esac
        reject_non_ascii_name "$filename"
        case "$filename" in
            *~*) die "unsafe Windows ISO name (must not contain ~): $filename" ;;
        esac
        case "$filename" in
            ''|.*|*.partial-*|*/*) die "unsafe Windows ISO name: $filename" ;;
            -*) die "unsafe Windows ISO name (must not start with -): $filename" ;;
        esac
        for ((i = 0; i < WIN_COUNT; i++)); do
            lower_name=$(lower_ascii "${WIN_NAMES[$i]}")
            [ "$lower_name" != "$lower_filename" ] || die "duplicate Windows ISO name: $filename"
        done
        source="$SOURCE_DIR/$filename"
        [ -f "$source" ] && [ ! -L "$source" ] || die "missing source or symlink: $source"
        say "Check source SHA256: $source"
        actual=$(hash_file "$source")
        [ "$actual" = "$(printf '%s' "$digest" | "$TR_CMD" A-F a-f)" ] ||
            die "SHA256 mismatch: $source expected=$(printf '%s' "$digest" | "$TR_CMD" A-F a-f) actual=$actual"
        source_bytes=$(size_bytes "$source")
        say "Capacity Windows: $filename=$source_bytes bytes"
        WIN_TOTAL_BYTES=$((WIN_TOTAL_BYTES + source_bytes))
        safe_target "$USB_ROOT/ISO/installer/$filename"
        WIN_NAMES[WIN_COUNT]=$filename
        WIN_HASHES[WIN_COUNT]=$(printf '%s' "$digest" | "$TR_CMD" A-F a-f)
        WIN_COUNT=$((WIN_COUNT + 1))
    done < "$manifest"
    if [ "$WIN_REMOVE_COUNT" -gt 0 ] && [ "$WIN_SKIP_COUNT" -gt 0 ]; then
        die "WINDOWS_REMOVE is specified but SHA256SUMS has SKIP entries: $manifest"
    fi
    [ "$WIN_COUNT" -gt 0 ] || die "no .iso entries in SHA256SUMS: $manifest"
    TOTAL_COPIES=$((2 + WIN_COUNT))
}
preflight() {
    check_tree
    local cmd i j name file temp_device lower_remove lower_name usb_prefix usb_canonical tmpdir_canonical tmp_usb_device tmp_usb_inode
    for cmd in "$STAT_CMD" "$SHASUM_CMD" /usr/bin/awk "$DF_CMD" "$DISKUTIL_CMD" \
        "$MKTEMP_CMD" "$SYNC_CMD" "$CP_CMD" "$MV_CMD" "$FIND_CMD" "$TEE_CMD" \
        "$TR_CMD" "$DIRNAME_CMD"; do
        [ -x "$cmd" ] || die "missing command: $cmd"
    done
    case "$GH_CMD" in
        */*) [ -x "$GH_CMD" ] || die "missing command: $GH_CMD" ;;
        *) command -v "$GH_CMD" >/dev/null 2>&1 || die "missing command: $GH_CMD" ;;
    esac
    [ -x "$MOUNT_CMD" ] || die "missing mount command: $MOUNT_CMD"
    # Named Windows deletions only make sense with the Windows copy step;
    # refuse them in preflight instead of silently skipping them.
    if [ "$WIN_REMOVE_COUNT" -gt 0 ] && [ -z "$SOURCE_DIR" ]; then
        die 'WINDOWS_REMOVE requires WINDOWS_SOURCE_DIR (set WINDOWS_SOURCE_DIR or unset WINDOWS_REMOVE)'
    fi
    resolve_run_id
    if [ -n "$SOURCE_DIR" ]; then
        load_windows_manifest
        for ((i = 0; i < WIN_REMOVE_COUNT; i++)); do
            lower_remove=$(lower_ascii "${WIN_REMOVE[$i]}")
            for ((j = 0; j < WIN_COUNT; j++)); do
                lower_name=$(lower_ascii "${WIN_NAMES[$j]}")
                [ "$lower_remove" != "$lower_name" ] ||
                    die "WINDOWS_REMOVE overlaps copied ISO: ${WIN_REMOVE[$i]}"
            done
            safe_target "$USB_ROOT/ISO/installer/${WIN_REMOVE[$i]}"
        done
    else
        TOTAL_COPIES=2
    fi
    for file in "$USB_ROOT"/ISO/live/bootkit-linux-*.iso; do
        [ -e "$file" ] || [ -L "$file" ] || continue
        safe_target "$file"
    done
    artifact_max_bytes
    # Existing USB files already consume space in df; allow new Windows ISOs
    # plus one temporary bootkit copy before its same-name rename.
    say "Capacity USB: $WIN_TOTAL_BYTES Windows bytes + $ARTIFACT_MAX M (one temporary copy) + $RESERVE reserve = $((WIN_TOTAL_BYTES + ARTIFACT_MAX + RESERVE)) bytes"
    require_space "$USB_ROOT" "$((WIN_TOTAL_BYTES + ARTIFACT_MAX + RESERVE))"
    [ -n "${TMPDIR:-}" ] && [ -d "$TMPDIR" ] && [ -w "$TMPDIR" ] || die 'TMPDIR must be an existing writable internal directory'
    case "$TMPDIR" in /*) ;; *) die 'TMPDIR must be absolute' ;; esac
    # Canonicalize both sides: USB_ROOT may contain symlinked components
    # (for example /var -> /private/var) that pwd -P on TMPDIR resolves.
    usb_canonical=$(cd "$USB_ROOT" && pwd -P) || die "cannot resolve USB_ROOT: $USB_ROOT"
    if [ "$usb_canonical" = / ]; then
        usb_prefix=/
    else
        usb_prefix="$usb_canonical/"
    fi
    tmpdir_canonical=$(cd "$TMPDIR" && pwd -P) || die "cannot resolve TMPDIR: $TMPDIR"
    case "$tmpdir_canonical/" in "$usb_prefix"*) die 'TMPDIR must not be on the USB' ;; esac
    # pwd -P keeps the typed case on a case-insensitive filesystem, so
    # also refuse by identity: TMPDIR at or below USB_ROOT shares an
    # ancestor with the USB root's device and inode.
    tmp_usb_device=$(file_device "$usb_canonical") ||
        die "cannot check USB_ROOT device: $USB_ROOT"
    tmp_usb_inode=$(file_inode "$usb_canonical") ||
        die "cannot check USB_ROOT inode: $USB_ROOT"
    case "$tmp_usb_device" in ''|*[!0-9]*) die "cannot check USB_ROOT device: $USB_ROOT" ;; esac
    case "$tmp_usb_inode" in ''|*[!0-9]*) die "cannot check USB_ROOT inode: $USB_ROOT" ;; esac
    if canonical_has_identity "$tmpdir_canonical" "$tmp_usb_device" "$tmp_usb_inode"; then
        die 'TMPDIR must not be on the USB'
    fi
    temp_device=$("$DF_CMD" -Pk "$TMPDIR" | /usr/bin/awk 'END {print $1}')
    require_internal_disk "$temp_device"
    # Budget both the downloaded ZIP and extracted ISO, plus internal reserve.
    say "Capacity internal: 2 * $ARTIFACT_MAX M (ZIP + extracted ISO) + $INTERNAL_RESERVE reserve = $((2 * ARTIFACT_MAX + INTERNAL_RESERVE)) bytes"
    require_space "$TMPDIR" "$((2 * ARTIFACT_MAX + INTERNAL_RESERVE))"
    for name in "${ARTIFACTS[@]}"; do artifact_available "$name"; done
    say 'CHECK OK: sources, space, directories, internal temporary storage and two remote artifacts'
}
progress() { /usr/bin/awk -v n="$1" -v total="$TOTAL_COPIES" -v name="$2" -v bytes="$3" 'BEGIN {printf "%d/%d %s %.2fMB\n", n, total, name, bytes/1000000}'; }
copy_verified() {
    local source=$1 target=$2 expected=$3 actual
    check_tree
    safe_target "$target"
    require_space "$USB_ROOT" "$(($(size_bytes "$source") + RESERVE))"
    PARTIAL=$("$MKTEMP_CMD" "${target%/*}/.${target##*/}.partial-XXXXXXXX")
    "$CP_CMD" -f "$source" "$PARTIAL"
    "$SYNC_CMD"
    actual=$(hash_file "$PARTIAL")
    [ "$actual" = "$expected" ] || die "USB SHA256 mismatch: $target expected=$expected actual=$actual"
    safe_target "$target"
    log_sync "REPLACE: $PARTIAL -> $target"
    "$MV_CMD" -f "$PARTIAL" "$target"
    PARTIAL=
    say "Verified USB SHA256: $target $actual"
}
make_temp() {
    local suffix
    while :; do
        TMP_WORK=$("$MKTEMP_CMD" -d "${TMPDIR%/}/bootkit-usb.XXXXXX")
        suffix=${TMP_WORK##*.}
        if [[ "$suffix" =~ ^[A-Za-z0-9]{6,12}$ ]] && [[ "$suffix" =~ [A-Z0-9] ]]; then break; fi
        "$RMDIR_CMD" "$TMP_WORK"
        TMP_WORK=
    done
}
clean_temp() {
    local expected_parent actual_parent suffix
    [ -n "$TMP_WORK" ] || return 0
    expected_parent=$(cd "$TMPDIR" && pwd -P) || {
        say "WARNING: cannot verify TMPDIR; nothing removed: $TMP_WORK" >&2
        return 1
    }
    actual_parent=$(cd "$("$DIRNAME_CMD" "$TMP_WORK")" && pwd -P) || {
        say "WARNING: cannot verify temporary parent; nothing removed: $TMP_WORK" >&2
        return 1
    }
    suffix=${TMP_WORK##*.}
    if [[ "$TMP_WORK" != /* ]] || [ "$actual_parent" != "$expected_parent" ] || \
        [ -L "$TMP_WORK" ] || [[ "${TMP_WORK##*/}" != "bootkit-usb.$suffix" ]] || \
        ! [[ "$suffix" =~ ^[A-Za-z0-9]{6,12}$ ]] || ! [[ "$suffix" =~ [A-Z0-9] ]]; then
        say "WARNING: unsafe temporary path; nothing removed: $TMP_WORK" >&2
        return 1
    fi
    say "Cleanup: $TMP_WORK"
    /bin/rm -rf -- "$TMP_WORK"
    TMP_WORK=
}
clean_stale_partials() {
    local directory file
    for directory in "$USB_ROOT/ISO/installer" "$USB_ROOT/ISO/live"; do
        for file in "$directory"/.*.partial-* "$directory"/.partial-*; do
            [ -e "$file" ] || [ -L "$file" ] || continue
            safe_target "$file"
            log_sync "DELETE stale partial: $file size=$(size_bytes "$file") bytes"
            /bin/rm -- "$file"
        done
    done
}
on_exit() {
    local result=$? tee_status
    trap - EXIT
    trap '' PIPE
    set +e
    if [ -n "$PARTIAL" ]; then
        /bin/rm -f -- "$PARTIAL"
        PARTIAL=
    fi
    if [ -n "$TMP_WORK" ]; then
        say "Temporary download retained after failure: $TMP_WORK"
        say "Recreate: gh run download $RUN_ID --repo $REPO --name ${CURRENT_ARTIFACT:-unknown} --dir <empty-directory> ($GH_ACCOUNT token required)"
    fi
    [ "$result" -eq 0 ] || say "FAILED: exit=$result; no subsequent deletion is performed"
    if [ -n "$LOG_TEE_PID" ]; then
        # Closing stdout/stderr gives tee EOF; its exit status decides the
        # final result together with the update's own status. A log failure
        # discovered only here still turns a would-be success into exit 1.
        exec >&- 2>&-
        wait "$LOG_TEE_PID"
        tee_status=$?
        LOG_TEE_PID=
        exec >&10 2>&11
        exec 10>&- 11>&-
        exec 12>&-
        if [ -n "$LOG_FIFO" ]; then
            /bin/rm -f -- "$LOG_FIFO"
            LOG_FIFO=
        fi
        if [ -n "$LOG_FIFO_DIR" ]; then
            /bin/rmdir -- "$LOG_FIFO_DIR" 2>/dev/null
            LOG_FIFO_DIR=
        fi
        if [ "$tee_status" -ne 0 ]; then
            say "ERROR: log write failed (tee exited with status=$tee_status): $LOG" >&2
            exit 1
        fi
    fi
    if [ "$result" -ne 0 ]; then exit 1; fi
    exit 0
}
run_update() {
    local i name source expected manifest iso relative count total line digest filename file keep old bytes lower_filename lower_file
    clean_stale_partials
    for ((i = 0; i < WIN_COUNT; i++)); do
        name=${WIN_NAMES[$i]}
        source="$SOURCE_DIR/$name"
        progress "$((i + 1))" "$name" "$(size_bytes "$source")"
        copy_verified "$source" "$USB_ROOT/ISO/installer/$name" "${WIN_HASHES[$i]}"
    done
    if [ "$WIN_COUNT" -gt 0 ]; then
        for ((i = 0; i < WIN_REMOVE_COUNT; i++)); do
            check_tree
            old="$USB_ROOT/ISO/installer/${WIN_REMOVE[$i]}"
            safe_target "$old"
            if [ -f "$old" ]; then
                log_sync "DELETE: $old size=$(size_bytes "$old") bytes"
                /bin/rm -- "$old"
            fi
        done
    fi
    i=$WIN_COUNT
    for name in "${ARTIFACTS[@]}"; do
        CURRENT_ARTIFACT=$name
        make_temp
        gh_user run download "$RUN_ID" --repo "$REPO" --name "$name" --dir "$TMP_WORK"
        [ -z "$("$FIND_CMD" "$TMP_WORK" -type l -print)" ] || die "symlink in artifact: $name"
        manifest='' iso='' count=0 total=0
        while IFS= read -r file; do
            bytes=$(size_bytes "$file")
            total=$((total + bytes))
            [ "$total" -le "$ARTIFACT_CAP" ] || die "artifact exceeds 16 GiB cap: $name"
            case "${file##*/}" in
                SHA256SUMS) [ -z "$manifest" ] || die "multiple SHA256SUMS: $name"; manifest=$file ;;
                *.iso) iso=$file; count=$((count + 1)) ;;
            esac
        done < <("$FIND_CMD" "$TMP_WORK" -type f -print)
        [ "$count" -eq 1 ] && [ -n "$manifest" ] || die "expected one ISO and one SHA256SUMS: $name"
        relative=${iso#"${manifest%/*}/"}
        [ "$relative" != "$iso" ] || die "ISO must be beneath SHA256SUMS directory: $name"
        filename=${iso##*/}
        [[ "$filename" =~ ^bootkit-linux-[A-Za-z0-9._-]+\.iso$ ]] || die "unsafe ISO name: $filename"
        expected='' count=0
        while IFS= read -r line || [ -n "$line" ]; do
            digest=${line:0:64}
            filename=${line:66}
            case "$filename" in ./*) filename=${filename#./} ;; esac
            if [ "$filename" = "$relative" ]; then
                if ! [[ "$digest" =~ ^[a-fA-F0-9]{64}$ ]]; then
                    die "invalid SHA256SUMS digest: $name"
                fi
                if [ "${line:64:2}" != '  ' ] && [ "${line:64:2}" != ' *' ]; then
                    die "invalid SHA256SUMS separator: $name"
                fi
                expected=$(printf '%s' "$digest" | "$TR_CMD" A-F a-f)
                count=$((count + 1))
            fi
        done < "$manifest"
        [ "$count" -eq 1 ] || die "ISO needs exactly one SHA256SUMS entry: $iso"
        [ "$(hash_file "$iso")" = "$expected" ] || die "download SHA256 mismatch: $iso"
        filename=${iso##*/}
        if [ "${NEW_COUNT}" -gt 0 ]; then
            lower_filename=$(lower_ascii "$filename")
            for file in "${NEW_BOOTKIT[@]}"; do
                lower_file=$(lower_ascii "$file")
                [ "$lower_file" != "$lower_filename" ] || die "duplicate ISO name: $filename"
            done
        fi
        i=$((i + 1))
        progress "$i" "$filename" "$(size_bytes "$iso")"
        copy_verified "$iso" "$USB_ROOT/ISO/live/$filename" "$expected"
        NEW_BOOTKIT[NEW_COUNT]=$filename
        NEW_COUNT=$((NEW_COUNT + 1))
        # Confirm the exact run/name can still be downloaded by the same command.
        artifact_available "$name"
        say "Reproducible: gh run download $RUN_ID --repo $REPO --name $name --dir <empty-directory> ($GH_ACCOUNT token required)"
        clean_temp
    done
    [ "${NEW_COUNT}" -eq 2 ] || die 'two verified bootkit ISO names required before cleanup'
    for old in "$USB_ROOT"/ISO/live/bootkit-linux-*.iso; do
        [ -e "$old" ] || [ -L "$old" ] || continue
        keep=no
        # Compare case-insensitively: on a case-insensitive filesystem the
        # mv -f in copy_verified keeps the old file's name (only its case
        # may differ from the new name) while replacing its contents, so
        # an exact-match comparison would delete the verified new ISO.
        lower_file=$(lower_ascii "${old##*/}")
        for name in "${NEW_BOOTKIT[@]}"; do
            lower_filename=$(lower_ascii "$name")
            [ "$lower_file" != "$lower_filename" ] || keep=yes
        done
        if [ "$keep" = no ]; then
            check_tree
            safe_target "$old"
            log_sync "DELETE: $old size=$(size_bytes "$old") bytes"
            /bin/rm -- "$old"
        fi
    done
    "$SYNC_CMD"
    say "DONE: $TOTAL_COPIES destination ISOs verified; obsolete ISOs removed"
}

# Read-only modes deliberately do not create/append the log or download artifacts.
if [ "$MODE" = run ]; then
    [ ! -L "$LOG" ] || die "symlink log refused: $LOG"
    [ ! -d "$LOG" ] || die "log is a directory: $LOG"
    case "$TEE_CMD" in
        */*) [ -x "$TEE_CMD" ] || die "missing command: $TEE_CMD" ;;
        *) command -v "$TEE_CMD" >/dev/null 2>&1 || die "missing command: $TEE_CMD" ;;
    esac
    # LOG is absolute (checked above), so log_dir is never '.' and the
    # mkdir -p below creates exactly the directory checked here.
    log_dir=${LOG%/*}
    [ -n "$log_dir" ] || log_dir=/
    # Refuse a log destination on the USB before opening or creating
    # anything: appending to an ISO there would corrupt a verified copy,
    # and log_sync runs before each replacement/deletion. Resolve the
    # physical parent (through any symlinked components, using the
    # nearest existing ancestor when the parent does not exist yet) and
    # the physical USB_ROOT, and refuse when the parent is the USB root
    # or inside it. An existing log file with more than one link is also
    # refused, so a hard link outside the USB to an ISO on it cannot be
    # appended through. Nothing is written until both checks pass.
    # Because LOG is absolute with no '.'/'..' components, the suffix
    # below the resolved ancestor is plain names only, so the mkdir -p
    # of log_dir below creates exactly under that checked ancestor.
    [ -d "$USB_ROOT" ] || die "cannot resolve USB_ROOT: $USB_ROOT"
    usb_canonical=$(cd "$USB_ROOT" && pwd -P) || die "cannot resolve USB_ROOT: $USB_ROOT"
    log_parent=$log_dir
    while [ ! -d "$log_parent" ]; do
        case "$log_parent" in
            */*) log_parent=${log_parent%/*}; [ -n "$log_parent" ] || log_parent=/ ;;
            *) log_parent=. ;;
        esac
    done
    log_parent_canonical=$(cd "$log_parent" && pwd -P) ||
        die "cannot resolve log directory: $log_dir"
    # Refuse by identity as well as by spelling: on a case-insensitive
    # filesystem pwd -P keeps the case as typed, so a log path spelled
    # with different case than the mount point (for example a Windows
    # ISO name that does not exist yet) slips past a string prefix test
    # and a later mv -f would land the verified ISO on the log path.
    # The nearest existing ancestor of the log directory, and each of
    # its parents, is checked against the USB root's device and inode.
    usb_device=$(file_device "$usb_canonical") ||
        die "cannot check USB_ROOT device: $USB_ROOT"
    usb_inode=$(file_inode "$usb_canonical") ||
        die "cannot check USB_ROOT inode: $USB_ROOT"
    case "$usb_device" in ''|*[!0-9]*) die "cannot check USB_ROOT device: $USB_ROOT" ;; esac
    case "$usb_inode" in ''|*[!0-9]*) die "cannot check USB_ROOT inode: $USB_ROOT" ;; esac
    if canonical_has_identity "$log_parent_canonical" "$usb_device" "$usb_inode"; then
        die "log must not be on the USB: $LOG"
    fi
    # Physical path of the log file itself: the canonical nearest
    # existing ancestor of log_dir, the plain-name suffix below it, and
    # the file name. Components below the ancestor do not exist yet, so
    # none of them is a symlink; the file name itself is not a symlink
    # (checked above).
    log_suffix=
    if [ "$log_dir" != "$log_parent" ]; then
        case "$log_parent" in
            /) log_suffix=${log_dir#/} ;;
            *) log_suffix=${log_dir#"$log_parent"/} ;;
        esac
    fi
    if [ "$log_parent_canonical" = / ]; then
        log_physical="/$log_suffix"
    elif [ -n "$log_suffix" ]; then
        log_physical="$log_parent_canonical/$log_suffix"
    else
        log_physical="$log_parent_canonical"
    fi
    if [ "$log_physical" = / ]; then
        log_physical="/${LOG##*/}"
    else
        log_physical="$log_physical/${LOG##*/}"
    fi
    log_lower=$(lower_ascii "$log_physical")
    usb_lower=$(lower_ascii "$usb_canonical")
    if [ "$log_lower" = "$usb_lower" ]; then
        die "log must not be on the USB: $LOG"
    fi
    if [ "$usb_lower" = / ]; then
        usb_lower_prefix=/
    else
        usb_lower_prefix="$usb_lower/"
    fi
    case "$log_lower" in
        "$usb_lower_prefix"*) die "log must not be on the USB: $LOG" ;;
    esac
    # Refuse a log inside the physical WINDOWS_SOURCE_DIR as well, before
    # anything is created or appended: pointing USB_UPDATE_LOG at the
    # source SHA256SUMS or a source ISO would otherwise append the log
    # stream to that file and corrupt the input before preflight reads
    # it. Resolve the source the same way (nearest existing ancestor,
    # then the remaining suffix; SOURCE_DIR may be relative or not
    # exist yet).
    if [ -n "$SOURCE_DIR" ]; then
        source_parent=$SOURCE_DIR
        while [ ! -d "$source_parent" ]; do
            case "$source_parent" in
                */*) source_parent=${source_parent%/*}; [ -n "$source_parent" ] || source_parent=/ ;;
                *) source_parent=. ;;
            esac
        done
        source_parent_canonical=$(cd "$source_parent" && pwd -P) ||
            die "cannot resolve WINDOWS_SOURCE_DIR: $SOURCE_DIR"
        source_suffix=
        if [ "$SOURCE_DIR" != "$source_parent" ]; then
            case "$source_parent" in
                /) source_suffix=${SOURCE_DIR#/} ;;
                .) source_suffix=${SOURCE_DIR#./} ;;
                *) source_suffix=${SOURCE_DIR#"$source_parent"/} ;;
            esac
        fi
        if [ "$source_parent_canonical" = / ]; then
            source_physical="/$source_suffix"
        elif [ -n "$source_suffix" ]; then
            source_physical="$source_parent_canonical/$source_suffix"
        else
            source_physical="$source_parent_canonical"
        fi
        # Same identity check as for the USB when the source directory
        # itself exists: a case-variant spelling of it stats to the
        # same device and inode even where pwd -P keeps the typed case.
        # When part of the source path does not exist yet there is no
        # inode to compare, and the case-insensitive spelling test
        # below covers the not-yet-created suffix.
        if [ -z "$source_suffix" ]; then
            source_device=$(file_device "$source_physical") ||
                die "cannot check WINDOWS_SOURCE_DIR device: $SOURCE_DIR"
            source_inode=$(file_inode "$source_physical") ||
                die "cannot check WINDOWS_SOURCE_DIR inode: $SOURCE_DIR"
            case "$source_device" in ''|*[!0-9]*) die "cannot check WINDOWS_SOURCE_DIR device: $SOURCE_DIR" ;; esac
            case "$source_inode" in ''|*[!0-9]*) die "cannot check WINDOWS_SOURCE_DIR inode: $SOURCE_DIR" ;; esac
            if canonical_has_identity "$log_parent_canonical" "$source_device" "$source_inode"; then
                die "log must not be in WINDOWS_SOURCE_DIR: $LOG"
            fi
        fi
        source_lower=$(lower_ascii "$source_physical")
        if [ "$log_lower" = "$source_lower" ]; then
            die "log must not be in WINDOWS_SOURCE_DIR: $LOG"
        fi
        if [ "$source_lower" = / ]; then
            source_lower_prefix=/
        else
            source_lower_prefix="$source_lower/"
        fi
        case "$log_lower" in
            "$source_lower_prefix"*) die "log must not be in WINDOWS_SOURCE_DIR: $LOG" ;;
        esac
    fi
    if [ -e "$LOG" ]; then
        # An existing file is only accepted as a log when its name ends
        # with .log, so an unrelated existing file cannot be appended to
        # by mistake (a not-yet-existing destination may use any name).
        case "$LOG" in
            *.log) ;;
            *) die "existing log file must end with .log: $LOG" ;;
        esac
        log_links=$("$STAT_CMD" -f '%l' "$LOG") ||
            die "cannot check log link count: $LOG"
        case "$log_links" in
            ''|*[!0-9]*) die "cannot check log link count: $LOG" ;;
        esac
        [ "$log_links" -lt 2 ] ||
            die "hard-linked log refused (link count $log_links): $LOG"
    fi
    "$MKDIR_CMD" -p -- "$log_dir" || die "cannot create log directory: $log_dir"
    # Open the log synchronously in this process, and run tee once on empty
    # input, before anything can write to or delete from the USB. If either
    # fails, --run stops here with the USB untouched. The descriptor opened
    # here (fd 12) is the only log handle used afterwards: the background
    # tee and every log_sync tee write to /dev/fd/12, so no later write
    # opens the $LOG path again and a replacement of that path mid-run
    # cannot redirect log output into the replacing file.
    if ! ( : >> "$LOG" ) 2>/dev/null; then
        die "cannot open log for writing: $LOG"
    fi
    exec 12>>"$LOG"
    if ! /usr/bin/printf '' | "$TEE_CMD" -a /dev/fd/12 >/dev/null; then
        die "cannot open log for writing: $LOG"
    fi
    # Duplicate stdout/stderr through tee in this same process. There is no
    # re-exec and no environment marker for inherited values to forge: this
    # process always logs before it touches the USB. The background tee
    # only mirrors the full output stream to the screen and the log; USB
    # replacements and deletions are gated separately by log_sync, which
    # waits for a foreground tee to append the record to $LOG. on_exit
    # collects the background tee's exit status.
    LOG_FIFO_DIR=$("$MKTEMP_CMD" -d "$log_dir/.usb-update-log.XXXXXXXX") ||
        die "cannot create log FIFO directory: $log_dir"
    LOG_FIFO="$LOG_FIFO_DIR/tee.fifo"
    if ! /usr/bin/mkfifo "$LOG_FIFO"; then
        /bin/rmdir -- "$LOG_FIFO_DIR" 2>/dev/null
        die "cannot create log FIFO: $LOG_FIFO"
    fi
    exec 10>&1 11>&2
    "$TEE_CMD" -a /dev/fd/12 < "$LOG_FIFO" &
    LOG_TEE_PID=$!
    exec > "$LOG_FIFO" 2>&1
    trap on_exit EXIT
    trap 'exit 1' INT
    trap 'exit 1' TERM HUP PIPE
    say "Started: $("$DATE_CMD" '+%Y-%m-%d %H:%M:%S %z')"
fi
plan
preflight
if [ "$MODE" = run ]; then
    run_update
elif [ "$MODE" = dry-run ]; then
    say 'DRY RUN: no files written, no downloads, no deletions; use --run to execute'
fi
