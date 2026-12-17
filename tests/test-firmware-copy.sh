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
templates=$HERE/config/includes.installer/usr/lib/bootkit/apt-setup-firmware.templates
calls=$WORK/debconf-calls
# 試験用の confmodule。既定では debconf がない環境として、存在しないパスを渡す。
confmodule=$WORK/no-such-confmodule
run() {
    BOOTKIT_TARGET=$target BOOTKIT_FIRMWARE_SRC=$src BOOTKIT_CONFMODULE=$confmodule \
        BOOTKIT_FIRMWARE_TEMPLATES=$templates "$hook" > "$WORK/output" 2>&1 \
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
[ ! -s "$WORK/output" ] || fail "余計な出力: $(cat "$WORK/output")"

# apt-setup/non-free-firmware の質問。50install-firmware が最後に db_set するので、
# この ISO の installer にない質問を、同じ名前・真偽値で登録する。
grep -qx 'Template: apt-setup/non-free-firmware' "$templates" || fail 'テンプレートの名前が違う'
grep -qx 'Type: boolean' "$templates" || fail 'テンプレートの型が真偽値でない'
[ -f "$HERE/config/includes.installer/usr/lib/bootkit/${templates##*/}" ] || fail 'テンプレートの置き場所が違う'
grep -q '/usr/lib/bootkit/apt-setup-firmware.templates' "$hook" || fail 'hook の既定のテンプレートのパスが違う'
# 偽の confmodule。db_get の戻り値は EXISTS で決め、呼び出しを記録する。
confmodule=$WORK/confmodule
cat > "$confmodule" <<'FAKE'
db_get() { echo "get $*" >> "$CALLS"; return "$EXISTS"; }
db_x_loadtemplatefile() { echo "load $*" >> "$CALLS"; return "${LOADRC:-0}"; }
FAKE
export CALLS="$calls"
# 質問がない(cdebconf は 10 を返す)ときは登録する。firmware のディレクトリがなくても行う。
rm -f "$calls"
EXISTS=10 run
[ "$(cat "$calls")" = "get apt-setup/non-free-firmware
load $templates bootkit" ] || fail "質問がないのに正しく登録しなかった: $(cat "$calls")"
[ ! -s "$WORK/output" ] || fail "余計な出力: $(cat "$WORK/output")"
# 質問が既にある(取得元を設定する部品が入った)ときは登録しない。
rm -f "$calls"
EXISTS=0 run
[ "$(cat "$calls")" = "get apt-setup/non-free-firmware" ] || fail "既にある質問を登録し直した: $(cat "$calls")"
# 登録に失敗しても導入は止めず、警告だけ出す。firmware の処理も続ける。
make_dirs
rm -f "$calls"
EXISTS=10 LOADRC=1 run
grep -q 'WARNING: could not register' "$WORK/output" || fail '登録の失敗を警告しなかった'
[ ! -e "$src/plain.bin" ] || fail '登録の失敗の後で firmware の処理を飛ばした'
echo 'ok: test-firmware-copy'
