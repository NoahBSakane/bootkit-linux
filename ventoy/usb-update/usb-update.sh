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

USB_ROOT=${USB_ROOT:-/Volumes/BELZAPS-S1T}
SOURCE_DIR=${WINDOWS_SOURCE_DIR:-/Users/nbs/Documents/Codex/2026-10-26/referenced-chatgpt-conversation-this-is-an/outputs/pi-real-use-20261027}
LOG=/Users/nbs/Downloads/usb-update-20261028/usb-update.log
REPO=NoahBSakane/bootkit-linux
RUN_ID=40310786115
RESERVE=$((10 * 1024 * 1024 * 1024))
# Conservative fallback when all six remote artifact sizes cannot be verified.
ARTIFACT_CAP=$((16 * 1024 * 1024 * 1024))
ARTIFACT_MAX=$ARTIFACT_CAP
INTERNAL_RESERVE=$((5 * 1024 * 1024 * 1024))
WIN_NAMES=(Windows_10_11_6editions.iso Windows_10_English_3editions.iso)
WIN_HASHES=(2d69ef4b0f35cac088b0dbe6b666f6884aa30c83515d0ed83815f5749c8a5e82 7797f4a9da38500baffe6397fe90e53500cf04af2438cfc788600f320eef0bf2)
OLD_WINDOWS=(Win10_22H2-JA-EN_plus_1809-GB_Home_x64.iso Win11_26H2_JA-EN_Home-Pro_x64.iso)
ARTIFACTS=(bootkit-linux-iso-amd64-cli bootkit-linux-iso-amd64-lxqt bootkit-linux-iso-amd64-icewm bootkit-linux-iso-arm64-cli bootkit-linux-iso-arm64-lxqt bootkit-linux-iso-arm64-icewm)
NEW_BOOTKIT=('')
NEW_COUNT=0
TMP_WORK=
PARTIAL=

