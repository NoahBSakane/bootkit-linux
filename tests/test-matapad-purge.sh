#!/bin/sh
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "$HERE/test-matapad-purge.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/bin"
cp "$HERE/config/package-lists/diag.list.chroot" "$WORK/diag.list"
cat > "$WORK/bin/dpkg-query" <<'STUB'
#!/bin/sh
case "$*" in
    *'${Package}'*)
        for pkg in btrfs-progs cockpit chntpw dislocker mdadm network-manager nwipe; do
            printf '%s\t%s\tinstalled\n' "$pkg" "$pkg"
        done ;;
    *)
        [ -e "$WORK/purged" ]
        printf 'dislocker\tinstalled\n' ;;
esac
STUB
cat > "$WORK/bin/apt-mark" <<'STUB'
#!/bin/sh
[ "$*" = "-f=$WORK/extended_states auto chntpw dislocker nwipe" ]
touch "$WORK/marked"
STUB
cat > "$WORK/bin/apt-get" <<'STUB'
#!/bin/sh
set -e
case "$*" in
    -o*" -s autoremove --purge")
        [ -e "$WORK/marked" ]
        printf '%s\n' 'Purg chntpw [1]' 'Purg nwipe [1]' ;;
    '-y --no-download purge chntpw nwipe') touch "$WORK/purged" ;;
    'check') touch "$WORK/checked" ;;
    *) exit 1 ;;
esac
STUB
cat > "$WORK/bin/dpkg" <<'STUB'
#!/bin/sh
[ "$*" = '--audit' ] && [ -e "$WORK/purged" ]
STUB
chmod +x "$WORK/bin/"*
export WORK
PATH=$WORK/bin:$PATH sh "$HERE/config/includes.installer/usr/lib/bootkit/matapad-purge" "$WORK" > "$WORK/log"
[ -e "$WORK/checked" ]
grep -Fx 'bootkit: diagnostic package retained by APT: dislocker' "$WORK/log"
printf '%s\n' 'PASS: package candidates, purge plan, retained dependencies and audit'

installer=$HERE/config/includes.installer/usr/lib
cd "$WORK"
mkdir -p target/etc target/tmp run cdrom
printf '%s\n' installed > run/bootkit-matapad-layers
printf '%s\n' 'fixture:x:1000:1000::/home/fixture:/bin/bash' \
    'user:x:1001:1001::/home/user:/bin/bash' 'live:x:1002:1002::/home/live:/bin/bash' > target/etc/passwd
# The fixture models the shadow field consumed by the hook.
# shellcheck disable=SC2016
printf '%s\n' 'fixture:$6$fixture:1:0:99999:7:::' > target/etc/shadow
cp diag.list cdrom/bootkit-diag.list
cp "$installer/bootkit/matapad-purge" matapad-purge
cat > confmodule <<'STUB'
db_get() { [ "$1" = passwd/username ] && RET=fixture; }
STUB
cat > bin/in-target <<'STUB'
#!/bin/sh
set -e
case "$1" in
    sh) cmp "target$2" matapad-purge
        cmp "target$3/diag.list" diag.list
        printf '%s\n' purge ;;
    userdel|ssh-keygen|systemctl) printf '%s\n' "$*" ;;
    *) exit 1 ;;
esac >> "$WORK/finish-calls"
STUB
chmod +x bin/in-target
sed 's|/usr/share/debconf/confmodule|./confmodule|; s|/proc/cmdline|cmdline|;
     s|/run/|run/|g; s|/target|target|g; s|/cdrom/|cdrom/|g;
     s|/usr/lib/bootkit/matapad-purge|matapad-purge|' \
    "$installer/finish-install.d/08bootkit-matapad" > finish
for flavor in cli icewm lxqt; do
    printf 'bootkit.flavor=%s\n' "$flavor" > cmdline
    PATH=$WORK/bin:$PATH sh finish
done
[ ! -e finish-calls ]
printf '%s\n' 'bootkit.flavor=matapad' > cmdline
PATH=$WORK/bin:$PATH sh finish
printf '%s\n' 'userdel user' 'userdel live' purge 'ssh-keygen -A' \
    'systemctl set-default multi-user.target' 'systemctl enable ssh.service cockpit.socket' > finish-expected
cmp finish-expected finish-calls
[ -z "$(ls -A target/tmp)" ]
printf '%s\n' 'PASS: dedicated finish hook, account cleanup and service setup'
