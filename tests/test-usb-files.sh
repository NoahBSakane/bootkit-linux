#!/bin/sh
# USB のファイルを探す処理(usb-files)を、Ventoy で起動した実機と同じ区画の見え方で試す。
#   - 本物の区画は /sys の番号(8:49・8:50)でしか分からない。8:49 は device-mapper が使っていて直接は開けない。
# 機器・マウントは偽物。名前で開いていないことと、読み取り専用で開くことも確かめる。
# shellcheck disable=SC2015,SC2016
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "$HERE/test-usb-files.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
export WORK
script=$HERE/config/includes.installer/usr/lib/bootkit/usb-files
fail() { printf 'FAIL: %s\n' "$*" >&2; [ ! -f "$WORK/err" ] || cat "$WORK/err" >&2; exit 1; }
mkdir -p "$WORK/bin" "$WORK/dev" "$WORK/run" "$WORK/proc" "$WORK/image" "$WORK/tree"
printf '\tvfat\n\texfat\n' > "$WORK/proc/filesystems"
# 先頭のセクター。FAT16 の印は 54、FAT32 は 82、exFAT は 3 バイト目から。
sector() {
    dd if=/dev/zero of="$WORK/image/$1" bs=512 count=1 2>/dev/null
    printf '%s' "$3" | dd of="$WORK/image/$1" bs=1 seek="$2" conv=notrunc 2>/dev/null
}
sector 8-48 0 disk
sector 8-49 3 'EXFAT   '
sector 8-50 54 'FAT16   '
sector 253-0 0 iso
sector 253-1 3 'EXFAT   '
sector 8-65 82 'FAT32   '
sector 8-1 54 'FAT16   '
block() { # 名前 番号 親
    mkdir -p "$WORK/sys/devices/$3/$1/holders"
    printf '%s\n' "$2" > "$WORK/sys/devices/$3/$1/dev"
    printf '2048\n' > "$WORK/sys/devices/$3/$1/size"
    mkdir -p "$WORK/sys/class/block"
    ln -s "../../devices/$3/$1" "$WORK/sys/class/block/$1"
}
part() { block "$@"; : > "$WORK/sys/devices/$3/$1/partition"; }
dm() { # 名前 番号 dm の名前
    block "$1" "$2" virtual/block
    mkdir -p "$WORK/sys/devices/virtual/block/$1/dm" "$WORK/sys/devices/virtual/block/$1/slaves"
    printf '%s\n' "$3" > "$WORK/sys/devices/virtual/block/$1/dm/name"
}
ventoy_view() {
    rm -rf "$WORK/sys" "$WORK/busy" "$WORK/tree"
    mkdir -p "$WORK/busy" "$WORK/tree/8-49" "$WORK/tree/8-50" "$WORK/tree/253-0/ISO" "$WORK/tree/8-1"
    block sda 8:0 pci0/ata1
    part sda1 8:1 pci0/ata1/sda
    block sdd 8:48 pci0/usb2/2-1
    part sdd1 8:49 pci0/usb2/2-1/sdd
    part sdd2 8:50 pci0/usb2/2-1/sdd
    dm dm-0 253:0 ventoy
    dm dm-1 253:1 VentoyPart
    for n in 0 1; do
        ln -s "../../../../../class/block/sdd1" "$WORK/sys/devices/virtual/block/dm-$n/slaves/sdd1"
        ln -s "../../../../../../../class/block/dm-$n" "$WORK/sys/devices/pci0/usb2/2-1/sdd/sdd1/holders/dm-$n"
    done
    : > "$WORK/busy/8-49"
    ln -s 8-49 "$WORK/tree/253-1"
    printf 'internal\n' > "$WORK/tree/8-1/bootkit-authorized_keys"
    # 名前で開くと ISO が見える(実機で鍵が読めなかった形)。
    cp "$WORK/image/253-0" "$WORK/dev/sdd2"
    cp "$WORK/image/253-1" "$WORK/dev/sdd1"
}
cat > "$WORK/bin/mknod" <<'STUB'
#!/bin/sh
[ "$2" = b ] || exit 1
cp "$WORK/image/$3-$4" "$1"
STUB
cat > "$WORK/bin/mount" <<'STUB'
#!/bin/sh
printf 'mount %s\n' "$*" >> "$WORK/calls"
[ "$1 $3 $4" = '-t -o ro,nodev,nosuid,noexec' ] || exit 1
id=${5##*/}
# util-linux 2.41 は、使用中の区画に対して busy と言わない。
[ ! -e "$WORK/busy/$id" ] || { echo "mount: $6: fsconfig() failed: $5: Can't open blockdev." >&2; exit 32; }
cp -R "$WORK/tree/$id/." "$6/"
STUB
cat > "$WORK/bin/umount" <<'STUB'
#!/bin/sh
printf 'umount\n' >> "$WORK/calls"
find "$1" -mindepth 1 -delete
STUB
cat > "$WORK/bin/dmsetup" <<'STUB'
#!/bin/sh
printf 'dmsetup %s\n' "$*" >> "$WORK/calls"
entry=$WORK/sys/class/block/dm-9
case "$1" in
    create)
        [ "${DM_CREATE_FAIL:-0}" != 1 ] || exit 1
        [ "$3 $4 $5" = '--readonly --noudevsync --table' ] || exit 1
        # shellcheck disable=SC2086
        set -- "$2" $6
        source=$(printf '%s' "$5" | tr ':' '-')
        mkdir -p "$entry/dm"
        printf '%s\n' "$1" > "$entry/dm/name"
        printf '253:9\n' > "$entry/dev"
        cp "$WORK/image/$source" "$WORK/image/253-9"
        ln -s "$source" "$WORK/tree/253-9"
        ;;
    remove) rm -rf "$entry" "$WORK/tree/253-9" ;;