say() { printf '%s\n' "$*"; }
die() { say "ERROR: $*" >&2; exit 1; }
size_bytes() { stat -f '%z' "$1"; }
hash_file() { shasum -a 256 "$1" | awk '{print $1}'; }
free_bytes() { df -Pk "$1" | awk 'END {printf "%.0f\n", $4 * 1024}'; }
disk_location_status() {
    # Read diskutil info from stdin so fixtures can exercise the same parser.
    awk -v expected="$1" '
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
    info=$(diskutil info "$1") || die "cannot read diskutil info for TMPDIR device: $1"
    reason=$(printf '%s\n' "$info" | disk_location_status Internal) ||
        die "TMPDIR must be on an internal disk: $reason"
}
require_external_disk() {
    local info reason
    info=$(diskutil info "$1") || die "cannot read diskutil info for USB device: $1"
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
    token=$(gh auth token -u NoahBSakane) || die 'GitHub authentication failed: NoahBSakane'
    [ -n "$token" ] || die 'empty GitHub token'
    GH_TOKEN="$token" gh "$@"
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
        maximum=$(printf '%s\n' "$sizes" | awk -F '\t' -v names="${ARTIFACTS[*]}" '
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
        say "Capacity artifacts: six verified size_in_bytes; M=$ARTIFACT_MAX bytes (maximum ZIP size)"
    else
        say "WARNING: artifact size lookup failed or six valid artifacts not found; fallback M=$ARTIFACT_MAX bytes (16GiB)"
    fi
}
mounted() {
    /sbin/mount | awk -v point="$USB_ROOT" 'index($0, " on " point " (") {found=1} END {exit !found}'
}
safe_target() {
    [ ! -L "$1" ] || die "symlink target refused: $1"
    [ ! -e "$1" ] || [ -f "$1" ] || die "non-file target refused: $1"
}
check_tree() {
    [ -d "$USB_ROOT" ] || die "USB is not mounted: $USB_ROOT"
    [ ! -L "$USB_ROOT" ] || die "symlink USB_ROOT refused: $USB_ROOT"
    if [ "$USB_ROOT" = /Volumes/BELZAPS-S1T ] || [ "$MODE" = run ]; then
        mounted || die "USB_ROOT is not a mount point: $USB_ROOT"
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
    say 'COPY: Windows_10_11_6editions.iso, Windows_10_English_3editions.iso -> ISO/installer/'
    say 'DELETE only after BOTH destination SHA256 checks pass:'
    local name file keep
    for name in "${OLD_WINDOWS[@]}"; do
        file="$USB_ROOT/ISO/installer/$name"
        if [ -f "$file" ] && [ ! -L "$file" ]; then
            say "DELETE: $file size=$(size_bytes "$file") bytes"
        else
            say "DELETE if present (regular file only): $file"
        fi
    done
    say 'COPY: six bootkit artifacts, one at a time -> ISO/live/ (same names overwrite)'
    say 'DELETE only after ALL SIX artifacts and destination SHA256 checks pass:'
    say 'DELETE: obsolete ISO/live/bootkit-linux-*.iso; keep the six downloaded ISO names'
    for file in "$USB_ROOT"/ISO/live/bootkit-linux-*.iso; do
        [ -e "$file" ] || [ -L "$file" ] || continue
        say "OLD BOOTKIT CANDIDATE (keep if same as a new ISO): $file"
    done
    say 'KEEP: Win7, Debian netinst, ISO/live/ubuntu-26.04.1-desktop-amd64.iso'
    say 'KEEP: ISO/asset, iPad, Osmo, @b4e4l4z4a, ventoy/ and all other files'
    say 'TEMP: one internal TMPDIR/mactl-usb.XXXXXX; cleanup only after artifact can be downloaded again'
    say "Capacity USB: Windows source bytes (two ISOs) + M (maximum artifact ZIP size; fallback $ARTIFACT_MAX) + $RESERVE reserve"
    say "Capacity internal: 2 * M (ZIP + extracted ISO) + $INTERNAL_RESERVE reserve"
}
preflight() {
    check_tree
    local cmd i source actual total source_bytes name file temp_device
    for cmd in stat shasum awk df gh diskutil mktemp sync cp mv find tee tr dirname; do
        command -v "$cmd" >/dev/null 2>&1 || die "missing command: $cmd"
    done
    total=0
    for i in 0 1; do
        source="$SOURCE_DIR/${WIN_NAMES[$i]}"
        [ -f "$source" ] && [ ! -L "$source" ] || die "missing source or symlink: $source"
        say "Check source SHA256: $source"
        actual=$(hash_file "$source")
        [ "$actual" = "${WIN_HASHES[$i]}" ] || die "SHA256 mismatch: $source expected=${WIN_HASHES[$i]} actual=$actual"
        source_bytes=$(size_bytes "$source")
        say "Capacity Windows: ${WIN_NAMES[$i]}=$source_bytes bytes"
        total=$((total + source_bytes))
        safe_target "$USB_ROOT/ISO/installer/${WIN_NAMES[$i]}"
    done
    for name in "${OLD_WINDOWS[@]}"; do safe_target "$USB_ROOT/ISO/installer/$name"; done
    for file in "$USB_ROOT"/ISO/live/bootkit-linux-*.iso; do
        [ -e "$file" ] || [ -L "$file" ] || continue
        safe_target "$file"
    done
    artifact_max_bytes
    # Existing USB files already consume space in df; allow both new Windows
    # ISOs plus one temporary bootkit copy before its same-name rename.
    say "Capacity USB: $total Windows bytes + $ARTIFACT_MAX M (one temporary copy) + $RESERVE reserve = $((total + ARTIFACT_MAX + RESERVE)) bytes"
    require_space "$USB_ROOT" "$((total + ARTIFACT_MAX + RESERVE))"
    [ -n "${TMPDIR:-}" ] && [ -d "$TMPDIR" ] && [ -w "$TMPDIR" ] || die 'TMPDIR must be an existing writable internal directory'
    case "$TMPDIR" in /*) ;; *) die 'TMPDIR must be absolute' ;; esac
    case "$(cd "$TMPDIR" && pwd -P)/" in "$USB_ROOT/"*) die 'TMPDIR must not be on the USB' ;; esac
    temp_device=$(df -Pk "$TMPDIR" | awk 'END {print $1}')
    require_internal_disk "$temp_device"
    # Budget both the downloaded ZIP and extracted ISO, plus internal reserve.
    say "Capacity internal: 2 * $ARTIFACT_MAX M (ZIP + extracted ISO) + $INTERNAL_RESERVE reserve = $((2 * ARTIFACT_MAX + INTERNAL_RESERVE)) bytes"
    require_space "$TMPDIR" "$((2 * ARTIFACT_MAX + INTERNAL_RESERVE))"
    for name in "${ARTIFACTS[@]}"; do artifact_available "$name"; done
    say 'CHECK OK: sources, space, directories, internal temporary storage and six remote artifacts'
}
progress() { awk -v n="$1" -v name="$2" -v bytes="$3" 'BEGIN {printf "%d/8 %s %.2fMB\n", n, name, bytes/1000000}'; }
copy_verified() {
    local source=$1 target=$2 expected=$3 actual
    check_tree
    safe_target "$target"
    require_space "$USB_ROOT" "$(($(size_bytes "$source") + RESERVE))"
    PARTIAL=$(mktemp "${target%/*}/.${target##*/}.partial-XXXXXXXX")
    cp -f "$source" "$PARTIAL"
    sync
    actual=$(hash_file "$PARTIAL")
    [ "$actual" = "$expected" ] || die "USB SHA256 mismatch: $target expected=$expected actual=$actual"
    safe_target "$target"
    mv -f "$PARTIAL" "$target"
    PARTIAL=
    say "Verified USB SHA256: $target $actual"
}
make_temp() {
    local suffix
    while :; do
        TMP_WORK=$(mktemp -d "${TMPDIR%/}/mactl-usb.XXXXXX")
        suffix=${TMP_WORK##*.}
        if [[ "$suffix" =~ ^[A-Za-z0-9]{6,12}$ ]] && [[ "$suffix" =~ [A-Z0-9] ]]; then break; fi
        rmdir "$TMP_WORK"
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
    actual_parent=$(cd "$(dirname "$TMP_WORK")" && pwd -P) || {
        say "WARNING: cannot verify temporary parent; nothing removed: $TMP_WORK" >&2
        return 1
    }
    suffix=${TMP_WORK##*.}
    if [[ "$TMP_WORK" != /* ]] || [ "$actual_parent" != "$expected_parent" ] || \
        [ -L "$TMP_WORK" ] || [[ "${TMP_WORK##*/}" != "mactl-usb.$suffix" ]] || \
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
            say "DELETE stale partial: $file size=$(size_bytes "$file") bytes"
            /bin/rm -- "$file"
        done
    done
}
on_exit() {
    local result=$?
    trap - EXIT
    if [ -n "$PARTIAL" ]; then
        /bin/rm -f -- "$PARTIAL"
        PARTIAL=
    fi
    if [ -n "$TMP_WORK" ]; then
        say "Temporary download retained after failure: $TMP_WORK"
        say "Recreate: gh run download $RUN_ID --repo $REPO --name ${CURRENT_ARTIFACT:-unknown} --dir <empty-directory> (NoahBSakane token required)"
    fi
    [ "$result" -eq 0 ] || say "FAILED: exit=$result; no subsequent deletion is performed"
    if [ "$result" -ne 0 ]; then exit 1; fi
    exit 0
}
run_update() {
    local i name source expected manifest iso relative count total line digest filename file keep old bytes
    clean_stale_partials
    for i in 0 1; do
        name=${WIN_NAMES[$i]}
        source="$SOURCE_DIR/$name"
        progress "$((i + 1))" "$name" "$(size_bytes "$source")"
        copy_verified "$source" "$USB_ROOT/ISO/installer/$name" "${WIN_HASHES[$i]}"
    done
    for name in "${OLD_WINDOWS[@]}"; do
        check_tree
        old="$USB_ROOT/ISO/installer/$name"
        safe_target "$old"
        if [ -f "$old" ]; then
            say "DELETE: $old size=$(size_bytes "$old") bytes"
            /bin/rm -- "$old"
        fi
    done
    i=2
    for name in "${ARTIFACTS[@]}"; do
        CURRENT_ARTIFACT=$name
        make_temp
        gh_user run download "$RUN_ID" --repo "$REPO" --name "$name" --dir "$TMP_WORK"
        [ -z "$(find "$TMP_WORK" -type l -print)" ] || die "symlink in artifact: $name"
        manifest='' iso='' count=0 total=0
        while IFS= read -r file; do
            bytes=$(size_bytes "$file")
            total=$((total + bytes))
            [ "$total" -le "$ARTIFACT_CAP" ] || die "artifact exceeds 16 GiB cap: $name"
            case "${file##*/}" in
                SHA256SUMS) [ -z "$manifest" ] || die "multiple SHA256SUMS: $name"; manifest=$file ;;
                *.iso) iso=$file; count=$((count + 1)) ;;
            esac
        done < <(find "$TMP_WORK" -type f -print)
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
                expected=$(printf '%s' "$digest" | tr A-F a-f)
                count=$((count + 1))
            fi
        done < "$manifest"
        [ "$count" -eq 1 ] || die "ISO needs exactly one SHA256SUMS entry: $iso"
        [ "$(hash_file "$iso")" = "$expected" ] || die "download SHA256 mismatch: $iso"
        filename=${iso##*/}
        if [ "${NEW_COUNT}" -gt 0 ]; then
            for file in "${NEW_BOOTKIT[@]}"; do [ "$file" != "$filename" ] || die "duplicate ISO name: $filename"; done
        fi
        i=$((i + 1))
        progress "$i" "$filename" "$(size_bytes "$iso")"
        copy_verified "$iso" "$USB_ROOT/ISO/live/$filename" "$expected"
        NEW_BOOTKIT[NEW_COUNT]=$filename
        NEW_COUNT=$((NEW_COUNT + 1))
        # Confirm the exact run/name can still be downloaded by the same command.
        artifact_available "$name"
        say "Reproducible: gh run download $RUN_ID --repo $REPO --name $name --dir <empty-directory> (NoahBSakane token required)"
        clean_temp
    done
    [ "${NEW_COUNT}" -eq 6 ] || die 'six verified bootkit ISO names required before cleanup'
    for old in "$USB_ROOT"/ISO/live/bootkit-linux-*.iso; do
        [ -e "$old" ] || [ -L "$old" ] || continue
        keep=no
        for name in "${NEW_BOOTKIT[@]}"; do [ "${old##*/}" != "$name" ] || keep=yes; done
        if [ "$keep" = no ]; then
            check_tree
            safe_target "$old"
            say "DELETE: $old size=$(size_bytes "$old") bytes"
            /bin/rm -- "$old"
        fi
    done
    sync
    say 'DONE: eight destination ISOs verified; obsolete Windows and bootkit ISOs removed'
}

# Read-only modes deliberately do not create/append the log or download artifacts.
if [ "$MODE" = run ]; then
    [ ! -L "$LOG" ] || die "symlink log refused: $LOG"
    exec 3>>"$LOG"
    exec > >(tee -a /dev/fd/3) 2>&1
    say "Started: $(date '+%Y-%m-%d %H:%M:%S %z')"
    trap on_exit EXIT
    trap 'exit 1' INT
    trap 'exit 1' TERM HUP
fi
plan
preflight
if [ "$MODE" = run ]; then
    run_update
elif [ "$MODE" = dry-run ]; then
    say 'DRY RUN: no files written, no downloads, no deletions; use --run to execute'
fi
