#!/bin/sh
# toram の置き換え(auto/bootkit-toram)を、mount と RAM 量だけをスタブにして試す。
# 実デバイスには触れず、媒体と tmpfs は一時ディレクトリで代用する。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-toram.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
# 起動時の auto/config と同じく、live-boot の部品として名前順で標準の後に読まれること。
grep -Fqx 'cp auto/bootkit-toram config/includes.chroot/usr/lib/live/boot/9995-bootkit-toram.sh' "$HERE/auto/config" \
    || fail 'auto/config が置き換えを live-boot の部品として配置しない'
[ "$(printf '%s\n' 9990-toram-todisk.sh 9995-bootkit-toram.sh | LC_ALL=C sort | tail -n 1)" = 9995-bootkit-toram.sh ] \
    || fail '置き換えが標準の定義より先に読まれる'

# 媒体: icewm は 3 層、媒体には使わないイメージと pool もある。
setup() {
    rm -rf "$WORK/m" "$WORK/m_swap" "$WORK/log"
    mkdir -p "$WORK/m/live" "$WORK/m/pool" "$WORK/log"
    for f in filesystem.squashfs 10-diag.squashfs 10-icewm.squashfs 10-lxqt.squashfs; do
        head -c 300000 /dev/urandom > "$WORK/m/live/$f"
    done
    head -c 300000 /dev/urandom > "$WORK/m/pool/big.deb"
    printf '%s\n' filesystem.squashfs 10-diag.squashfs 10-icewm.squashfs > "$WORK/m/live/icewm.module"
    printf '%s\n' filesystem.squashfs 10-diag.squashfs 10-lxqt.squashfs > "$WORK/m/live/lxqt.module"
}

# live-boot の関数と外部コマンドのスタブ。mount/umount は記録だけ残す。
# スタブは読み込んだ auto/bootkit-toram から呼ばれる。
# shellcheck disable=SC2329
run() {
    module=$1 dest=$2 avail=$3 rsync_fails=$4 move_fails=${5:-0} umount_fails=${6:-0} bind_fails=${7:-0}
    (
        LIVE_MEDIA_PATH=live MODULE=$module MODULETORAM='' extension=''
        log_warning_msg() { printf '%s\n' "$*" >> "$WORK/log/warn"; }
        mount() {
            printf '%s\n' "$*" >> "$WORK/log/mount"
            case "$*" in
                *" -o move "*) [ "$move_fails" != 1 ] ;;
                *" -o bind "*) [ "$bind_fails" != 1 ] ;;
                *) return 0 ;;
            esac
        }
        umount() {
            printf '%s\n' "$*" >> "$WORK/log/umount"
            if [ "$umount_fails" = 1 ] && [ "$1" = "$WORK/m" ]; then
                return 1
            fi
        }
        if [ "$rsync_fails" = 1 ]; then
            rsync() { return 23; }
        fi
        # shellcheck source=auto/bootkit-toram
        . "$HERE/auto/bootkit-toram"
        bootkit_toram_available() { printf '%s\n' "$avail"; }
        bootkit_toram_stock=$WORK/stock.sh
        bootkit_toram_console=/dev/null
        copy_live_to "$WORK/m" "$dest" > /dev/null 2>&1
    ) 1>/dev/null
}
# shellcheck disable=SC2016
printf '%s\n' 'copy_live_to() { printf "%s\n" "$*" > "$WORK/log/stock"; return 0; }' > "$WORK/stock.sh"
export WORK

# 十分な RAM: icewm の 3 層と icewm.module だけをコピーし、媒体と入れ替える。
setup
run icewm ram 9999999 0 || fail 'RAM が足りるのに失敗した'
copied=$(cd "$WORK/m_swap/live" 2>/dev/null && find . -type f | LC_ALL=C sort | tr '\n' ' ')
[ "$copied" = './10-diag.squashfs ./10-icewm.squashfs ./filesystem.squashfs ./icewm.module ' ] \
    || fail "コピーしたファイルが違う: $copied"
[ ! -e "$WORK/m_swap/pool" ] || fail '使わない pool までコピーした'
for f in filesystem.squashfs 10-diag.squashfs 10-icewm.squashfs icewm.module; do
    cmp "$WORK/m/live/$f" "$WORK/m_swap/live/$f" || fail "$f の内容が違う"
done
grep -q '^-t tmpfs -o size=[0-9]*k tmpfs ' "$WORK/log/mount" || fail 'tmpfs を大きさ付きでマウントしない'
size=$(sed -n 's/^-t tmpfs -o size=\([0-9]*\)k.*/\1/p' "$WORK/log/mount")
used=$(du -k "$WORK/m/live/filesystem.squashfs" "$WORK/m/live/10-diag.squashfs" "$WORK/m/live/10-icewm.squashfs" "$WORK/m/live/icewm.module" | awk '{s+=$1} END {print s}')
[ "$size" -ge "$used" ] || fail "tmpfs ($size KiB) がコピー量 ($used KiB) より小さい"
grep -Fqx "$WORK/m" "$WORK/log/umount" || fail '媒体を外さない'
grep -Fqx -- "-r -o move $WORK/m_swap $WORK/m" "$WORK/log/mount" || fail 'tmpfs を媒体の位置に移さない'
[ ! -e "$WORK/log/stock" ] || fail '標準の定義を呼んだ'

