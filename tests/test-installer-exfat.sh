#!/bin/sh
# Debian Installer 用の exfat.ko を取り出す hook を、偽の apt-get と dpkg-deb で試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
hook=$HERE/config/hooks/live/0800-installer-exfat.hook.binary
WORK=$(mktemp -d "$HERE/test-installer-exfat.XXXXXX")
trap 'rm -rf "${WORK:?}"' 0
trap 'exit 1' HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
version=6.12.1-test
mkdir -p "$WORK/bin" "$WORK/initrd/usr/lib/modules/$version/kernel"
cat > "$WORK/bin/apt-get" <<'STUB'
#!/bin/sh
[ "$1" = download ] || exit 9
[ "$STUB_CASE" != no-package ] || exit 100
: > "${2}_1_all.deb"
STUB
cat > "$WORK/bin/dpkg-deb" <<'STUB'
#!/bin/sh
[ "$1" = -x ] || exit 9
dir=$3/usr/lib/modules/x/kernel/fs/exfat
mkdir -p "$dir"
[ "$STUB_CASE" != no-module ] || exit 0
depends=
magic=$STUB_VERSION
[ "$STUB_CASE" != depends ] || depends=other
[ "$STUB_CASE" != wrong-version ] || magic=6.12.2-other
printf 'ELF\000depends=%s\000vermagic=%s SMP\000' "$depends" "$magic" > "$dir/exfat.ko"
[ "$STUB_CASE" != xz ] || xz "$dir/exfat.ko"
STUB
chmod +x "$WORK/bin/apt-get" "$WORK/bin/dpkg-deb"
STUB_VERSION=$version PATH=$WORK/bin:$PATH
export STUB_VERSION STUB_CASE PATH
cases='plain no-package no-module depends wrong-version no-initrd'
if command -v xz >/dev/null 2>&1; then cases="$cases xz"; fi
for STUB_CASE in $cases; do
    tree=$WORK/$STUB_CASE
    mkdir -p "$tree/install"
    [ "$STUB_CASE" = no-initrd ] ||
        (cd "$WORK/initrd" && find . | cpio -o -H newc 2>/dev/null | gzip) > "$tree/install/initrd.gz"
    status=0
    (cd "$tree" && sh "$hook") > "$WORK/log" 2>&1 || status=$?
    case "$STUB_CASE" in
        plain|xz)
            [ "$status" = 0 ] || { cat "$WORK/log" >&2; fail "$STUB_CASE: 失敗した"; }
            tr '\000' '\n' < "$tree/bootkit/modules/$version/exfat.ko" | grep -qx "vermagic=$version SMP" ||
                fail "$STUB_CASE: 部品が違う"
            ;;
        *) [ "$status" != 0 ] || fail "$STUB_CASE: 使えない部品でもビルドを止めなかった" ;;
    esac
done
[ -x "$hook" ] || fail '実行権限がない'
if command -v shellcheck >/dev/null 2>&1; then shellcheck "$hook" "$0"; fi
echo 'ALL PASS: installer 用の exfat.ko の取り出しと、使えないときのビルドの停止'