esac
STUB
printf '#!/bin/sh\nprintf "%%s\\n" "sleep $*" >> "$WORK/calls"\n[ ! -x "$WORK/on-sleep" ] || "$WORK/on-sleep"\n' > "$WORK/bin/sleep"
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/modprobe"
printf '#!/bin/sh\nprintf "insmod %%s\\n" "$*" >> "$WORK/calls"\n' > "$WORK/bin/insmod"
chmod +x "$WORK/bin/"*
PATH=$WORK/bin:$PATH
BOOTKIT_SYS=$WORK/sys BOOTKIT_DEV=$WORK/dev BOOTKIT_RUN=$WORK/run BOOTKIT_PROC=$WORK/proc BOOTKIT_MODULES=$WORK/modules
export PATH BOOTKIT_SYS BOOTKIT_DEV BOOTKIT_RUN BOOTKIT_PROC BOOTKIT_MODULES
status=0
run() {
    : > "$WORK/calls"
    rm -f "$WORK/dest"
    status=0
    sh "$script" "$@" > "$WORK/out" 2> "$WORK/err" || status=$?
    if grep '^mount' "$WORK/calls" | grep -Eq '/sd[a-z]'; then fail '区画を名前で開いた'; fi
    if grep '^mount' "$WORK/calls" | grep -q '/8-1 '; then fail '内蔵ディスクを読んだ'; fi
    [ -z "$(ls -A "$WORK/run")" ] || fail '作業場所が残った'
    [ -z "$(find "$WORK/dev" -name 'bootkit*')" ] || fail '機器ファイルが残った'
}
name=bootkit-authorized_keys

