#!/bin/sh
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "$HERE/test-matapad-preseed.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
export WORK
installer=$HERE/config/includes.installer
media=$WORK/cdrom
mkdir -p "$media" "$WORK/run" "$WORK/sys/class/block" "$WORK/bin"
cp "$HERE/examples/preseed-matapad-raid1.cfg" "$media/"
cd "$WORK"
sed 's|/usr/share/debconf/confmodule|./confmodule|; s|/sys/|sys/|g;
     s|byid_dir=/dev/disk/by-id|byid_dir=dev/disk/by-id|;
     s|/usr/lib/bootkit/usb-files|usb-files|;
     s|/run/|run/|g; s|/cdrom/|cdrom/|g; s|/etc/mdadm|mdadm|g' \
    "$installer/usr/lib/bootkit/machine-preseed" > preseed
cat > "$WORK/confmodule" <<'STUB'
db_set() { printf 'set %s\n' "$*" >> "$WORK/calls"; }
db_fset() { printf 'seen %s\n' "$*" >> "$WORK/calls"; }
STUB
# USB の探し方は usb-files の試験で確かめる。ここでは見つかった物を写すだけの代役を使う。
cat > "$WORK/bin/usb-files" <<'STUB'
#!/bin/sh
[ "$1 $2 $3" = '--wait 10 bootkit-matapad.conf' ] || exit 9
printf 'stdout belongs to debconf\n'
[ ! -e "$WORK/usb/unreadable" ] || exit 2
[ -e "$WORK/usb/bootkit-matapad.conf" ] || exit 1
cp "$WORK/usb/bootkit-matapad.conf" "$4"
STUB
for stub in modprobe depmod logger; do
    printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/$stub"
done
# udevadm settle は無言で成功し、info は ID_SERIAL_SHORT を返す(sdc だけ偽のシリアル)。
cat > "$WORK/bin/udevadm" <<'STUB'
#!/bin/sh
case "$*" in
    *info*)
        case "$*" in
            */sdc) printf 'ID_SERIAL_SHORT=FIXTURESERIALC\n' ;;
            */nvme0n1) printf 'ID_SERIAL_SHORT=MIXEDSERIAL\n' ;;
            *) printf 'ID_SERIAL_SHORT=OTHER\n' ;;
        esac
        ;;
