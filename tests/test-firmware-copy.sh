#!/bin/sh
# 50install-firmware の前に、導入先が既に持つ firmware を installer 側から外す hook を試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
hook=$HERE/config/includes.installer/usr/lib/post-base-installer.d/50bootkit-firmware
WORK=$(mktemp -d "$HERE/test-firmware-copy.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[ -x "$hook" ] || fail '実行権限がない'
# 50install-firmware より前に動く(base-installer は名前順に動かす)。
[ "$(printf '%s\n' 50install-firmware 50bootkit-firmware | LC_ALL=C sort | head -n 1)" = 50bootkit-firmware ] \
    || fail '50install-firmware より後に並ぶ'
src=$WORK/src
target=$WORK/target
fw=$target/usr/lib/firmware
alt=$WORK/no-such-dir/alternatives
make_dirs() {
    rm -rf "$src" "$target"
    mkdir -p "$src/sub" "$fw/sub"
    printf 'installer\n' > "$src/regulatory.db"
    printf 'installer\n' > "$src/regulatory.db.p7s"
    printf 'installer\n' > "$src/only-installer.bin"
    printf 'installer\n' > "$src/plain.bin"
    printf 'installer\n' > "$src/.embedded"
    printf 'installer\n' > "$src/sub/a.bin"
    # 導入先は Debian のパッケージと同じく絶対パスのリンクで持つ。installer には
    # /etc/alternatives がないので、存在しないディレクトリを指すリンクで再現する
    # (実在するパスを指すと cp がリンクをたどって外へ書く)。
    ln -s "$alt/regulatory.db" "$fw/regulatory.db"
    ln -s "$alt/regulatory.db.p7s" "$fw/regulatory.db.p7s"
    printf 'target\n' > "$fw/plain.bin"
    printf 'target\n' > "$fw/.embedded"
}
run() {
    BOOTKIT_TARGET=$target BOOTKIT_FIRMWARE_SRC=$src "$hook" > "$WORK/output" 2>&1 \
        || fail '終了コードが 0 でない'
}
make_dirs
run
for name in regulatory.db regulatory.db.p7s plain.bin .embedded; do
    [ ! -e "$src/$name" ] || fail "導入先にある $name を installer 側に残した"
done
[ -f "$src/only-installer.bin" ] || fail '導入先にない firmware を消した'
[ -f "$src/sub/a.bin" ] || fail 'ディレクトリに触った'
[ "$(readlink "$fw/regulatory.db")" = "$alt/regulatory.db" ] || fail '導入先のリンクを変えた'
[ "$(cat "$fw/plain.bin")" = target ] || fail '導入先のファイルを変えた'
[ ! -s "$WORK/output" ] || fail "余計な出力: $(cat "$WORK/output")"

# 50install-firmware の写す処理を、hook の後でそのまま再現して失敗しないこと。
make_dirs
run
# 条件の中では set -e が効かないので、失敗は || exit で拾う。
copy_like_install_firmware() {
    for f in "$src"/*; do
        if [ -e "$f" ]; then
            mkdir -p "$fw/" || return 1
            cp -a "$f" "$fw/" || return 1
        fi
    done
}
copy_like_install_firmware 2> "$WORK/cp-err" || fail "後続の写す処理が失敗した: $(cat "$WORK/cp-err")"
[ -f "$fw/only-installer.bin" ] || fail '導入先にない firmware が写らなかった'
# hook なしでは同じ処理が失敗する(試験が原因を再現していること)。
make_dirs
if copy_like_install_firmware 2>/dev/null; then
    fail 'hook なしでも写す処理が成功した(原因を再現できていない)'
fi

[ ! -e "$WORK/no-such-dir" ] || fail 'リンクの先へ書き込んだ'

# installer に firmware のディレクトリがなければ何もしない。
rm -rf "$src"
run
echo 'ok: test-firmware-copy'