# データ区画の bootkit/ を VentoyPart から読む。
ventoy_view
mkdir "$WORK/tree/8-49/bootkit"
printf 'from data\n' > "$WORK/tree/8-49/bootkit/$name"
printf 'from vtoyefi\n' > "$WORK/tree/8-50/$name"
run "$name" "$WORK/dest"
[ "$status" = 0 ] || fail 'VentoyPart から読めない'
[ "$(cat "$WORK/dest")" = 'from data' ] || fail '中身が違う'
[ "$(cat "$WORK/out")" = "VentoyPart:/bootkit/$name" ] || fail '場所の表示が違う'
grep -q 'mount -t exfat .*/253-1 ' "$WORK/calls" || fail 'VentoyPart を exFAT として開いていない'
# 場所だけを聞くときは写さない。
run "$name"
[ "$status" = 0 ] && [ ! -e "$WORK/dest" ] || fail '場所だけの問い合わせ'
# データ区画に無ければ、本物の VTOYEFI(8:50)を番号で開いて直下を読む。使用中の 8:49 は試さない。
rm -r "$WORK/tree/8-49/bootkit"
run "$name" "$WORK/dest"
[ "$status" = 0 ] && [ "$(cat "$WORK/dest")" = 'from vtoyefi' ] || fail '本物の VTOYEFI から読めない'
[ "$(cat "$WORK/out")" = "sdd2:/$name" ] || fail 'VTOYEFI の場所の表示が違う'
if grep -q '/8-49 ' "$WORK/calls"; then fail 'VentoyPart の下の区画も開こうとした'; fi
# VentoyPart が無いときは、使用中のデータ区画を読み取り専用の機器を足して開き、終わったら外す。
ventoy_view
rm -r "$WORK/sys/class/block/dm-1" "$WORK/sys/devices/virtual/block/dm-1"
mkdir "$WORK/tree/8-49/bootkit"
printf 'from data\n' > "$WORK/tree/8-49/bootkit/$name"
run "$name" "$WORK/dest"
[ "$status" = 0 ] && [ "$(cat "$WORK/dest")" = 'from data' ] || fail '使用中のデータ区画を読めない'
grep -q '^dmsetup create bootkit-usb-[0-9]* --readonly --noudevsync --table 0 2048 linear 8:49 0$' "$WORK/calls" || fail '足した機器の指定が違う'
grep -q '^dmsetup remove' "$WORK/calls" || fail '足した機器を外していない'
# 作成に失敗したら、同じ名前のほかの機器を外さない。
ventoy_view
rm -r "$WORK/sys/class/block/dm-1" "$WORK/sys/devices/virtual/block/dm-1"
mkdir "$WORK/tree/8-49/bootkit"
printf 'from data\n' > "$WORK/tree/8-49/bootkit/$name"
export DM_CREATE_FAIL=1
run "$name" "$WORK/dest"
[ "$status" = 1 ] || fail '作成に失敗したときの終了コード'
if grep -q '^dmsetup remove' "$WORK/calls"; then fail '作成に失敗した機器を外そうとした'; fi
unset DM_CREATE_FAIL
# どこにも無いときは 1 で終わり、見た区画を記録する。
ventoy_view
run "$name" "$WORK/dest"
[ "$status" = 1 ] && [ ! -e "$WORK/dest" ] || fail '無いときの終了コード'
grep -q "VentoyPart: no $name (exfat)" "$WORK/err" || fail 'VentoyPart を見た記録がない'
grep -q "sdd2: no $name (vfat)" "$WORK/err" || fail 'VTOYEFI を見た記録がない'
# どの区画も開けなくても止まらず、理由を記録して 1 で終わる。
: > "$WORK/busy/253-1"
: > "$WORK/busy/8-50"
run "$name" "$WORK/dest"
[ "$status" = 1 ] || fail '開けないときの終了コード'
grep -q "sdd2: cannot mount (vfat): .*Can't open blockdev" "$WORK/err" || fail '開けない理由の記録がない'
# 遅れて見えた USB は、待つ指定があれば読む。
ventoy_view
rm -r "$WORK/sys/class/block" "$WORK/sys/devices/pci0/usb2" "$WORK/sys/devices/virtual"
mkdir -p "$WORK/sys/class/block"
cat > "$WORK/on-sleep" <<'STUB'
#!/bin/sh
[ "$(grep -c '^sleep' "$WORK/calls")" = 3 ] || exit 0
mkdir -p "$WORK/sys/devices/usb1/1-1/sde/sde1" "$WORK/tree/8-65"
printf '8:65\n' > "$WORK/sys/devices/usb1/1-1/sde/sde1/dev"
: > "$WORK/sys/devices/usb1/1-1/sde/sde1/partition"
ln -s ../../devices/usb1/1-1/sde/sde1 "$WORK/sys/class/block/sde1"
printf 'late\n' > "$WORK/tree/8-65/bootkit-authorized_keys"
STUB
chmod +x "$WORK/on-sleep"
run "$name" "$WORK/dest"
[ "$status" = 1 ] || fail '待たないのに見つけた'
run --wait 10 "$name" "$WORK/dest"
[ "$status" = 0 ] && [ "$(cat "$WORK/dest")" = late ] || fail '遅れて見えた USB を読めない'
[ "$(grep -c '^sleep' "$WORK/calls")" = 3 ] || fail '見つけたあとも待った'
rm -r "$WORK/on-sleep" "$WORK/sys/class/block/sde1"
run --wait 6 "$name" "$WORK/dest"
[ "$status" = 1 ] && [ "$(grep -c '^sleep' "$WORK/calls")" = 3 ] || fail '待つ時間の上限'
# 見つけたのに写せないときは 2。
ventoy_view
printf 'x\n' > "$WORK/tree/8-50/$name"
: > "$WORK/calls"
status=0
sh "$script" "$name" "$WORK/nosuchdir/dest" > "$WORK/out" 2> "$WORK/err" || status=$?
[ "$status" = 2 ] || fail '写せないときの終了コード'
# Debian Installer には exfat の部品が無いので、ISO の部品を読み込む。
printf '\tvfat\n' > "$WORK/proc/filesystems"
mkdir -p "$WORK/modules/$(uname -r)"
: > "$WORK/modules/$(uname -r)/exfat.ko"
run "$name" "$WORK/dest"
grep -qx "insmod $WORK/modules/$(uname -r)/exfat.ko" "$WORK/calls" || fail 'ISO の exfat.ko を読み込まない'
# 導入時に消す一覧に入っている。
for path in usr/lib/bootkit/usb-files usr/lib/bootkit/usb-keys; do
    grep -Fq "    $path " "$HERE/config/includes.installer/usr/lib/bootkit/remove-live-parts" || fail "導入時に消さない: $path"
done
printf '%s\n' 'ALL PASS: Ventoy の見え方での VentoyPart・本物の VTOYEFI・使用中の区画・遅い USB・読めないとき'
