#!/bin/sh
# BIOS 導入で grub-installer の前に shim と署名付き GRUB を外す hook を試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
hook=$HERE/config/includes.installer/usr/lib/post-base-installer.d/50bootkit-bios-grub
WORK=$(mktemp -d "$HERE/test-bios-grub.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[ -x "$hook" ] || fail '実行権限がない'
mkdir -p "$WORK/bin"
cat > "$WORK/bin/in-target" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$CALLS"
[ -z "${IN_TARGET_FAIL:-}" ] || exit 1
STUB
chmod +x "$WORK/bin/in-target"
PATH=$WORK/bin:$PATH
CALLS=$WORK/calls
export CALLS
info=$WORK/target/var/lib/dpkg/info
make_target() {
    rm -rf "$WORK/target"
    mkdir -p "$info"
    for name in "$@"; do : > "$info/$name.list"; done
}
run() {
    : > "$CALLS"
    BOOTKIT_TARGET=$WORK/target BOOTKIT_ARCH=$1 BOOTKIT_IGNORE_UEFI=$WORK/ignore_uefi \
        "$hook" > "$WORK/output" 2>&1 || fail "$1: 終了コードが 0 でない"
}
diag='grub-efi-amd64-bin grub-efi-amd64-unsigned grub-efi-amd64-signed shim-signed:amd64 shim-unsigned:amd64 shim-helpers-amd64-signed shim-signed-common mokutil'
# shellcheck disable=SC2086
make_target $diag
expected='dpkg --purge --force-remove-protected shim-signed shim-helpers-amd64-signed shim-signed-common shim-unsigned grub-efi-amd64-signed mokutil'
for arch in amd64/generic amd64/mac; do
    run "$arch"
    [ "$(cat "$CALLS")" = "$expected" ] || fail "$arch: 外す対象が違う: $(cat "$CALLS")"
done
run amd64/efi
[ ! -s "$CALLS" ] || fail 'UEFI で外した'
: > "$WORK/ignore_uefi"
run amd64/efi
[ "$(cat "$CALLS")" = "$expected" ] || fail 'ignore_uefi のとき外さない'
rm -f "$WORK/ignore_uefi"
for arch in arm64/efi i386/generic; do
    run "$arch"
    [ ! -s "$CALLS" ] || fail "$arch: 対象外で外した"
done
make_target grub-efi-amd64-bin grub-efi-amd64-unsigned
run amd64/generic
[ ! -s "$CALLS" ] || fail 'shim も署名付き GRUB もないのに呼んだ'
make_target grub-efi-amd64-signed
run amd64/generic
[ "$(cat "$CALLS")" = 'dpkg --purge --force-remove-protected grub-efi-amd64-signed' ] || fail "署名付き GRUB だけのとき: $(cat "$CALLS")"
IN_TARGET_FAIL=1
export IN_TARGET_FAIL
run amd64/generic
grep -q 'could not purge the UEFI boot packages' "$WORK/output" || fail '失敗の警告がない'
unset IN_TARGET_FAIL
# Calamares の BIOS 導入: 入っている UEFI 用の GRUB・shim と mokutil を外す。UEFI 起動なら何もしない。
remover=$HERE/config/includes.installer/usr/lib/bootkit/remove-bios-efi-boot
cat > "$WORK/bin/chroot" <<'STUB'
#!/bin/sh
shift
case "$1" in
    dpkg-query) grep -qx "$5" "$INSTALLED" && printf 'ii ' ;;
    dpkg) printf '%s\n' "$*" >> "$CALLS" ;;
esac
STUB
chmod +x "$WORK/bin/chroot"
INSTALLED=$WORK/installed
export INSTALLED
printf '%s\n' shim-signed grub-efi-amd64-signed grub-efi-amd64-bin mokutil grub-pc > "$INSTALLED"
: > "$CALLS"
BOOTKIT_EFI_DIR=$WORK/no-efi sh "$remover" "$WORK/target" > "$WORK/output" 2>&1 || fail 'remove-bios-efi-boot が失敗した'
[ "$(cat "$CALLS")" = 'dpkg --purge --force-remove-protected shim-signed grub-efi-amd64-signed grub-efi-amd64-bin mokutil' ] ||
    fail "remove-bios-efi-boot の外す対象が違う: $(cat "$CALLS")"
mkdir -p "$WORK/efi"
: > "$CALLS"
BOOTKIT_EFI_DIR=$WORK/efi sh "$remover" "$WORK/target" > "$WORK/output" 2>&1 || fail 'UEFI で失敗した'
[ ! -s "$CALLS" ] || fail 'UEFI 起動で外した'
echo 'ok: test-bios-grub'
