#!/bin/sh
# Real POSIX sh/tar copies; only Linux-only mount/attributes/devices are mocked.
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
script=${BOOTKIT_LAYER_SCRIPT:-$HERE/config/includes.installer/usr/lib/live-installer.d/00bootkit-layer}
WORK=$(mktemp -d "$HERE/test-installer-layer.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
mkdir -p "$WORK/bin" "$WORK/source" "$WORK/target" "$WORK/live" "$WORK/tmp" "$WORK/diag"
cat > "$WORK/bin/mount" <<'STUB'
#!/bin/sh
[ "$1 $2 $3 $4" = '-t squashfs -o loop,ro' ] || exit 1
image=${5##*/}
printf '%s\n' "$image" >> "$IMAGES"
[ "${MOUNT_FAIL:-}" != "$image" ] || exit 1
case "$image" in
    10-diag.squashfs) SOURCE=$DIAG ;;
    10-storage.squashfs|10-dynamata.squashfs) SOURCE=$STORAGE ;;
esac
printf 'mount\n' >> "$CALLS"
(cd "$SOURCE" && tar cf - .) | (cd "$6" && tar xf -)
STUB
cat > "$WORK/bin/umount" <<'STUB'
#!/bin/sh
# Detect cleanup attempting to unmount its own current working directory.
case "$PWD/" in "$1/"*) exit 1 ;; esac
printf 'umount\n' >> "$CALLS"
STUB
cat > "$WORK/bin/find" <<'STUB'
#!/bin/sh
case " $* " in
    *' -type c '*)
        if [ "${WHITEOUT:-0}" = 1 ] && [ -f "$1/usr/bin/gui" ]; then
            exec sh -c "$7" sh "$1/fake-whiteout"
        fi
        exit 0 ;;
esac
exec "$REAL_FIND" "$@"
STUB
cat > "$WORK/bin/mknod" <<'STUB'
#!/bin/sh
[ "$2" = p ] || exit 1
exec "$REAL_MKFIFO" "$1"
STUB
cat > "$WORK/bin/ls" <<'STUB'
#!/bin/sh
case "$*" in
    *fake-whiteout) printf '%s\n' 'crw------- 1 0 0 0, 0 Oct 29 00:00 fake-whiteout'; exit 0 ;;
esac
exec "$REAL_LS" "$@"
STUB
cat > "$WORK/bin/tar" <<'STUB'
#!/bin/sh
for arg do
    case "$arg" in --*) echo 'udeb tar: long options disabled' >&2; exit 2 ;; esac
done
exec "$REAL_TAR" "$@"
STUB
for tool in stat mkfifo; do
    printf '#!/bin/sh\necho "udeb: applet disabled" >&2\nexit 127\n' > "$WORK/bin/$tool"
done
cat > "$WORK/bin/getfattr" <<'STUB'
#!/bin/sh
printf '%s\n' '# file: ./usr/bin/gui' 'security.capability=0sAAAA' 
if [ "${OPAQUE:-0}" = 1 ] && [ -f ./usr/bin/gui ]; then
    printf '%s\n' 'trusted.overlay.opaque="y"'
fi
exit 0
STUB
cat > "$WORK/bin/setfattr" <<'STUB'
#!/bin/sh
printf 'attrs\n' >> "$CALLS"
STUB
chmod +x "$WORK/bin/"*
REAL_FIND=$(command -v find)
REAL_TAR=$(command -v tar)
REAL_LS=$(command -v ls)
REAL_MKFIFO=$(command -v mkfifo)
export REAL_FIND REAL_TAR REAL_LS REAL_MKFIFO
PATH=$WORK/bin:$PATH
SOURCE=$WORK/source DIAG=$WORK/diag STORAGE=$WORK/storage CALLS=$WORK/calls IMAGES=$WORK/images
BOOTKIT_LAYER_STAMP=$WORK/installed
BOOTKIT_CMDLINE=$WORK/cmdline BOOTKIT_MEDIUM=$WORK/live BOOTKIT_TARGET=$WORK/target
BOOTKIT_TMPDIR=$WORK/tmp BOOTKIT_SYSLOG=$WORK/syslog BOOTKIT_NO_TTY=1
export PATH SOURCE DIAG STORAGE CALLS IMAGES BOOTKIT_LAYER_STAMP BOOTKIT_CMDLINE BOOTKIT_MEDIUM BOOTKIT_TARGET BOOTKIT_TMPDIR BOOTKIT_SYSLOG BOOTKIT_NO_TTY
fail() { echo "FAIL: $*" >&2; cat "$WORK/output" >&2; cat "$CALLS" >&2; exit 1; }
for path in boot/kernel etc/fstab etc/crypttab etc/default/locale var/cache/apt/pkg var/lib/apt/lists/pkg usr/bin/gui; do
    mkdir -p "$SOURCE/$(dirname "$path")"
    printf 'layer\n' > "$SOURCE/$path"
