#!/bin/sh
# USB の bootkit-authorized_keys から、Live の user に鍵だけで SSH で入れるようにする処理を試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "$HERE/test-usb-ssh.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
export WORK
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
mkdir -p "$WORK/bin" "$WORK/sys/class/block" "$WORK/run" "$WORK/home/user" "$WORK/etc" "$WORK/usb"
sed "s|/sys/class/block|$WORK/sys/class/block|; s|/run/|$WORK/run/|g; s|/etc/ssh|$WORK/etc/ssh|g" \
    "$HERE/auto/bootkit-usb-ssh" > "$WORK/usb-ssh"
# USB の sdz1(exFAT)と、内蔵の sda1(vfat、読まない)。
for dev in sdz1:usb1/1-1 sda1:pci0/ata1; do
    mkdir -p "$WORK/sys/devices/${dev#*:}/${dev%%:*}"
    ln -s "../../devices/${dev#*:}/${dev%%:*}" "$WORK/sys/class/block/${dev%%:*}"
done
cat > "$WORK/bin/blkid" <<'STUB'
#!/bin/sh
for a; do d=$a; done
case "$d" in */sdz1) echo exfat ;; */sda1) echo vfat ;; *) exit 2 ;; esac
STUB
cat > "$WORK/bin/mount" <<'STUB'
#!/bin/sh
printf 'mount %s\n' "$*" >> "$WORK/calls"
for a; do t=$d; d=$a; done
case "$t" in */sdz1) [ ! -e "$WORK/usb/busy" ] || exit 32; cp -R "$WORK/usb/." "$d/" ;; *) exit 1 ;; esac
STUB
cat > "$WORK/bin/umount" <<'STUB'
#!/bin/sh
find "$1" -mindepth 1 -delete
STUB
cat > "$WORK/bin/systemctl" <<'STUB'
#!/bin/sh
printf 'systemctl %s\n' "$*" >> "$WORK/calls"
STUB
cat > "$WORK/bin/getent" <<'STUB'
#!/bin/sh
[ "$2" = user ] && printf 'user:x:1000:1000::%s:/bin/bash\n' "$WORK/home/user"
STUB
cat > "$WORK/bin/id" <<'STUB'
#!/bin/sh
echo user
STUB
cat > "$WORK/bin/install" <<'STUB'
#!/bin/sh
for a; do d=$a; done
mkdir -p "$d"
STUB
# ssh-keygen の代わり: 本体が "AAAA" で始まる鍵だけを正しいとみなす。
cat > "$WORK/bin/ssh-keygen" <<'STUB'
#!/bin/sh
for a; do f=$a; done
while read -r type body rest; do
    case "$body" in AAAA*) printf '256 SHA256:fixture %s (%s)\n' "${rest:-none}" "$type" ;; *) exit 1 ;; esac
done < "$f"
STUB
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/udevadm"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/chown"
chmod +x "$WORK/bin/"*
PATH=$WORK/bin:$PATH
export PATH
run() { : > "$WORK/calls"; rm -rf "$WORK/home/user/.ssh" "$WORK/etc/ssh"; sh "$WORK/usb-ssh" > "$WORK/out" 2>&1; }
# 鍵の file がなければ何もしない。
run || fail '鍵がないのに失敗した'
grep -q '^systemctl' "$WORK/calls" && fail '鍵がないのに SSH を起動した'
grep -q 'sda1' "$WORK/calls" && fail '内蔵ディスクを読んだ'
# 正しい鍵 2 つ(CRLF・注釈・空行を含む)。
printf '# Noah\r\nssh-ed25519 AAAAC3Nza fixture@mac\r\n\r\necdsa-sha2-nistp256 AAAAE2Vj=\r\n' > "$WORK/usb/bootkit-authorized_keys"
run || fail "正しい鍵で失敗した: $(cat "$WORK/out")"
[ "$(cat "$WORK/home/user/.ssh/authorized_keys")" = 'ssh-ed25519 AAAAC3Nza fixture@mac
ecdsa-sha2-nistp256 AAAAE2Vj=' ] || fail '鍵の写しが違う'
grep -Fx 'PasswordAuthentication no' "$WORK/etc/ssh/sshd_config.d/bootkit-usb-ssh.conf" > /dev/null || fail 'パスワードでの接続を止めていない'
grep -Fx 'AllowUsers user' "$WORK/etc/ssh/sshd_config.d/bootkit-usb-ssh.conf" > /dev/null || fail 'user に限っていない'
grep -Fx 'systemctl --no-block start ssh.service' "$WORK/calls" > /dev/null || fail 'SSH を起動しない'
grep -F 'mount -t exfat -o ro,nodev,nosuid,noexec' "$WORK/calls" > /dev/null || fail '読み取り専用で開いていない'
# 指定付きの行・壊れた鍵・知らない種類が 1 つでもあれば、何も変えない。
for bad in 'command="/bin/sh" ssh-ed25519 AAAAC3Nza x' 'ssh-ed25519 BROKEN x' 'ssh-dss AAAAB3Nza x'; do
    printf 'ssh-ed25519 AAAAC3Nza ok\n%s\n' "$bad" > "$WORK/usb/bootkit-authorized_keys"
    if run; then fail "受け付けてはいけない行を通した: $bad"; fi
    [ ! -e "$WORK/home/user/.ssh/authorized_keys" ] || fail "拒否したのに鍵を置いた: $bad"
    [ ! -e "$WORK/etc/ssh/sshd_config.d/bootkit-usb-ssh.conf" ] || fail "拒否したのに sshd を変えた: $bad"
    grep -q '^systemctl' "$WORK/calls" && fail "拒否したのに SSH を起動した: $bad"
done
# 使用中で開けない区画は飛ばして、理由を記録する。
printf 'ssh-ed25519 AAAAC3Nza ok\n' > "$WORK/usb/bootkit-authorized_keys"
touch "$WORK/usb/busy"
run || fail '開けない区画で失敗した'
grep -q 'VTOY_LINUX_REMOUNT' "$WORK/out" || fail '開けない理由を示さない'
grep -q '^systemctl' "$WORK/calls" && fail '開けないのに SSH を起動した'
# 導入時に消す一覧に入っている。
for path in usr/lib/bootkit/usb-ssh etc/systemd/system/bootkit-usb-ssh.service \
    etc/systemd/system/multi-user.target.wants/bootkit-usb-ssh.service etc/ssh/sshd_config.d/bootkit-usb-ssh.conf; do
    grep -Fq "    $path " "$HERE/config/includes.installer/usr/lib/bootkit/remove-live-parts" || fail "導入時に消さない: $path"
done
grep -Fx 'ConditionKernelCommandLine=boot=live' "$HERE/auto/bootkit-usb-ssh.service" > /dev/null || fail 'Live 以外でも動く'
printf '%s\n' 'ALL PASS: USB の鍵だけで SSH・不正な行の拒否・使用中の区画・導入時の削除'
