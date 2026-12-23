#!/bin/sh
# 導入後の束: 導入の最後に導入先へ写す hook(09bootkit-usb)と、初回起動に 1 回だけ走らせる post-bundle を試す。
# 束は試験用の偽物をその場で作る。
# shellcheck disable=SC2015,SC2016
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "$HERE/test-post-bundle.XXXXXX")
trap 'rm -rf "${WORK:?}"' 0
trap 'exit 1' HUP INT TERM
export WORK
installer=$HERE/config/includes.installer/usr/lib
hook=$installer/finish-install.d/09bootkit-usb
fail() { printf 'FAIL: %s\n' "$*" >&2; [ ! -f "$WORK/err" ] || cat "$WORK/err" >&2; exit 1; }
name=bootkit-post-install.tar.gz
mkdir -p "$WORK/lib" "$WORK/usb"
cp "$installer/bootkit/post-bundle" "$installer/bootkit/bootkit-post-bundle.service" "$WORK/lib/"
cat > "$WORK/lib/usb-files" <<'STUB'
#!/bin/sh
[ -f "$WORK/usb/$1" ] || exit 1
if [ -n "${2:-}" ]; then
    [ ! -e "$WORK/copy-fails" ] || exit 2
    cp "$WORK/usb/$1" "$2"
fi
printf 'VentoyPart:/bootkit/%s\n' "$1"
STUB
cat > "$WORK/lib/usb-keys" <<'STUB'
#!/bin/sh
printf 'usb-keys %s\n' "$*" >> "$WORK/calls"
echo 'stdout belongs to debconf'
exit "${KEYS_STATUS:-0}"
STUB
chmod +x "$WORK/lib/"*
cat > "$WORK/confmodule" <<'STUB'
db_get() { [ "$1" = passwd/username ] && RET=${FIXTURE_USER-noah}; }
STUB
printf 'quiet bootkit.flavor=matapad\n' > "$WORK/cmdline"
# 回ごとに新しい導入先と束の置き場を使う。
round=0
run_hook() {
    round=$((round + 1))
    target=$WORK/target$round
    link=$target/etc/systemd/system/multi-user.target.wants/bootkit-post-bundle.service
    log=$target/var/log/bootkit-post-bundle.log
    mkdir -p "$target/var/log" "$target/usr/lib"
    : > "$WORK/calls"
    BOOTKIT_CMDLINE=$WORK/cmdline BOOTKIT_TARGET=$target BOOTKIT_LIB=$WORK/lib BOOTKIT_CONFMODULE=$WORK/confmodule \
        sh "$hook" > "$WORK/out" 2> "$WORK/err" || fail '導入を止めた'
    [ ! -s "$WORK/out" ] || fail '標準出力(debconf)に書いた'
}

# 束が無ければ、鍵だけを入れて何も置かない。
run_hook
grep -Fxq "usb-keys --wait 10 $target noah" "$WORK/calls" || fail '利用者に鍵を入れない'
[ "$(find "$target" | wc -l)" -eq 5 ] || fail '束が無いのに何かを置いた'
# 鍵を入れられなくても、利用者が分からなくても、導入は止めない。
KEYS_STATUS=2 run_hook
grep -q WARNING "$WORK/err" || fail '鍵の失敗を記録しない'
FIXTURE_USER='' run_hook
[ ! -s "$WORK/calls" ] || fail '利用者が無いのに鍵を入れようとした'
# mataPad 以外では何もしない。
printf 'quiet bootkit.flavor=icewm\n' > "$WORK/cmdline"
printf 'fake\n' > "$WORK/usb/$name"
run_hook
[ ! -s "$WORK/calls" ] && [ "$(find "$target" | wc -l)" -eq 5 ] || fail 'mataPad 以外で動いた'
printf 'quiet bootkit.flavor=matapad\n' > "$WORK/cmdline"
# 束があれば写し、初回起動で走るようにする。
run_hook
cmp "$WORK/usb/$name" "$target/opt/bootkit-post-bundle/bundle.tar.gz" || fail '束の写しが違う'
[ "$(find "$target/opt/bootkit-post-bundle" -maxdepth 0 -perm 700)" ] || fail '束の置き場が root 以外にも見える'
[ -x "$target/usr/lib/bootkit/post-bundle" ] || fail '走らせる台本がない'
[ "$(readlink "$link")" = ../bootkit-post-bundle.service ] && [ -f "$target/etc/systemd/system/bootkit-post-bundle.service" ] ||
    fail '初回起動で走るようになっていない'