esac
exit 0
STUB
# 拒否したときの電源断を、試験では記録だけにする(本物を呼ばない)。
cat > "$WORK/bin/poweroff" <<'STUB'
#!/bin/sh
printf 'poweroff\n' >> "$WORK/calls"
STUB
cat > "$WORK/bin/anna-install" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$WORK/anna"
STUB
cat > "$WORK/bin/mdadm" <<'STUB'
#!/bin/sh
printf 'mdadm %s\n' "$*" >> "$WORK/calls"
STUB
cat > "$WORK/bin/debconf-set-selections" <<'STUB'
#!/bin/sh
cmp "$1" "$WORK/cdrom/preseed-matapad-raid1.cfg" || exit 1
printf 'recipe\n' >> "$WORK/calls"
STUB
cat > "$media/disk-guard.sh" <<'STUB'
#!/bin/sh
set -e
expect_arg=$2
sh "$GUARD" "$@" --sysfs "$WORK/sys" --dev "$WORK/dev"
shift 2
printf 'guard %s %s\n' "$expect_arg" "$*" >> "$WORK/calls"
STUB
chmod +x "$WORK/bin/"*
GUARD=$HERE/config/includes.binary/disk-guard.sh
PATH=$WORK/bin:$PATH
export GUARD PATH
mkdir -p "$WORK/usb"
: > "$WORK/calls"
# 設定が無ければ何も決めず、標準出力(debconf)にも書かない。
[ -z "$(sh "$WORK/preseed" matapad 2>/dev/null)" ]
[ ! -s "$WORK/calls" ]
[ ! -e "$WORK/run/bootkit-matapad-disks" ]
# 設定があるのに読めなければ、何も消さずに電源を切る。
touch "$WORK/usb/unreadable"
if sh "$WORK/preseed" matapad 2>/dev/null; then exit 1; fi
grep -Fx poweroff "$WORK/calls"
rm "$WORK/usb/unreadable"
[ ! -e "$WORK/run/bootkit-matapad-disks" ]
[ -z "$(ls -A "$WORK/run")" ]
# 導入中は網を使わないので設定しない。導入先の網は NetworkManager に任せる。
grep -Fx 'd-i netcfg/enable boolean false' "$installer/preseed-matapad.cfg"
grep -Fx 'd-i netcfg/target_network_config select loopback' "$installer/preseed-matapad.cfg"
[ -x "$installer/usr/lib/finish-install.d/08bootkit-machine" ]
grep -Fx 'd-i preseed/early_command string /usr/lib/bootkit/machine-preseed matapad' "$installer/preseed-matapad.cfg"
# ホスト名は導入中に聞かず、DHCP の名前より優先して mataPad にする。
grep -Fx 'd-i netcfg/get_hostname string mataPad' "$installer/preseed-matapad.cfg"
grep -Fx 'd-i netcfg/get_domain string' "$installer/preseed-matapad.cfg"
grep -Fx 'd-i netcfg/hostname string mataPad' "$installer/preseed-matapad.cfg"
grep -Fx 'd-i netcfg/domain string' "$installer/preseed-matapad.cfg"
expect='sda:30:40:Fixture A,nvme0n1:40:50:Fixture B,sdc:50:60:Fixture C'
# shellcheck disable=SC2016
printf 'username=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n' 0 "$expect" > "$WORK/usb/bootkit-matapad.conf"
sh "$WORK/preseed" matapad
[ "$(cat "$WORK/run/bootkit-matapad-disks")" = "$expect" ]
grep -Fx 'set passwd/username fixture' "$WORK/calls"
grep -Fx 'seen passwd/user-password-crypted seen true' "$WORK/calls"
grep -Fx 'set partman/early_command /usr/lib/bootkit/machine-preseed matapad partition' "$WORK/calls"
grep -Fx 'set debconf/priority critical' "$WORK/calls"
for drive in 'sda:35:Fixture A' 'nvme0n1:45:Fixture B' 'sdc:55:Fixture C'; do
    name=${drive%%:*}
    rest=${drive#*:}
    dir=$WORK/sys/block/$name
    mkdir -p "$dir/device"
    printf '0\n' > "$dir/removable"
    printf '%s\n' "$((${rest%%:*} * 1953125))" > "$dir/size"
    printf '%s\n' "${rest#*:}" > "$dir/device/model"
done
mkdir -p "$WORK/dev"
for name in sda nvme0n1 sdc; do
    truncate -s "$(($(cat "$WORK/sys/block/$name/size") * 512))" "$WORK/dev/$name"
done
# 消してよいと書いていない conf は、空のディスクだけを通す。SMART は読めない(smartctl を用意しない)ので見ない。
: > "$WORK/calls"
sh "$WORK/preseed" matapad partition
cat > "$WORK/expected" <<EOF_EXPECTED
guard $expect --need-empty
recipe
set partman-auto/disk /dev/sda /dev/nvme0n1 /dev/sdc
seen partman-auto/disk seen true
set partman-auto-raid/recipe 1 3 0 ext4 / /dev/sda2#/dev/nvme0n1p2#/dev/sdc2 .
seen partman-auto-raid/recipe seen true
set grub-installer/bootdev /dev/sda /dev/nvme0n1 /dev/sdc
seen grub-installer/bootdev seen true
EOF_EXPECTED
cmp "$WORK/expected" "$WORK/calls" || { diff "$WORK/expected" "$WORK/calls"; exit 1; }
grep -Fx 'CREATE metadata=1.2' "$WORK/mdadm/mdadm.conf"
grep -Fx 'd-i partman-partitioning/choose_label select gpt' "$media/preseed-matapad-raid1.cfg"
grep -F '21475 21475 21475 raid' "$media/preseed-matapad-raid1.cfg"
grep -F 'method{ keep }' "$media/preseed-matapad-raid1.cfg"
# 中身のあるディスクは、wipe=yes がなければ断って電源を切る。
printf 'x' | dd of="$WORK/dev/nvme0n1" bs=1 seek=510 conv=notrunc 2>/dev/null
: > "$WORK/calls"
if sh "$WORK/preseed" matapad partition 2>/dev/null; then exit 1; fi
grep -Fx poweroff "$WORK/calls"
if grep -q '^recipe' "$WORK/calls"; then exit 1; fi
# 順番は自由、型番は省略可、CRLF・空行・注釈は読み飛ばす。wipe=yes なら中身があっても通る。
noted='sda:30:40,nvme0n1:40:50:Other model,sdc:50:60'
# shellcheck disable=SC2016
printf '# mataPad\r\nwipe=yes\r\n\r\ndisks=%s\r\nusername=fixture\r\npassword_hash=$6$salt$%086d\r\n' "$noted" 0 > "$WORK/usb/bootkit-matapad.conf"
: > "$WORK/calls"
sh "$WORK/preseed" matapad
[ "$(cat "$WORK/run/bootkit-matapad-disks")" = "$noted" ]
[ "$(cat "$WORK/run/bootkit-matapad-disks-wipe")" = yes ]
[ "$(cat "$WORK/run/bootkit-matapad-disks-mode")" = full ]
: > "$WORK/calls"
sh "$WORK/preseed" matapad partition
grep -Fx "guard $noted " "$WORK/calls"
grep -Fx recipe "$WORK/calls"
# 同じ名前の重複・知らない名前・値の誤りは断る。
for bad in 'username=other' 'colour=red' 'wipe=maybe' 'mode=partial'; do
    # shellcheck disable=SC2016
    printf 'username=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n%s\n' 0 "$noted" "$bad" > "$WORK/usb/bootkit-matapad.conf"
    : > "$WORK/calls"
    if sh "$WORK/preseed" matapad 2>/dev/null; then exit 1; fi
    grep -Fx poweroff "$WORK/calls"
done
# OS だけの入れ直し: mataPad の区画を持つディスクで、2 番目の区画の RAID 1 だけを作り直す。
for name in sda nvme0n1 sdc; do
    case "$name" in *[0-9]) p=${name}p ;; *) p=$name ;; esac
    for part in 1:2048 2:41943040 3:9000000; do
        mkdir -p "$WORK/sys/block/$name/$p${part%%:*}"
        touch "$WORK/sys/block/$name/$p${part%%:*}/partition"
        printf '%s\n' "${part#*:}" > "$WORK/sys/block/$name/$p${part%%:*}/size"
    done
