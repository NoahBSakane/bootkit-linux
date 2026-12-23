#!/bin/sh
# mataPad の導入先の mdadm.conf に ARRAY 行を書くスクリプトと、それを呼ぶ finish-install の hook を試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
script=$HERE/config/includes.installer/usr/lib/bootkit/mdadm-arrays
hook=$HERE/config/includes.installer/usr/lib/finish-install.d/08bootkit-machine
WORK=$(mktemp -d "$HERE/test-mdadm-arrays.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[ -x "$script" ] || fail 'mdadm-arrays に実行権限がない'
mkdir -p "$WORK/bin" "$WORK/root/etc/mdadm"
cat > "$WORK/bin/mdadm" <<'STUB'
#!/bin/sh
[ "$*" = '--detail --scan' ] || exit 2
[ -z "${MOCK_FAIL:-}" ] || exit 1
cat "$MOCK_SCAN"
STUB
chmod +x "$WORK/bin/mdadm"
conf=$WORK/root/etc/mdadm/mdadm.conf
scan=$WORK/scan
export MOCK_SCAN="$scan"
run() { PATH="$WORK/bin:$PATH" sh "$script" "$WORK/root"; }
printf '%s\n' '# mdadm.conf' 'HOMEHOST <system>' 'MAILADDR root' > "$conf"
printf '%s\n' 'ARRAY /dev/md/0 metadata=1.2 UUID=11111111:22222222:33333333:44444444' > "$scan"
run || fail '終了状態が 0 でない'
[ "$(cat "$conf")" = "$(printf '%s\n' '# mdadm.conf' 'HOMEHOST <system>' 'MAILADDR root' \
    'ARRAY /dev/md/0 metadata=1.2 UUID=11111111:22222222:33333333:44444444')" ] || fail 'ARRAY 行を足さない'
[ ! -e "$conf.bootkit" ] || fail '作業用のファイルが残った'
# OS だけ入れ直すと UUID が変わる。古い行は消し、組まれている RAID の行だけにする。
printf '%s\n' 'ARRAY /dev/md/0 metadata=1.2 UUID=aaaaaaaa:bbbbbbbb:cccccccc:dddddddd' \
    'ARRAY /dev/md/data metadata=1.2 UUID=eeeeeeee:ffffffff:00000000:11111111' > "$scan"
run
[ "$(grep -c '^ARRAY' "$conf")" = 2 ] || fail '古い ARRAY 行が残った'
grep -q 'UUID=aaaaaaaa' "$conf" || fail '新しい ARRAY 行がない'
grep -qx 'MAILADDR root' "$conf" || fail 'ほかの行を消した'
# RAID が無い・mdadm が失敗した・設定が無いときは、書き換えずに失敗を返す。
cp "$conf" "$WORK/before"
: > "$scan"
if run 2>/dev/null; then fail 'RAID が無いのに成功した'; fi
cmp "$WORK/before" "$conf" || fail 'RAID が無いのに書き換えた'
printf 'ARRAY /dev/md/0 UUID=x\n' > "$scan"
if MOCK_FAIL=1 run 2>/dev/null; then fail 'mdadm の失敗を無視した'; fi
cmp "$WORK/before" "$conf" || fail 'mdadm の失敗で書き換えた'
# 一時ファイルを書けなければ、mdadm.conf を残して失敗する。
mkdir "$conf.bootkit"
if run 2>/dev/null; then fail '一時ファイルを書けないのに成功した'; fi
cmp "$WORK/before" "$conf" || fail '一時ファイルを書けないときに書き換えた'
rmdir "$conf.bootkit"
rm "$conf"
if run 2>/dev/null; then fail 'mdadm.conf が無いのに成功した'; fi
# finish-install の hook が呼び、失敗しても導入を止めない。
# shellcheck disable=SC2016
grep -Fqx 'if [ "$flavor" = matapad ] && ! /usr/lib/bootkit/mdadm-arrays /target; then' "$hook" || fail 'hook が mdadm-arrays を呼ばない'
echo 'ALL PASS: mdadm.conf の ARRAY 行・古い行の置き換え・失敗時は書き換えない'