# move に失敗したら、RAM の写しを bind で見せて起動を続ける。
setup
run icewm ram 9999999 0 1 || fail 'move の失敗を bind で補えない'
grep -Fqx -- "-r -o bind $WORK/m_swap $WORK/m" "$WORK/log/mount" || fail 'move に失敗したときに bind で見せない'
[ -d "$WORK/m_swap" ] || fail 'bind で見せた RAM の写しを消した'
grep -q 'bind' "$WORK/log/warn" || fail 'move の失敗を記録しない'

# move も bind も失敗したら、警告して 0 以外を返す。
setup
if run icewm ram 9999999 0 1 0 1; then fail 'move も bind も失敗したのに成功を返した'; fi
grep -q 'cannot move' "$WORK/log/warn" || fail 'move と bind の失敗を記録しない'
[ -d "$WORK/m_swap" ] || fail 'RAM の写しを消した'

# 媒体を外せないときも、RAM の写しを bind で見せて起動を続ける。
setup
run icewm ram 9999999 0 0 1 || fail 'umount の失敗を bind で補えない'
grep -Fqx "$WORK/m" "$WORK/log/umount" || fail '媒体を外そうとしない'
if grep -q -- '-o move' "$WORK/log/mount"; then fail '媒体を外せないのに move した'; fi
grep -Fqx -- "-r -o bind $WORK/m_swap $WORK/m" "$WORK/log/mount" || fail '媒体を外せないときに bind で見せない'
[ -d "$WORK/m_swap" ] || fail 'bind で見せた RAM の写しを消した'
grep -q 'bind' "$WORK/log/warn" || fail 'umount の失敗を記録しない'

# RAM 不足: 何もマウントせず、媒体から起動する。
setup
need=$(( used + used / 50 + 1024 + 524288 ))
if run icewm ram $(( need - 1 )) 0; then fail 'RAM 不足で成功を返した'; fi
[ ! -e "$WORK/log/mount" ] || fail 'RAM 不足なのにマウントした'
[ ! -e "$WORK/m_swap" ] || fail 'RAM 不足なのに作業ディレクトリを残した'
grep -q 'not enough memory' "$WORK/log/warn" || fail 'RAM 不足を記録しない'
setup
run icewm ram "$need" 0 || fail '必要量ちょうどで失敗した'

# コピーの失敗: tmpfs を外し、媒体は外さずに媒体から起動する。
setup
if run icewm ram 9999999 1; then fail 'コピーの失敗で成功を返した'; fi
grep -Fqx "$WORK/m_swap" "$WORK/log/umount" || fail '失敗した tmpfs を外さない'
if grep -Fqx "$WORK/m" "$WORK/log/umount"; then fail 'コピーに失敗したのに媒体を外した'; fi
if grep -q -- '-o move' "$WORK/log/mount"; then fail 'コピーに失敗したのに媒体と入れ替えた'; fi
grep -q 'copying to RAM failed' "$WORK/log/warn" || fail 'コピーの失敗を記録しない'

# モジュールの層が欠けている: コピーせずに媒体から起動する。
setup
rm "$WORK/m/live/10-icewm.squashfs"
if run icewm ram 9999999 0; then fail '層が欠けているのに成功を返した'; fi
[ ! -e "$WORK/log/mount" ] || fail '層が欠けているのにマウントした'
setup
printf '%s\n' filesystem.squashfs ../pool/big.deb > "$WORK/m/live/icewm.module"
if run icewm ram 9999999 0; then fail 'live の外を指すモジュールで成功を返した'; fi
[ ! -e "$WORK/log/mount" ] || fail 'live の外を指すモジュールでマウントした'

# モジュールがない・todisk・toram=<ファイル>: 標準の定義に任せる。
setup
run nosuch ram 9999999 0 || fail 'モジュールがないときに標準の定義の結果を返さない'
grep -Fqx "$WORK/m ram" "$WORK/log/stock" || fail 'モジュールがないときに標準の定義を呼ばない'
setup
run icewm /dev/sdz 9999999 0 || fail 'todisk で標準の定義の結果を返さない'
grep -Fqx "$WORK/m /dev/sdz" "$WORK/log/stock" || fail 'todisk で標準の定義を呼ばない'
setup
(
    LIVE_MEDIA_PATH=live MODULE=icewm MODULETORAM=10-icewm.squashfs extension=''
    # shellcheck source=auto/bootkit-toram
    . "$HERE/auto/bootkit-toram"
    bootkit_toram_stock=$WORK/stock.sh
    copy_live_to "$WORK/m" ram
) || fail 'toram=<ファイル> で標準の定義の結果を返さない'
grep -Fqx "$WORK/m ram" "$WORK/log/stock" || fail 'toram=<ファイル> で標準の定義を呼ばない'
printf '%s\n' 'test-toram: OK'