done
# 前の OS の RAID(md0)は止め、データの RAID(md1)には触れない。
mkdir -p "$WORK/sys/block/md0/md" "$WORK/sys/block/md0/slaves/sda2" "$WORK/sys/block/md1/md" "$WORK/sys/block/md1/slaves/sda3"
# shellcheck disable=SC2016
printf 'mode=os-only\nusername=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n' 0 "$expect" > "$WORK/usb/bootkit-matapad.conf"
sh "$WORK/preseed" matapad
[ "$(cat "$WORK/run/bootkit-matapad-disks-mode")" = os-only ]
: > "$WORK/calls"
sh "$WORK/preseed" matapad partition
cat > "$WORK/expected" <<EOF_EXPECTED
guard $expect --os-layout --smart-warn-only
mdadm --stop /dev/md0
mdadm --zero-superblock /dev/sda2
mdadm --zero-superblock /dev/nvme0n1p2
mdadm --zero-superblock /dev/sdc2
mdadm --create /dev/md2 --run --metadata=1.2 --level=1 --raid-devices=3 /dev/sda2 /dev/nvme0n1p2 /dev/sdc2
set partman/choose_partition finish
seen partman/choose_partition seen true
set partman/confirm true
seen partman/confirm seen true
set partman/confirm_nooverwrite true
seen partman/confirm_nooverwrite seen true
set partman-basicfilesystems/no_swap false
seen partman-basicfilesystems/no_swap seen true
set partman-basicmethods/method_only false
seen partman-basicmethods/method_only seen true
set partman-md/confirm true
seen partman-md/confirm seen true
set partman-md/confirm_nooverwrite true
seen partman-md/confirm_nooverwrite seen true
set grub-installer/only_debian true
seen grub-installer/only_debian seen true
set grub-installer/bootdev /dev/sda /dev/nvme0n1 /dev/sdc
seen grub-installer/bootdev seen true
set finish-install/reboot_in_progress 
seen finish-install/reboot_in_progress seen true
EOF_EXPECTED
cmp "$WORK/expected" "$WORK/calls" || { diff "$WORK/expected" "$WORK/calls"; exit 1; }
[ "$(cat "$WORK/run/bootkit-matapad-os-only")" = 2 ]
# installer の initrd では /lib・/bin・/sbin は /usr への symlink。includes にその名前の実体を置くと symlink を
# 置き換え、installer が起動しなくなる(/lib/debian-installer が消える)。
for top in lib lib64 bin sbin; do
    [ ! -e "$installer/$top" ] || { echo "FAIL: includes.installer/$top shadows the /usr symlink" >&2; exit 1; }
