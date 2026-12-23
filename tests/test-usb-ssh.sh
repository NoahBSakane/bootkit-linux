#!/bin/sh
# Live の SSH(鍵だけのサーバーを先に開き、USB の鍵をあとから入れる)と、鍵を入れる処理 usb-keys を試す。
# shellcheck disable=SC2015,SC2016
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "$HERE/test-usb-ssh.XXXXXX")
trap 'rm -rf "${WORK:?}"' 0
trap 'exit 1' HUP INT TERM
export WORK
fail() { printf 'FAIL: %s\n' "$*" >&2; [ ! -f "$WORK/out" ] || cat "$WORK/out" >&2; exit 1; }
installer=$HERE/config/includes.installer/usr/lib/bootkit
mkdir -p "$WORK/bin" "$WORK/lib" "$WORK/run" "$WORK/target/etc" "$WORK/target/home/user" "$WORK/target/home/noah" "$WORK/etc"
printf 'root:x:0:0::/root:/bin/bash\nuser:x:1000:1000::/home/user:/bin/bash\nnoah:x:1001:1002::/home/noah:/bin/bash\ngone:x:1003:1003::/home/gone:/bin/bash\n' > "$WORK/target/etc/passwd"
cat > "$WORK/lib/usb-files" <<'STUB'
#!/bin/sh
printf 'usb-files %s\n' "$*" >> "$WORK/calls"
if [ "$1" = --wait ]; then shift 2; fi
[ -f "$WORK/usb/$1" ] || exit 1
[ -z "${2:-}" ] || cp "$WORK/usb/$1" "$2"
printf 'VentoyPart:/bootkit/%s\n' "$1"
STUB
cat > "$WORK/bin/systemctl" <<'STUB'
#!/bin/sh
printf 'systemctl %s\n' "$*" >> "$WORK/calls"
[ -f "$WORK/etc/ssh/sshd_config.d/bootkit-usb-ssh.conf" ] || { echo 'started before the settings' >&2; exit 1; }
STUB
cat > "$WORK/bin/chroot" <<'STUB'
#!/bin/sh
[ "$1" = "$WORK/target" ] || exit 1
shift
exec "$@"
STUB
# ssh-keygen の代わり: 本体が "AAAA" で始まる鍵だけを正しいとみなす。
cat > "$WORK/bin/ssh-keygen" <<'STUB'
#!/bin/sh
[ "$*" = '-l -f -' ] || exit 1
read -r type body rest
case "$body" in AAAA*) printf '256 SHA256:fixture %s (%s)\n' "${rest:-none}" "$type" ;; *) exit 1 ;; esac
STUB
printf '#!/bin/sh\nprintf "chown %%s\\n" "$*" >> "$WORK/calls"\n' > "$WORK/bin/chown"
chmod +x "$WORK/bin/"* "$WORK/lib/usb-files"
PATH=$WORK/bin:$PATH
BOOTKIT_RUN=$WORK/run BOOTKIT_USB_FILES=$WORK/lib/usb-files
export PATH BOOTKIT_RUN BOOTKIT_USB_FILES
mkdir "$WORK/usb"
keys=$WORK/usb/bootkit-authorized_keys