grep -q 'installer: copied the bundle' "$log" || fail '写した記録がない'
[ "$(find "$log" -perm 600)" ] || fail '記録が root 以外にも見える'
# 既にある 0644 の記録も狭める。
round=$((round + 1))
target=$WORK/target$round
log=$target/var/log/bootkit-post-bundle.log
mkdir -p "$target/var/log" "$target/usr/lib"
: > "$log"; chmod 644 "$log"
: > "$WORK/calls"
BOOTKIT_CMDLINE=$WORK/cmdline BOOTKIT_TARGET=$target BOOTKIT_LIB=$WORK/lib BOOTKIT_CONFMODULE=$WORK/confmodule \
    sh "$hook" > "$WORK/out" 2> "$WORK/err" || fail '既存の記録があると導入を止めた'
[ "$(find "$log" -perm 600)" ] || fail '既存の記録が root 以外にも見える'
# Dynamata は自分の名前の束だけを使う。同じ USB に mataPad の束があっても走らせない。
printf 'quiet bootkit.flavor=dynamata\n' > "$WORK/cmdline"
run_hook
grep -Fxq "usb-keys --wait 10 $target noah" "$WORK/calls" || fail 'Dynamata の利用者に鍵を入れない'
[ "$(find "$target" | wc -l)" -eq 5 ] || fail 'Dynamata に mataPad の束を写した'
printf 'dynamata\n' > "$WORK/usb/bootkit-dynamata-post-install.tar.gz"
run_hook
cmp "$WORK/usb/bootkit-dynamata-post-install.tar.gz" "$target/opt/bootkit-post-bundle/bundle.tar.gz" || fail 'Dynamata の束の写しが違う'
printf 'quiet bootkit.flavor=matapad\n' > "$WORK/cmdline"
# 写せなければ、導入先の記録に残して導入は続ける。
: > "$WORK/copy-fails"
run_hook
grep -q 'could not copy the bundle' "$log" || fail '写せなかった記録がない'
[ ! -L "$link" ] || fail '写せないのに走るようにした'

# 走らせる台本。
make_bundle() { # run.sh の中身
    round=$((round + 1))
    bundle=$WORK/bundle$round
    log=$WORK/log$round
    mkdir -p "$bundle/src/data" "$bundle/dir"
    printf '%s\n' "$1" > "$bundle/src/run.sh"
    printf 'payload\n' > "$bundle/src/data/file"
    tar -C "$bundle/src" -czf "$bundle/dir/bundle.tar.gz" run.sh data
}
run_bundle() {
    status=0
    BOOTKIT_BUNDLE_DIR=$bundle/dir BOOTKIT_BUNDLE_LOG=$log sh "$installer/bootkit/post-bundle" || status=$?
}
# 実行の印が無い run.sh も、束を展開した場所で走る。
make_bundle '#!/bin/sh
echo ran >> "$WORK/ran"; cat data/file; echo problem >&2'
run_bundle
[ "$status" = 0 ] && [ "$(cat "$bundle/dir/result")" = ok ] || fail '束が走らない'
grep -qx payload "$log" && grep -qx problem "$log" || fail '出力が記録に残らない'
[ "$(find "$log" -perm 600)" ] || fail '初回起動の記録が root 以外にも見える'
# 2 回目は走らない。既存の 0644 の記録も狭める。
chmod 644 "$log"
run_bundle
[ "$status" = 0 ] && [ "$(wc -l < "$WORK/ran")" -eq 1 ] || fail '2 回走った'
[ "$(find "$log" -perm 600)" ] || fail '既存の記録が root 以外にも見える'
# 失敗は終了コードとともに記録し、やり直さない。
make_bundle '#!/bin/sh
exit 7'
run_bundle
[ "$status" = 1 ] && grep -q 'FAILED: run.sh exited with 7' "$log" || fail '失敗の記録がない'
[ "$(cat "$bundle/dir/result")" = 'run.sh exited with 7' ] || fail '結果の印がない'
run_bundle
[ "$(grep -c 'run.sh started' "$log")" = 1 ] || fail '失敗した束をやり直した'
# 壊れた束と、run.sh の無い束。
make_bundle ''
printf 'broken\n' > "$bundle/dir/bundle.tar.gz"
run_bundle
[ "$status" = 1 ] && grep -q 'cannot unpack' "$log" || fail '壊れた束'
make_bundle ''
tar -C "$bundle/src" -czf "$bundle/dir/bundle.tar.gz" data
run_bundle
[ "$status" = 1 ] && grep -q 'no run.sh' "$log" || fail 'run.sh の無い束'
# 起動の残りを待たせず、1 回だけの条件がある。
unit=$installer/bootkit/bootkit-post-bundle.service
grep -Fxq 'Type=exec' "$unit" && grep -Fxq 'ConditionPathExists=!/opt/bootkit-post-bundle/ran' "$unit" || fail 'unit の条件'
printf '%s\n' 'ALL PASS: 束の写し・束が無いとき・写せないとき・1 回だけの実行・失敗の記録・導入先の鍵'