done
ln "$SOURCE/usr/bin/gui" "$SOURCE/usr/bin/gui-link"
ln "$SOURCE/usr/bin/gui" "$SOURCE/etc/gui-hardlink"
chmod 750 "$SOURCE/etc"
chmod 710 "$SOURCE/etc/default"
ln -s gui "$SOURCE/usr/bin/gui-symlink"
chmod 755 "$SOURCE/usr/bin/gui"
for flavor in diag icewm lxqt icewm-matapad; do printf 'image\n' > "$WORK/live/10-$flavor.squashfs"; done
run() {
    : > "$CALLS"
    : > "$IMAGES"
    : > "$WORK/syslog"
    printf '%s\n' "$1" > "$WORK/cmdline"
    sh "$script" > "$WORK/output" 2>&1 || fail 'hook stopped installer'
    [ -z "$(ls -A "$WORK/tmp")" ] || fail 'workspace/mount not cleaned'
}
mkdir -p "$DIAG/usr/bin" "$DIAG/var/lib/dpkg" "$WORK/target/var/lib/dpkg"
mkdir -p "$DIAG/var/log/sysstat"
printf '%s\n' base diag > "$DIAG/var/lib/dpkg/status"
touch "$DIAG/usr/bin/diagnostic"
for cmdline in 'boot=live' '' 'bootkit.flavor=cli' 'bootkit.flavor=unknown' 'xbootkit.flavor=icewm'; do
    run "$cmdline"
    [ "$(cat "$IMAGES")" = '10-diag.squashfs' ] || fail "unexpected layer for $cmdline"
    [ -f "$WORK/target/usr/bin/diagnostic" ] || fail 'diagnostic layer not copied'
    [ -d "$WORK/target/var/log/sysstat" ] || fail 'package log directory not copied'
    cmp "$DIAG/var/lib/dpkg/status" "$WORK/target/var/lib/dpkg/status"
    grep -q 'flavor=diag .*layer applied' "$WORK/syslog" || fail 'diag layer not applied'
done
for flavor in icewm lxqt; do
    for path in etc/fstab etc/crypttab etc/default/locale; do
        mkdir -p "$WORK/target/$(dirname "$path")"
        printf 'installer\n' > "$WORK/target/$path"
    done
    mkdir -p "$SOURCE/var/lib/dpkg"
    printf '%s\n' base diag "$flavor" > "$SOURCE/var/lib/dpkg/status"
    run "auto=true bootkit.flavor=$flavor priority=critical"
    [ -f "$WORK/target/usr/bin/gui" ] || fail 'selected layer not copied'
    [ -x "$WORK/target/usr/bin/gui" ] || fail 'mode lost'
    [ "$(cat "$IMAGES")" = "$(printf '%s\n' 10-diag.squashfs "10-$flavor.squashfs")" ] || fail 'unexpected layer sequence'
    [ -f "$WORK/target/usr/bin/diagnostic" ] || fail 'diagnostic files missing from GUI'
    cmp "$SOURCE/var/lib/dpkg/status" "$WORK/target/var/lib/dpkg/status"
    # shellcheck disable=SC3013
    [ "$WORK/target/usr/bin/gui" -ef "$WORK/target/usr/bin/gui-link" ] || fail 'hardlink lost'
    # shellcheck disable=SC3013
    [ "$WORK/target/usr/bin/gui" -ef "$WORK/target/etc/gui-hardlink" ] || fail 'cross-directory hardlink lost'
    python3 - "$WORK/target" <<'PYTHON'
import os
import stat
import sys
assert stat.S_IMODE(os.stat(sys.argv[1] + '/etc').st_mode) == 0o750
assert stat.S_IMODE(os.stat(sys.argv[1] + '/etc/default').st_mode) == 0o710
PYTHON
    [ -L "$WORK/target/usr/bin/gui-symlink" ] || fail 'symlink lost'
    for path in etc/fstab etc/crypttab etc/default/locale; do
        [ "$(cat "$WORK/target/$path")" = installer ] || fail "excluded $path overwritten"
    done
    for path in boot/kernel var/cache/apt/pkg var/lib/apt/lists/pkg; do
        [ ! -e "$WORK/target/$path" ] || fail "excluded $path copied"
    done
    [ "$(cat "$CALLS")" = "$(printf 'mount\nattrs\numount\nmount\nattrs\numount')" ] || fail 'mount/attrs/cleanup missing'
    grep -q "flavor=$flavor bytes=6 seconds=.*layer applied" "$WORK/syslog" || fail 'metrics missing'
    grep -q 'flavor=diag .*layer applied' "$WORK/syslog" || fail 'diag layer not applied before GUI'
    rm -rf "$WORK/target/usr"