# usb-keys: 導入先の利用者に入れる。
run_keys() {
    : > "$WORK/calls"
    status=0
    sh "$installer/usb-keys" "$@" > "$WORK/out" 2>&1 || status=$?
    [ -z "$(ls -A "$WORK/run")" ] || fail '鍵の写しが残った'
}
installed=$WORK/target/home/noah/.ssh/authorized_keys
run_keys "$WORK/target" noah
[ "$status" = 1 ] && [ ! -e "$installed" ] || fail '鍵のファイルが無いとき'
# 正しい鍵 2 つ(CRLF・注釈・空行を含む、最後の改行なし)。
printf '# Noah\r\nssh-ed25519 AAAAC3Nza fixture@mac\r\n\r\necdsa-sha2-nistp256 AAAAE2Vj=' > "$keys"
run_keys --wait 10 "$WORK/target" noah
[ "$status" = 0 ] || fail '正しい鍵で失敗した'
[ "$(cat "$installed")" = 'ssh-ed25519 AAAAC3Nza fixture@mac
ecdsa-sha2-nistp256 AAAAE2Vj=' ] || fail '鍵の写しが違う'
[ "$(find "$installed" -perm 600)" ] || fail '鍵のファイルの権限が違う'
[ "$(find "${installed%/*}" -maxdepth 0 -perm 700)" ] || fail '.ssh の権限が違う'
grep -qx "chown 1001:1002 $installed" "$WORK/calls" || fail '鍵の持ち主が違う'
grep -q '^usb-files --wait 10 bootkit-authorized_keys ' "$WORK/calls" || fail '待つ時間を渡していない'
# 指定付きの行・壊れた鍵・知らない種類が 1 つでもあれば、何も変えない。
rm "$installed"
for bad in 'command="/bin/sh" ssh-ed25519 AAAAC3Nza x' 'ssh-ed25519 BROKEN x' 'ssh-dss AAAAB3Nza x'; do
    printf 'ssh-ed25519 AAAAC3Nza ok\n%s\n' "$bad" > "$keys"
    run_keys "$WORK/target" noah
    [ "$status" = 2 ] && [ ! -e "$installed" ] || fail "受け付けてはいけない行を通した: $bad"
done
printf '# only a comment\n' > "$keys"
run_keys "$WORK/target" noah
[ "$status" = 2 ] || fail '鍵の無いファイルを通した'
printf 'ssh-ed25519 AAAAC3Nza ok\n' > "$keys"
for user in nobody gone; do
    run_keys "$WORK/target" "$user"
    [ "$status" = 2 ] || fail "利用者・ホームが無いのに成功した: $user"
done

# Live: USB がどうであっても、鍵だけの設定を書いてから SSH を開く。
sed "s|^lib=/usr/lib/bootkit\$|lib=\"$WORK/lib\"|; s|^conf=/etc/ssh/sshd_config.d/bootkit-usb-ssh.conf\$|conf=\"$WORK/etc/ssh/sshd_config.d/bootkit-usb-ssh.conf\"|" "$HERE/auto/bootkit-usb-ssh" > "$WORK/usb-ssh"
cat > "$WORK/lib/usb-keys" <<'STUB'
#!/bin/sh
printf 'usb-keys %s\n' "$*" >> "$WORK/calls"
exit "$KEYS_STATUS"
STUB
chmod +x "$WORK/lib/usb-keys"
conf=$WORK/etc/ssh/sshd_config.d/bootkit-usb-ssh.conf
for KEYS_STATUS in 0 1 2; do
    export KEYS_STATUS
    rm -f "$conf"
    : > "$WORK/calls"
    status=0
    sh "$WORK/usb-ssh" > "$WORK/out" 2>&1 || status=$?
    case "$KEYS_STATUS" in 2) want=1 ;; *) want=0 ;; esac
    [ "$status" = "$want" ] || fail "終了コード(鍵の結果 $KEYS_STATUS)"
    [ "$(sed -n 1,2p "$WORK/calls")" = 'systemctl --no-block start ssh.service
usb-keys --wait 120 / user' ] || fail "SSH を開く前に鍵を待った(鍵の結果 $KEYS_STATUS)"
    for line in 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin no' \
        'AuthenticationMethods publickey' 'AllowUsers user'; do
        grep -Fxq "$line" "$conf" || fail "sshd の設定がない: $line"
    done
done
# 導入の設定が読めることは場所だけを記録し、中身は出さない。
printf 'password_hash=secret\n' > "$WORK/usb/bootkit-matapad.conf"
KEYS_STATUS=0 sh "$WORK/usb-ssh" > "$WORK/out" 2>&1
grep -Fq 'readable: VentoyPart:/bootkit/bootkit-matapad.conf' "$WORK/out" || fail 'conf の場所の記録がない'
if grep -q secret "$WORK/out"; then fail 'conf の中身を記録した'; fi
# 設定を書けなければ開かない(パスワードを受け付けるかもしれない)。
rm "$conf"
mkdir "$conf"
: > "$WORK/calls"
if KEYS_STATUS=0 sh "$WORK/usb-ssh" > "$WORK/out" 2>&1; then fail '設定を書けないのに成功した'; fi
if grep -q '^systemctl' "$WORK/calls"; then fail '設定を書けないのに SSH を開いた'; fi
# 起動の残りを待たせない。Live だけで動き、導入時に消す。
unit=$HERE/auto/bootkit-usb-ssh.service
grep -Fxq 'Type=exec' "$unit" || fail '起動の残りが鍵を待つ'
grep -Fxq 'ConditionKernelCommandLine=boot=live' "$unit" || fail 'Live 以外でも動く'
for path in usr/lib/bootkit/usb-ssh etc/systemd/system/bootkit-usb-ssh.service \
    etc/systemd/system/multi-user.target.wants/bootkit-usb-ssh.service etc/ssh/sshd_config.d/bootkit-usb-ssh.conf \
    etc/ssh/sshd_config.d/00-bootkit-ssh-on.conf; do
    grep -Fq "    $path " "$installer/remove-live-parts" || fail "導入時に消さない: $path"
done
printf '%s\n' 'ALL PASS: 鍵だけの SSH を先に開く・鍵の結果によらず開く・不正な行の拒否・導入先の利用者への鍵・導入時の削除'