done
# partman の表示前の差し込みが、作り直した RAID だけを ext4 の / にする。
# installer のカーネルには squashfs と loop が入っていないので、SMART を読む前に媒体の udeb から入れる。
grep -Fx "squashfs-modules-$(uname -r)-di loop-modules-$(uname -r)-di" "$WORK/anna" >/dev/null

sed "s|/lib/partman/lib/base.sh|$WORK/base.sh|; s|/var/lib/partman|$WORK/partman|g; s|/run/|$WORK/run/|g" \
    "$installer/usr/lib/partman/display.d/05bootkit-os-only" > hook
cat > "$WORK/base.sh" <<'STUB'
update_partition() { printf 'update %s %s\n' "$1" "$2" >> "$WORK/calls"; }
STUB
mkdir -p "partman/devices/=dev=md2/0-21474836480" "partman/devices/=dev=md1/0-9000"
: > "$WORK/calls"
(sh hook)
grep -Fx "update $WORK/partman/devices/=dev=md2 0-21474836480" "$WORK/calls"
for f in filesystem:ext4 mountpoint:/ method:format; do
    [ "$(cat "partman/devices/=dev=md2/0-21474836480/${f%%:*}")" = "${f#*:}" ]
done
[ -e partman/initial_auto ]
[ -z "$(ls "partman/devices/=dev=md1/0-9000")" ]
: > "$WORK/calls"
(sh hook)
[ ! -s "$WORK/calls" ]
# disks= の先頭は by-id・serial でも書ける。インストーラーで実在のディスク名へ解決してから渡す。
# sda・nvme0n1 は /sys の serial で引き、sdc は serial ファイルが無いので udevadm の ID_SERIAL_SHORT で引く。
printf 'FIXTURESERIALA\n' > "$WORK/sys/block/sda/device/serial"
printf 'FIXTURESERIALB\n' > "$WORK/sys/block/nvme0n1/device/serial"
mkdir -p "$WORK/dev/disk/by-id"
ln -s ../../sda "$WORK/dev/disk/by-id/ata-FIXTURE_A"
ln -s ../../nvme0n1 "$WORK/dev/disk/by-id/nvme-FIXTURE_B"
# by-id(短い形)・serial(/sys)・デバイス名の混在。wipe=yes は前の試験で nvme0n1 に書いた 1 バイトを許すため。
byid_expect='by-id/ata-FIXTURE_A:30:40:Fixture A,serial=FIXTURESERIALB:40:50:Fixture B,sdc:50:60:Fixture C'
# shellcheck disable=SC2016
printf 'wipe=yes\nusername=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n' 0 "$byid_expect" > "$WORK/usb/bootkit-matapad.conf"
sh "$WORK/preseed" matapad
[ "$(cat "$WORK/run/bootkit-matapad-disks")" = "$expect" ]
: > "$WORK/calls"
sh "$WORK/preseed" matapad partition
grep -Fx "guard $expect " "$WORK/calls"
grep -Fx recipe "$WORK/calls"
grep -Fx 'set partman-auto/disk /dev/sda /dev/nvme0n1 /dev/sdc' "$WORK/calls"
# /dev/disk/by-id/ の形と、serial ファイルの無い sdc の udevadm 経由の解決。
full_expect='/dev/disk/by-id/ata-FIXTURE_A:30:40:Fixture A,nvme0n1:40:50:Fixture B,serial=FIXTURESERIALC:50:60:Fixture C'
# shellcheck disable=SC2016
printf 'wipe=yes\nusername=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n' 0 "$full_expect" > "$WORK/usb/bootkit-matapad.conf"
sh "$WORK/preseed" matapad
[ "$(cat "$WORK/run/bootkit-matapad-disks")" = "$expect" ]
: > "$WORK/calls"
sh "$WORK/preseed" matapad partition
grep -Fx "guard $expect " "$WORK/calls"
grep -Fx recipe "$WORK/calls"
# 同じシリアルが 2 台に当たる場合は止まる。
printf 'DUPLICATESERIAL\n' > "$WORK/sys/block/sda/device/serial"
printf 'DUPLICATESERIAL\n' > "$WORK/sys/block/nvme0n1/device/serial"
# shellcheck disable=SC2016
printf 'username=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n' 0 'serial=DUPLICATESERIAL:30:40,nvme0n1:40:50,sdc:50:60' > "$WORK/usb/bootkit-matapad.conf"
: > "$WORK/calls"
if sh "$WORK/preseed" matapad 2>/dev/null; then exit 1; fi
grep -Fx poweroff "$WORK/calls"
# sysfs の serial と udevadm の ID_SERIAL_SHORT に分かれて同じ値が 2 台に当たる場合も止まる。
printf 'MIXEDSERIAL\n' > "$WORK/sys/block/sda/device/serial"
rm "$WORK/sys/block/nvme0n1/device/serial"
# shellcheck disable=SC2016
printf 'username=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n' 0 'serial=MIXEDSERIAL:30:40,nvme0n1:40:50,sdc:50:60' > "$WORK/usb/bootkit-matapad.conf"
: > "$WORK/calls"
if sh "$WORK/preseed" matapad 2>/dev/null; then exit 1; fi
grep -Fx poweroff "$WORK/calls"
printf 'FIXTURESERIALA\n' > "$WORK/sys/block/sda/device/serial"
printf 'FIXTURESERIALB\n' > "$WORK/sys/block/nvme0n1/device/serial"
# 解決できない・2 つの項目が同じディスクになる・区画を指す by-id は止まる。
ln -s ../../sda1 "$WORK/dev/disk/by-id/ata-FIXTURE_A_LINKPART"
mkdir -p "$WORK/sys/block/sda1"
touch "$WORK/sys/block/sda1/partition"
for bad_disks in \
    'by-id/ata-NOSUCH:30:40,nvme0n1:40:50,sdc:50:60' \
    'serial=NOPE:30:40,nvme0n1:40:50,sdc:50:60' \
    'sda:30:40,by-id/ata-FIXTURE_A:40:50,sdc:50:60' \
    'by-id/ata-FIXTURE_A-part1:30:40,nvme0n1:40:50,sdc:50:60' \
    'by-id/ata-FIXTURE_A_LINKPART:30:40,nvme0n1:40:50,sdc:50:60'; do
    # shellcheck disable=SC2016
    printf 'username=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n' 0 "$bad_disks" > "$WORK/usb/bootkit-matapad.conf"
    : > "$WORK/calls"
    if sh "$WORK/preseed" matapad 2>/dev/null; then exit 1; fi
    grep -Fx poweroff "$WORK/calls"
