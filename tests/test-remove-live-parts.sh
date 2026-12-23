#!/bin/sh
# 導入先から Live 用の部品を消すスクリプトと、それを呼ぶ finish-install の hook を試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
installer=$HERE/config/includes.installer/usr/lib
remove=$installer/bootkit/remove-live-parts
finish=$installer/finish-install.d/13bootkit-live-parts
WORK=$(mktemp -d "$HERE/test-remove-live-parts.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
live_parts='usr/lib/live/boot/9995-bootkit-toram.sh
etc/initramfs-tools/scripts/init-top/bootkit-safe
etc/initramfs-tools/hooks/bootkit-safe
usr/local/bin/ssh-on
usr/local/bin/bootkit-survey-session
etc/systemd/system/bootkit-survey.service
etc/systemd/system/getty@tty1.service.d/survey.conf
etc/calamares/modules/unpackfs.conf
etc/calamares/modules/shellprocess-bootkit-live-parts.conf
etc/calamares/modules/locale.conf
usr/local/bin/bootkit-install-icon
usr/lib/live/config/0055-bootkit-locale
usr/lib/bootkit/remove-bios-efi-boot
usr/lib/bootkit/set-locale
usr/lib/bootkit/usb-ssh
usr/lib/bootkit/usb-files
usr/lib/bootkit/usb-keys
etc/systemd/system/bootkit-usb-ssh.service
etc/ssh/sshd_config.d/bootkit-usb-ssh.conf
etc/ssh/sshd_config.d/00-bootkit-ssh-on.conf
usr/lib/bootkit/remove-live-parts'
kept='usr/lib/live/boot/9990-main.sh
usr/local/bin/survey
usr/local/bin/hw-survey
etc/systemd/system/other.service
etc/systemd/system/openipmi.service.d/bmc.conf
etc/initramfs-tools/scripts/init-top/other
etc/ssh/sshd_config.d/other.conf
etc/systemd/system/bootkit-post-bundle.service'
diag_links='multi-user.target.wants/openvpn.service
multi-user.target.wants/rpcbind.service
sockets.target.wants/rpcbind.socket
multi-user.target.wants/nfs-client.target
remote-fs.target.wants/nfs-client.target'
make_root() {
    root=$1
    rm -rf "$root"
    printf '%s\n' "$live_parts" "$kept" | while IFS= read -r path; do
        mkdir -p "$root/$(dirname "$path")"
        printf '%s\n' "$path" > "$root/$path"
    done
    mkdir -p "$root/etc/systemd/system/multi-user.target.wants"
    ln -s ../bootkit-survey.service "$root/etc/systemd/system/multi-user.target.wants/bootkit-survey.service"
    ln -s ../other.service "$root/etc/systemd/system/multi-user.target.wants/other.service"
    ln -s ../bootkit-usb-ssh.service "$root/etc/systemd/system/multi-user.target.wants/bootkit-usb-ssh.service"
    mkdir -p "$root/etc/systemd/system/sockets.target.wants" "$root/etc/systemd/system/remote-fs.target.wants"
    printf '%s\n' "$diag_links" | while IFS= read -r path; do
        ln -s "/usr/lib/systemd/system/${path##*/}" "$root/etc/systemd/system/$path"
    done
    ln -s /usr/lib/systemd/system/other.socket "$root/etc/systemd/system/sockets.target.wants/other.socket"
    printf '%s\n' '#!/bin/sh' 'PREREQS=" bootkit-safe"' > "$root/etc/initramfs-tools/scripts/init-top/udev"
    mkdir -p "$root/etc/modprobe.d"
    printf '%s\n' '# Local module settings' '# Created by the Debian installer' '' \
        'options bootkit flavor=matapad' > "$root/etc/modprobe.d/local.conf"
}
check_removed() {
    root=$1
    printf '%s\n' "$live_parts" | while IFS= read -r path; do
        [ ! -e "$root/$path" ] || fail "$path が残った"
    done
    [ ! -L "$root/etc/systemd/system/multi-user.target.wants/bootkit-survey.service" ] || fail 'survey の有効化リンクが残った'
    [ ! -L "$root/etc/systemd/system/multi-user.target.wants/bootkit-usb-ssh.service" ] || fail 'USB の鍵の SSH の有効化リンクが残った'
    [ ! -e "$root/etc/initramfs-tools/scripts/init-top/udev" ] || fail 'bootkit-safe を前提にした udev の上書きが残った'
    [ ! -e "$root/etc/modprobe.d/local.conf" ] || fail 'options bootkit だけの modprobe 設定が残った'
    [ ! -e "$root/etc/modprobe.d/local.conf.bootkit" ] || fail '作業用の modprobe 設定が残った'
    for dir in etc/systemd/system/getty@tty1.service.d etc/calamares usr/lib/bootkit; do
        [ ! -e "$root/$dir" ] || fail "空の $dir が残った"
    done
    printf '%s\n' "$kept" | while IFS= read -r path; do
        [ -f "$root/$path" ] || fail "$path を消した"
    done
    [ -L "$root/etc/systemd/system/multi-user.target.wants/other.service" ] || fail 'ほかのユニットの有効化リンクを消した'
    printf '%s\n' "$diag_links" | while IFS= read -r path; do
        [ ! -L "$root/etc/systemd/system/$path" ] || fail "診断の層の自動起動 $path が残った"
    done
    [ -L "$root/etc/systemd/system/sockets.target.wants/other.socket" ] || fail 'ほかのソケットの有効化リンクを消した'
}

# 部品がすべてある導入先から消える。
make_root "$WORK/root"
sh "$remove" "$WORK/root" || fail '終了状態が 0 でない'
check_removed "$WORK/root"
# 2 回目(消す物がない)も成功する。
sh "$remove" "$WORK/root" || fail '消す物がないときに失敗した'

# Calamares の導入先では live-boot が先に消え、usr/lib/live には bootkit の部品だけが残っている。
# それを消した後の空のディレクトリも残さない。
make_root "$WORK/root"
rm "$WORK/root/usr/lib/live/boot/9990-main.sh"
sh "$remove" "$WORK/root" || fail 'live-boot の無い導入先で失敗した'
[ ! -e "$WORK/root/usr/lib/live" ] || fail '空の usr/lib/live が残った'

# bootkit-safe を含まない udev の上書きと、ほかの物が入ったディレクトリは残す。
make_root "$WORK/root"
printf '%s\n' '#!/bin/sh' 'PREREQS=""' > "$WORK/root/etc/initramfs-tools/scripts/init-top/udev"
printf 'other\n' > "$WORK/root/etc/systemd/system/getty@tty1.service.d/autologin.conf"
printf 'other\n' > "$WORK/root/etc/calamares/branding.desc"
sh "$remove" "$WORK/root"
[ -f "$WORK/root/etc/initramfs-tools/scripts/init-top/udev" ] || fail '利用者の udev の上書きを消した'
[ -f "$WORK/root/etc/systemd/system/getty@tty1.service.d/autologin.conf" ] || fail 'getty のほかの設定を消した'
[ -f "$WORK/root/etc/calamares/branding.desc" ] || fail 'Calamares のほかのファイルを消した'

# modprobe 設定にほかのモジュールの行があれば、bootkit の行だけを消してファイルを残す。
make_root "$WORK/root"
printf '%s\n' 'options snd_hda_intel power_save=0' >> "$WORK/root/etc/modprobe.d/local.conf"
sh "$remove" "$WORK/root" || fail 'modprobe 設定の書き換えで失敗した'
grep -qx 'options snd_hda_intel power_save=0' "$WORK/root/etc/modprobe.d/local.conf" || fail 'ほかのモジュールの設定を消した'
if grep -q 'bootkit' "$WORK/root/etc/modprobe.d/local.conf"; then fail 'options bootkit の行が残った'; fi
[ ! -e "$WORK/root/etc/modprobe.d/local.conf.bootkit" ] || fail '作業用の modprobe 設定が残った'

# 一時ファイルを書けなければ、元の modprobe 設定を残して失敗する。
make_root "$WORK/root"
mkdir "$WORK/root/etc/modprobe.d/local.conf.bootkit"
if sh "$remove" "$WORK/root" 2>/dev/null; then fail '一時ファイルを書けないのに成功した'; fi
[ -f "$WORK/root/etc/modprobe.d/local.conf" ] || fail '一時ファイルを書けないときに modprobe 設定を消した'
grep -qx 'options bootkit flavor=matapad' "$WORK/root/etc/modprobe.d/local.conf" || fail '一時ファイルを書けないときに modprobe 設定を変えた'

# 一時ファイルへの書き込みが失敗しても、元の modprobe 設定を残して失敗する。
make_root "$WORK/root"
mkdir -p "$WORK/failcat"
printf '%s\n' '#!/bin/sh' 'exit 1' > "$WORK/failcat/cat"
chmod +x "$WORK/failcat/cat"
if PATH=$WORK/failcat:$PATH sh "$remove" "$WORK/root" 2>/dev/null; then fail '一時ファイルに書けないのに成功した'; fi
[ -f "$WORK/root/etc/modprobe.d/local.conf" ] || fail '一時ファイルに書けないときに modprobe 設定を消した'
grep -qx 'options bootkit flavor=matapad' "$WORK/root/etc/modprobe.d/local.conf" || fail '一時ファイルに書けないときに modprobe 設定を変えた'
[ ! -e "$WORK/root/etc/modprobe.d/local.conf.bootkit" ] || fail '書き込みに失敗した一時ファイルが残った'
[ ! -e "$WORK/root/etc/modprobe.d/local.conf.bootkit.rc" ] || fail '書き込みに失敗した検査用のファイルが残った'

# 置き換えに失敗しても、元の modprobe 設定を残して失敗する。
make_root "$WORK/root"
printf '%s\n' 'options snd_hda_intel power_save=0' >> "$WORK/root/etc/modprobe.d/local.conf"
mkdir -p "$WORK/failmv"
printf '%s\n' '#!/bin/sh' 'exit 1' > "$WORK/failmv/mv"
chmod +x "$WORK/failmv/mv"
if PATH=$WORK/failmv:$PATH sh "$remove" "$WORK/root" 2>/dev/null; then fail '一時ファイルを置き換えられないのに成功した'; fi
grep -qx 'options bootkit flavor=matapad' "$WORK/root/etc/modprobe.d/local.conf" || fail '置き換えに失敗したときに modprobe 設定を変えた'
grep -qx 'options snd_hda_intel power_save=0' "$WORK/root/etc/modprobe.d/local.conf" || fail '置き換えに失敗したときにほかの設定を消した'
[ ! -e "$WORK/root/etc/modprobe.d/local.conf.bootkit" ] || fail '置き換えに失敗した一時ファイルが残った'
[ ! -e "$WORK/root/etc/modprobe.d/local.conf.bootkit.rc" ] || fail '置き換えに失敗した検査用のファイルが残った'

# 書き換えても元の modprobe 設定の権限を保つ。
make_root "$WORK/root"
printf '%s\n' 'options snd_hda_intel power_save=0' >> "$WORK/root/etc/modprobe.d/local.conf"
chmod 600 "$WORK/root/etc/modprobe.d/local.conf"
sh "$remove" "$WORK/root" || fail 'modprobe 設定の書き換えで失敗した'
[ "$(stat -c %a "$WORK/root/etc/modprobe.d/local.conf")" = 600 ] || fail 'modprobe 設定の権限が変わった'

# 置き換えの前後で同期する。
make_root "$WORK/root"
printf '%s\n' 'options snd_hda_intel power_save=0' >> "$WORK/root/etc/modprobe.d/local.conf"
mkdir -p "$WORK/countsync"
cat > "$WORK/countsync/sync" <<'STUB'
#!/bin/sh
printf '%s\n' "$@" >> "$SYNC_LOG"
STUB
chmod +x "$WORK/countsync/sync"
: > "$WORK/sync.log"
SYNC_LOG=$WORK/sync.log PATH=$WORK/countsync:$PATH sh "$remove" "$WORK/root" || fail '同期つきの書き換えで失敗した'
grep -Fxq "$WORK/root/etc/modprobe.d/local.conf.bootkit" "$WORK/sync.log" || fail '一時ファイルを同期していない'
grep -Fxq "$WORK/root/etc/modprobe.d" "$WORK/sync.log" || fail '親ディレクトリを同期していない'
[ "$(grep -c '' "$WORK/sync.log")" -ge 2 ] || fail '書き換えの前後で同期していない'

# 導入先のルート自体がシンボリックリンクなら、何も削除しない。
make_root "$WORK/root"
ln -s root "$WORK/root-link"
if sh "$remove" "$WORK/root-link" 2>/dev/null; then fail '導入先のルートがシンボリックリンクなのに成功した'; fi
[ -f "$WORK/root/etc/modprobe.d/local.conf" ] || fail '導入先のルートのリンク先の modprobe 設定を消した'
[ -f "$WORK/root/usr/lib/bootkit/remove-live-parts" ] || fail '導入先のルートのリンク先の部品を消した'

# 末尾の / や /. を付けても、ルートのシンボリックリンクは拒否する。
if sh "$remove" "$WORK/root-link/." 2>/dev/null; then fail 'root-link/. で成功した'; fi
if sh "$remove" "$WORK/root-link/" 2>/dev/null; then fail 'root-link/ で成功した'; fi
# 途中にシンボリックリンクがあるルートも拒否する。
ln -s . "$WORK/mid-link"
if sh "$remove" "$WORK/mid-link/root" 2>/dev/null; then fail '途中にリンクがあるルートで成功した'; fi
# パス名展開でシンボリックリンクの検査を回避できない。
make_root "$WORK/root"
mkdir -p "$WORK/root1"
ln -s root "$WORK/root[1]"
if (cd "$WORK" && sh "$remove" "root[1]") 2>/dev/null; then fail 'パス名展開で成功した'; fi
[ -f "$WORK/root/etc/modprobe.d/local.conf" ] || fail 'パス名展開のリンク先の modprobe 設定を消した'

# 末尾に改行を含むディレクトリから相対パスを渡しても、シンボリックリンクを拒否する。
make_root "$WORK/root"
nl_dir="$WORK/newline
"
mkdir -p "$nl_dir"
ln -s "$WORK/root" "$nl_dir/target"
if (cd "$nl_dir" && sh "$remove" target) 2>/dev/null; then fail '改行を含むディレクトリの相対パスで成功した'; fi
[ -f "$WORK/root/etc/modprobe.d/local.conf" ] || fail '改行を含むディレクトリのリンク先の modprobe 設定を消した'

# udev の上書きがシンボリックリンクなら、リンク先を読まずに失敗する。
make_root "$WORK/root"
mv "$WORK/root/etc/initramfs-tools/scripts/init-top/udev" "$WORK/root/etc/initramfs-tools/scripts/init-top/udev.real"
ln -s udev.real "$WORK/root/etc/initramfs-tools/scripts/init-top/udev"
if sh "$remove" "$WORK/root" 2>/dev/null; then fail 'シンボリックリンクの udev で成功した'; fi
[ -L "$WORK/root/etc/initramfs-tools/scripts/init-top/udev" ] || fail 'シンボリックリンクの udev を置き換えた'
grep -q 'bootkit-safe' "$WORK/root/etc/initramfs-tools/scripts/init-top/udev.real" || fail 'udev のリンク先を変えた'

# etc がシンボリックリンクなら、その下の設定を削除しない。
make_root "$WORK/root"
mv "$WORK/root/etc" "$WORK/root/etc.real"
ln -s etc.real "$WORK/root/etc"
if sh "$remove" "$WORK/root" 2>/dev/null; then fail 'etc がシンボリックリンクなのに成功した'; fi
[ -f "$WORK/root/etc.real/modprobe.d/local.conf" ] || fail 'etc のリンク先の modprobe 設定を消した'
[ -f "$WORK/root/etc.real/systemd/system/bootkit-survey.service" ] || fail 'etc のリンク先のサービスを消した'

# modprobe 設定がシンボリックリンクなら、リンクを置き換えずに失敗する。
make_root "$WORK/root"
mv "$WORK/root/etc/modprobe.d/local.conf" "$WORK/root/etc/modprobe.d/other.conf"
ln -s other.conf "$WORK/root/etc/modprobe.d/local.conf"
if sh "$remove" "$WORK/root" 2>/dev/null; then fail 'シンボリックリンクの modprobe 設定で成功した'; fi
[ -L "$WORK/root/etc/modprobe.d/local.conf" ] || fail 'シンボリックリンクの modprobe 設定を置き換えた'
grep -qx 'options bootkit flavor=matapad' "$WORK/root/etc/modprobe.d/other.conf" || fail 'シンボリックリンクの参照先を変えた'

# modprobe.d ディレクトリがシンボリックリンクなら、設定を読まずに失敗する。
make_root "$WORK/root"
mv "$WORK/root/etc/modprobe.d" "$WORK/root/etc/modprobe.d.real"
ln -s modprobe.d.real "$WORK/root/etc/modprobe.d"
if sh "$remove" "$WORK/root" 2>/dev/null; then fail 'シンボリックリンクの modprobe.d で成功した'; fi
[ -L "$WORK/root/etc/modprobe.d" ] || fail 'シンボリックリンクの modprobe.d を置き換えた'

# 導入先がなければ失敗する。
if sh "$remove" "$WORK/missing" 2>/dev/null; then fail '存在しない導入先で成功した'; fi

# finish-install の hook: Calamares があれば purge してから部品を消し、導入は止めない。
mkdir -p "$WORK/bin"
cat > "$WORK/bin/in-target" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >> "$CALLS"
[ "${IN_TARGET_FAIL:-0}" != 1 ] || exit 1
STUB
chmod +x "$WORK/bin/in-target"
CALLS=$WORK/calls
PATH=$WORK/bin:$PATH
BOOTKIT_TARGET=$WORK/root
BOOTKIT_REMOVE_LIVE_PARTS=$remove
export CALLS PATH BOOTKIT_TARGET BOOTKIT_REMOVE_LIVE_PARTS
for case in calamares live-tools plain in-target-fail remove-fail; do
    make_root "$WORK/root"
    : > "$CALLS"
    unset IN_TARGET_FAIL
    BOOTKIT_REMOVE_LIVE_PARTS=$remove
    case "$case" in
        calamares|in-target-fail)
            mkdir -p "$WORK/root/var/lib/dpkg/info"
            : > "$WORK/root/var/lib/dpkg/info/calamares.list"
            ;;
        live-tools)
            mkdir -p "$WORK/root/var/lib/dpkg/info"
            : > "$WORK/root/var/lib/dpkg/info/live-tools.list"
            ;;
    esac
    [ "$case" != in-target-fail ] || IN_TARGET_FAIL=1
    [ "$case" != remove-fail ] || BOOTKIT_REMOVE_LIVE_PARTS=false
    export IN_TARGET_FAIL BOOTKIT_REMOVE_LIVE_PARTS
    sh "$finish" > "$WORK/output" 2>&1 || fail "$case: 導入を止めた"
    case "$case" in
        calamares|in-target-fail)
            [ "$(cat "$CALLS")" = 'apt-get --yes purge calamares calamares-settings-debian' ] || fail "$case: Calamares を purge しなかった"
            ;;
        live-tools)
            [ "$(cat "$CALLS")" = 'apt-get --yes purge live-tools' ] || fail "$case: live-tools を purge しなかった"
            ;;
        *) [ ! -s "$CALLS" ] || fail "$case: Calamares がないのに in-target を呼んだ" ;;
    esac
    case "$case" in
        remove-fail) grep -q 'could not remove every Live-only part' "$WORK/output" || fail 'remove-fail: 警告がない' ;;
        *) check_removed "$WORK/root" ;;
    esac
    [ "$case" != in-target-fail ] || grep -q 'could not purge calamares' "$WORK/output" || fail 'in-target-fail: 警告がない'
done
if [ ! -x "$remove" ] || [ ! -x "$finish" ]; then fail '実行権限がない'; fi
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck "$remove" "$finish" "$0"
fi
echo 'ALL PASS: 導入先の Live 用部品の削除・残す物・Calamares の purge・失敗時も導入を続ける'