done
mv "$WORK/live/10-icewm.squashfs" "$WORK/live/saved"
run 'bootkit.flavor=icewm'
grep -q 'layer missing; keeping CLI' "$WORK/output" || fail 'missing layer warning absent'
[ "$(cat "$IMAGES")" = "10-diag.squashfs" ] || fail 'missing layer mounted'
mv "$WORK/live/saved" "$WORK/live/10-icewm.squashfs"
MOUNT_FAIL=10-icewm.squashfs; export MOUNT_FAIL
run 'bootkit.flavor=icewm'
grep -q 'mount failed; keeping CLI' "$WORK/output" || fail 'mount failure warning absent'
MOUNT_FAIL=10-diag.squashfs
run 'bootkit.flavor=icewm'
grep -q 'flavor=diag .*mount failed; keeping CLI' "$WORK/output" || fail 'diag mount failure warning absent'
[ "$(cat "$IMAGES")" = '10-diag.squashfs' ] || fail 'GUI mount attempted after diag mount failure'
[ ! -e "$WORK/target/usr/bin/gui" ] || fail 'GUI copied after diag mount failure'
unset MOUNT_FAIL
for condition in WHITEOUT OPAQUE; do
    export "$condition=1"
    run 'bootkit.flavor=icewm'
    [ ! -e "$WORK/target/usr/bin/gui" ] || fail "$condition layer copied"
    grep -Eq 'whiteout.*keeping CLI' "$WORK/output" || fail "$condition warning absent"
    [ "$(cat "$CALLS")" = "$(printf 'mount\nattrs\numount\nmount\numount')" ] || fail "$condition cleanup absent"
    unset "$condition"
done
mkdir -p "$SOURCE/etc/skel" "$SOURCE/var/lib/dpkg" "$STORAGE/usr/bin" "$STORAGE/var/lib/dpkg"
printf '%s\n' 'keep this line' 'if something; then exec startx; fi' > "$SOURCE/etc/skel/.bash_profile"
printf '%s\n' base icewm > "$SOURCE/var/lib/dpkg/status"
printf '%s\n' base icewm cockpit > "$STORAGE/var/lib/dpkg/status"
touch "$STORAGE/usr/bin/cockpit"
printf 'image\n' > "$WORK/live/10-storage.squashfs"
rm -rf "$WORK/target/usr"
printf '%s\n' base > "$WORK/target/var/lib/dpkg/status"
run 'bootkit.flavor=matapad'
[ "$(cat "$IMAGES")" = "$(printf '%s\n' 10-icewm-matapad.squashfs 10-storage.squashfs)" ] || fail 'wrong layer order'
if [ ! -f "$WORK/target/usr/bin/gui" ] || [ ! -f "$WORK/target/usr/bin/cockpit" ]; then
    fail 'two layers not copied'
fi
[ ! -e "$WORK/target/usr/bin/diagnostic" ] || fail 'diagnostic files copied to mataPad'
cmp "$STORAGE/var/lib/dpkg/status" "$WORK/target/var/lib/dpkg/status"
grep -q 'flavor=icewm-matapad .*layer applied' "$WORK/syslog" || fail 'icewm-matapad layer not applied'
grep -q 'flavor=storage .*layer applied' "$WORK/syslog" || fail 'storage layer not applied'
if grep -q 'flavor=diag ' "$WORK/syslog"; then fail 'diag layer copied to mataPad'; fi
[ "$(cat "$WORK/target/etc/skel/.bash_profile")" = 'keep this line' ] || fail 'GUI starts automatically'
[ "$(cat "$BOOTKIT_LAYER_STAMP")" = installed ] || fail 'completed copy not recorded'
# Dynamata は storage の代わりに自分の層を重ねる。層が欠けていれば完了を記録しない(finish-install が止める)。
printf 'image\n' > "$WORK/live/10-dynamata.squashfs"
printf '%s\n' 'keep this line' 'if something; then exec startx; fi' > "$SOURCE/etc/skel/.bash_profile"
run 'bootkit.flavor=dynamata'
[ "$(cat "$IMAGES")" = "$(printf '%s\n' 10-icewm-matapad.squashfs 10-dynamata.squashfs)" ] || fail 'wrong Dynamata layers'
[ "$(cat "$WORK/target/etc/skel/.bash_profile")" = 'keep this line' ] || fail 'GUI starts automatically on Dynamata'
[ "$(cat "$BOOTKIT_LAYER_STAMP")" = installed ] || fail 'completed Dynamata copy not recorded'
rm "$WORK/live/10-dynamata.squashfs"
printf 'bootkit.flavor=dynamata\n' > "$WORK/cmdline"
if sh "$script" > "$WORK/output" 2>&1; then fail 'missing Dynamata layer accepted'; fi
[ ! -e "$BOOTKIT_LAYER_STAMP" ] || fail 'incomplete Dynamata copy recorded'
sh -n "$script"
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck "$script" "$HERE/auto/assert-additive" "$HERE/tests/test-installer-layer.sh"
fi
echo 'ALL PASS: installer flavors, exclusions, links, fallback, whiteout/opaque, cleanup'