done
rm -rf "$WORK/sys/block/sda1"
# by-id が USB のディスクを指す場合は、解決できても照合で止まり、何も消さない。
mkdir -p "$WORK/sys/devices/usb1/fixture/sdz/device"
printf '%s\n' 107421875 > "$WORK/sys/devices/usb1/fixture/sdz/size"
printf '0\n' > "$WORK/sys/devices/usb1/fixture/sdz/removable"
printf 'USB FIXTURE\n' > "$WORK/sys/devices/usb1/fixture/sdz/device/model"
ln -s ../devices/usb1/fixture/sdz "$WORK/sys/block/sdz"
ln -s ../../sdz "$WORK/dev/disk/by-id/ata-USB_FIXTURE"
# shellcheck disable=SC2016
printf 'wipe=yes\nusername=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n' 0 'by-id/ata-FIXTURE_A:30:40,nvme0n1:40:50,by-id/ata-USB_FIXTURE:50:60' > "$WORK/usb/bootkit-matapad.conf"
sh "$WORK/preseed" matapad
[ "$(cat "$WORK/run/bootkit-matapad-disks")" = 'sda:30:40,nvme0n1:40:50,sdz:50:60' ]
: > "$WORK/calls"
if sh "$WORK/preseed" matapad partition 2>/dev/null; then exit 1; fi
grep -Fx poweroff "$WORK/calls"
if grep -q '^recipe' "$WORK/calls"; then exit 1; fi
printf '%s\n' 'PASS: USB credentials, disk guard, empty/wipe/os-only modes, three RAID members, boot devices and recipe'
