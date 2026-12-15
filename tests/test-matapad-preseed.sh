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
     s|/run/|run/|g; s|/cdrom/|cdrom/|g; s|/etc/mdadm|mdadm|g' \
    "$installer/usr/lib/bootkit/matapad-preseed" > preseed
cat > "$WORK/confmodule" <<'STUB'
db_set() { printf 'set %s\n' "$*" >> "$WORK/calls"; }
db_fset() { printf 'seen %s\n' "$*" >> "$WORK/calls"; }
STUB
cat > "$WORK/bin/mount" <<'STUB'
#!/bin/sh
[ "$*" = "-t vfat -o ro /dev/sdz1 $6" ] || exit 1
if [ -e "$WORK/usb/bootkit-matapad.conf" ]; then
    cp "$WORK/usb/bootkit-matapad.conf" "$6/"
fi
STUB
cat > "$WORK/bin/umount" <<'STUB'
#!/bin/sh
rm -f "$1/bootkit-matapad.conf"
STUB
for stub in udevadm modprobe; do
    printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/$stub"
done
cat > "$WORK/bin/debconf-set-selections" <<'STUB'
#!/bin/sh
cmp "$1" "$WORK/cdrom/preseed-matapad-raid1.cfg"
printf 'recipe\n' >> "$WORK/calls"
STUB
cat > "$media/disk-guard.sh" <<'STUB'
#!/bin/sh
set -e
sh "$GUARD" "$@" --sysfs "$WORK/sys"
printf 'guard %s\n' "$2" >> "$WORK/calls"
STUB
chmod +x "$WORK/bin/"*
GUARD=$HERE/config/includes.binary/disk-guard.sh
PATH=$WORK/bin:$PATH
export GUARD PATH
mkdir -p "$WORK/sys/devices/usb1/fixture/sdz1" "$WORK/usb"
touch "$WORK/sys/devices/usb1/fixture/sdz1/partition"
ln -s ../../devices/usb1/fixture/sdz1 "$WORK/sys/class/block/sdz1"
: > "$WORK/calls"
sh "$WORK/preseed"
[ ! -s "$WORK/calls" ]
[ ! -e "$WORK/run/bootkit-matapad-disks" ]
[ -x "$installer/usr/lib/finish-install.d/08bootkit-matapad" ]
grep -Fx 'd-i preseed/early_command string /usr/lib/bootkit/matapad-preseed' "$installer/preseed-matapad.cfg"
# ホスト名は導入中に聞かず、DHCP の名前より優先して mataPad にする。
grep -Fx 'd-i netcfg/hostname string mataPad' "$installer/preseed-matapad.cfg"
grep -Fx 'd-i netcfg/get_hostname string mataPad' "$installer/preseed-matapad.cfg"
expect='sda:30:40:Fixture A,nvme0n1:40:50:Fixture B,sdc:50:60:Fixture C'
# shellcheck disable=SC2016
printf 'username=fixture\npassword_hash=$6$salt$%086d\ndisks=%s\n' 0 "$expect" > "$WORK/usb/bootkit-matapad.conf"
sh "$WORK/preseed"
[ "$(cat "$WORK/run/bootkit-matapad-disks")" = "$expect" ]
grep -Fx 'set passwd/username fixture' "$WORK/calls"
grep -Fx 'seen passwd/user-password-crypted seen true' "$WORK/calls"
grep -Fx 'set partman/early_command /usr/lib/bootkit/matapad-preseed partition' "$WORK/calls"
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
: > "$WORK/calls"
sh "$WORK/preseed" partition
cat > "$WORK/expected" <<EOF_EXPECTED
guard $expect
recipe
set partman-auto/disk /dev/sda /dev/nvme0n1 /dev/sdc
seen partman-auto/disk seen true
set partman-auto-raid/recipe 1 3 0 ext4 / /dev/sda2#/dev/nvme0n1p2#/dev/sdc2 .
seen partman-auto-raid/recipe seen true
set grub-installer/bootdev /dev/sda /dev/nvme0n1 /dev/sdc
seen grub-installer/bootdev seen true
EOF_EXPECTED
cmp "$WORK/expected" "$WORK/calls"
grep -Fx 'CREATE metadata=1.2' "$WORK/mdadm/mdadm.conf"
grep -Fx 'd-i partman-partitioning/choose_label select gpt' "$media/preseed-matapad-raid1.cfg"
grep -F '21475 21475 21475 raid' "$media/preseed-matapad-raid1.cfg"
grep -F 'method{ keep }' "$media/preseed-matapad-raid1.cfg"
printf '%s\n' 'PASS: USB credentials, disk guard, three RAID members, boot devices and recipe'
