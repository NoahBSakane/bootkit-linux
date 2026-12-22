#!/bin/sh
# Dynamata(内蔵ディスク 1 台)の無人導入。ディスクの照合と conf の書式は mataPad と同じ台本なので、
# ここでは違うところ(1 台だけ・UEFI と BIOS・消してよいか・os-only が無いこと)を確かめる。
# shellcheck disable=SC2015,SC2016
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "$HERE/test-dynamata-preseed.XXXXXX")
trap 'rm -rf "${WORK:?}"' EXIT
export WORK
installer=$HERE/config/includes.installer
fail() { printf 'FAIL: %s\n' "$*" >&2; cat "$WORK/calls" >&2; exit 1; }
mkdir -p "$WORK/cdrom" "$WORK/run" "$WORK/bin" "$WORK/usb" "$WORK/dev" "$WORK/sys/block/sda/device"
cp "$HERE/examples/preseed-dynamata-disk.cfg" "$HERE/examples/recipe-dynamata-uefi" \
    "$HERE/examples/recipe-dynamata-bios" "$WORK/cdrom/"
cd "$WORK"
sed 's|/usr/share/debconf/confmodule|./confmodule|; s|/sys/|sys/|g; s|/usr/lib/bootkit/usb-files|usb-files|;
     s|/run/|run/|g; s|/cdrom/|cdrom/|g; s|/etc/mdadm|mdadm|g' \
    "$installer/usr/lib/bootkit/machine-preseed" > preseed
cat > confmodule <<'STUB'
db_set() { printf 'set %s\n' "$*" >> "$WORK/calls"; }
db_fset() { :; }
STUB
cat > bin/usb-files <<'STUB'
#!/bin/sh
[ "$1 $2 $3" = '--wait 10 bootkit-dynamata.conf' ] || exit 9
[ -e "$WORK/usb/$3" ] || exit 1
cp "$WORK/usb/$3" "$4"
STUB
for stub in modprobe depmod logger udevadm anna-install; do printf '#!/bin/sh\nexit 0\n' > "bin/$stub"; done
# 本物の電源断は呼ばない。
printf '#!/bin/sh\nprintf "poweroff\\n" >> "$WORK/calls"\n' > bin/poweroff
printf '#!/bin/sh\nprintf "recipe %%s\\n" "${1##*/}" >> "$WORK/calls"\n' > bin/debconf-set-selections
cat > cdrom/disk-guard.sh <<'STUB'
#!/bin/sh
sh "$GUARD" "$@" --sysfs "$WORK/sys" --dev "$WORK/dev" || exit 1
shift 2
printf 'guard %s\n' "$*" >> "$WORK/calls"
STUB
chmod +x bin/*
GUARD=$HERE/config/includes.binary/disk-guard.sh
PATH=$WORK/bin:$PATH
export GUARD PATH
printf '0\n' > sys/block/sda/removable
printf '%s\n' "$((35 * 1953125))" > sys/block/sda/size
printf 'Fixture\n' > sys/block/sda/device/model
truncate -s "$((35 * 1000000000))" dev/sda
conf() { # disks= の値と、足す行
    printf 'username=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n%s\n' 0 "$1" "${2:-}" > usb/bootkit-dynamata.conf
}
refused() { # 台本の引数
    : > calls
    if sh preseed dynamata "$@" 2>/dev/null; then fail "通った: $(cat usb/bootkit-dynamata.conf)"; fi
    grep -Fxq poweroff calls || fail '電源を切らない'
    if grep -q '^recipe' calls; then fail '断ったのに区画を決めた'; fi
}

: > calls
# 設定が無ければ、質問に答える導入になる。
sh preseed dynamata
[ ! -s calls ] && [ -z "$(ls -A run)" ] || fail '設定が無いのに何かを決めた'
# 知らない機種は動かない。
if sh preseed other 2>/dev/null; then fail '知らない機種で動いた'; fi
grep -Fxq 'd-i preseed/early_command string /usr/lib/bootkit/machine-preseed dynamata' "$installer/preseed-dynamata.cfg" ||
    fail '入口が Dynamata の台本を呼ばない'
# 機種の名前のほかは mataPad の入口と同じ。
sed 's/mataPad/Dynamata/g; s/preseed matapad/preseed dynamata/' "$installer/preseed-matapad.cfg" |
    cmp - "$installer/preseed-dynamata.cfg" || fail '入口の設定が mataPad とずれた'

# UEFI でも BIOS でも無人で進む。空のディスクは wipe=yes が無くても使える。
for firmware in bios uefi; do
    rm -rf sys/firmware
    [ "$firmware" = bios ] || mkdir -p sys/firmware/efi
    conf 'sda:30:40'
    : > calls
    sh preseed dynamata
    [ "$(cat run/bootkit-dynamata-disks)" = 'sda:30:40' ] || fail 'ディスクの指定'
    grep -Fxq 'set passwd/username fixture' calls || fail '利用者'
    grep -Fxq 'set partman/early_command /usr/lib/bootkit/machine-preseed dynamata partition' calls || fail '区画の台本'
    : > calls
    sh preseed dynamata partition 2>/dev/null
    printf '%s\n' 'guard --need-empty' 'recipe preseed-dynamata-disk.cfg' \
        "set partman-auto/expert_recipe $(cat "cdrom/recipe-dynamata-$firmware")" \
        'set partman-auto/disk /dev/sda' 'set grub-installer/bootdev /dev/sda' > expected
    cmp expected calls || fail "$firmware の区画"
done
[ ! -e mdadm ] || fail 'RAID の設定を書いた'
# 区画の形。最後の対の「.」までそろい、起動用の区画のほかは同じ。
for firmware in bios uefi; do
    recipe=$HERE/examples/recipe-dynamata-$firmware
    [ "$(wc -l < "$recipe")" -eq 1 ] || fail 'レシピは 1 行'
    [ "$(tr ' ' '\n' < "$recipe" | grep -cFx .)" -eq 3 ] || fail '区画は 3 つ'
    [ "$(tr ' ' '\n' < "$recipe" | grep -c '{$')" -eq "$(tr ' ' '\n' < "$recipe" | grep -cFx '}')" ] || fail '括弧'
    grep -q '^bootkit-single : ' "$recipe" || fail 'レシピの名前'
    sed 's/^[^.]* \. //' "$recipe" > "rest-$firmware"
done
cmp rest-bios rest-uefi || fail '/ と swap が起動方式で違う'
grep -q 'method{ efi }' cdrom/recipe-dynamata-uefi && grep -q 'method{ biosgrub }' cdrom/recipe-dynamata-bios || fail '起動用の区画'
grep -Fxq 'd-i partman-auto/choose_recipe select bootkit-single' cdrom/preseed-dynamata-disk.cfg || fail 'レシピの選択'

# Windows などが入ったディスクは、wipe=yes が無ければ断る。
printf 'x' | dd of=dev/sda bs=1 seek=510 conv=notrunc 2>/dev/null
refused partition
conf 'sda:30:40' 'wipe=yes'
: > calls
sh preseed dynamata
sh preseed dynamata partition 2>/dev/null
grep -Fxq 'guard ' calls && grep -Fxq 'set partman-auto/disk /dev/sda' calls || fail 'wipe=yes で進まない'
# 容量が違えば、wipe=yes でも断る。
conf 'sda:100:140' 'wipe=yes'
sh preseed dynamata
refused partition
# 台数の違いと、mataPad だけの os-only は断る。
conf 'sda:30:40,sdb:30:40'; refused
conf 'sda:30:40,sdb:30:40,sdc:30:40'; refused
conf ''; refused
conf 'sda:30:40' 'mode=os-only'; refused
conf 'sda:30:40' 'mode=full'
sh preseed dynamata || fail 'mode=full'
printf '%s\n' 'PASS: Dynamata の設定・1 台だけの照合・UEFI と BIOS の区画・消す前の拒否'
