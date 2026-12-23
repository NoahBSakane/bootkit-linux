#!/bin/sh
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "$HERE/test-calamares.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
for flavor in lxqt icewm cli lxqt cli; do
    sh "$HERE/auto/flavor" "$flavor" "$WORK"
    config=$WORK/config/includes.chroot/etc/calamares/modules/unpackfs.conf
    remover=$WORK/config/includes.chroot/usr/lib/bootkit/remove-live-parts
    shellconf=$WORK/config/includes.chroot/etc/calamares/modules/shellprocess-bootkit-live-parts.conf
    hook=$WORK/config/hooks/live/0250-calamares-live-parts.hook.chroot
    localeconf=$WORK/config/includes.chroot/etc/calamares/modules/locale.conf
    iconscript=$WORK/config/includes.chroot/usr/local/bin/bootkit-install-icon
    powerscript=$WORK/config/includes.chroot/usr/local/bin/bootkit-powermanagement
    if [ "$flavor" = lxqt ]; then
        python3 - "$config" <<'PY'
from pathlib import Path
import re
import sys
text = Path(sys.argv[1]).read_text()
assert re.findall(r'source: "([^"]+)"', text) == [
    '/run/live/medium/live/filesystem.squashfs',
    '/run/live/medium/live/10-diag.squashfs',
    '/run/live/medium/live/10-lxqt.squashfs']
assert text.count('sourcefs: "squashfs"') == 3
assert text.count('destination: ""') == 3
for path in ('/boot', '/etc/fstab', '/etc/crypttab', '/etc/default/locale',
             '/var/cache/apt', '/var/lib/apt/lists', '/var/log'):
    assert text.count('"' + path + '"') == 2
PY
        cmp "$HERE/config/includes.installer/usr/lib/bootkit/remove-live-parts" "$remover" ||
            { echo 'FAIL: LXQt remove-live-parts differs from the installer copy' >&2; exit 1; }
        [ -x "$remover" ] || { echo 'FAIL: LXQt remove-live-parts is not executable' >&2; exit 1; }
        # shellcheck disable=SC2016
        grep -qx '    - command: "-/usr/lib/bootkit/remove-live-parts ${ROOT}"' "$shellconf" ||
            { echo 'FAIL: shellprocess does not run remove-live-parts on ROOT' >&2; exit 1; }
        # shellcheck disable=SC2016
        if [ "$(grep -c '^    - command: "-/usr/lib/bootkit/' "$shellconf")" != 3 ] ||
            ! grep -qx '    - command: "-/usr/lib/bootkit/remove-bios-efi-boot ${ROOT}"' "$shellconf" ||
            ! grep -qx '    - command: "-/usr/lib/bootkit/set-locale ${ROOT}"' "$shellconf"; then
            echo 'FAIL: shellprocess does not run the BIOS cleanup and locale scripts' >&2; exit 1
        fi
        cmp "$HERE/config/includes.installer/usr/lib/bootkit/remove-bios-efi-boot" "$(dirname "$remover")/remove-bios-efi-boot" ||
            { echo 'FAIL: LXQt remove-bios-efi-boot differs from the installer copy' >&2; exit 1; }
        [ ! -e "$(dirname "$remover")/set-locale" ] ||
            { echo 'FAIL: LXQt layer duplicates set-locale from the base layer' >&2; exit 1; }
        grep -qx 'dontChroot: true' "$shellconf" ||
            { echo 'FAIL: shellprocess runs inside the target' >&2; exit 1; }
        [ -x "$hook" ] || { echo 'FAIL: Calamares live-parts hook is missing' >&2; exit 1; }
        python3 - "$localeconf" <<'PY'
import sys
import yaml
conf = yaml.safe_load(open(sys.argv[1]))
assert conf['geoip'] == {'style': 'json', 'url': 'https://geoip.kde.org/v1/calamares', 'selector': ''}
assert (conf['region'], conf['zone']) == ('Asia', 'Yakutsk')
PY
        [ -x "$iconscript" ] || { echo 'FAIL: install icon script is missing' >&2; exit 1; }
        # diag は推奨を入れないので、アイコン(xdg-user-dir)と UEFI の導入先の shim は LXQt が自分で入れる。
        for package in xdg-user-dirs shim-signed "grub-efi-$(dpkg --print-architecture)-signed" mokutil; do
            grep -qx "$package" "$WORK/config/package-lists/lxqt.list.chroot" ||
                { echo "FAIL: LXQt layer does not install $package" >&2; exit 1; }
        done
        sh -n "$iconscript"
        grep -qx 'add-calamares-desktop-icon' "$iconscript" ||
            { echo 'FAIL: install icon script does not create the icon' >&2; exit 1; }
        # shellcheck disable=SC2016
        grep -qx '    gio set -t string "$icon" metadata::trust true' "$iconscript" ||
            { echo 'FAIL: install icon is not marked trusted' >&2; exit 1; }
        [ -x "$powerscript" ] || { echo 'FAIL: power management wrapper is missing' >&2; exit 1; }
        cp "$powerscript" "$WORK/power.sh"
        cp "$hook" "$WORK/0250.hook"
        cp "$localeconf" "$WORK/locale.conf"
    else
        for path in "$config" "$remover" "$shellconf" "$hook" "$localeconf" "$iconscript" "$powerscript" \
            "$(dirname "$remover")/set-locale" "$(dirname "$remover")/remove-bios-efi-boot"; do
            [ ! -e "$path" ] || { echo "FAIL: LXQt-only file outside LXQt: $path" >&2; exit 1; }
        done
    fi
done

# Run the generated hook against a small copy of the Debian settings files.
fixture=$WORK/fixture
mkdir -p "$fixture/modules"
# The hook runs from inside the fixture so that the path may hold spaces.
sed -e "s#/etc/calamares#.#g" -e "s#/etc/xdg/autostart#.#g" -e "s#/usr/share/zoneinfo#./zoneinfo#g" \
    -e "s#/usr/bin#.#g" -e "s#/usr/share/sddm/themes/debian-elarun#.#g" \
    "$WORK/0250.hook" > "$WORK/0250-local.hook"
write_fixture() {
    mkdir -p "$fixture/zoneinfo"
    cp "$WORK/locale.conf" "$fixture/modules/locale.conf"
    printf '%s\n' '# comment Asia/Yakutsk' 'JP\t+353916+1394441\tAsia/Tokyo' \
        'RU\t+6200+12940\tAsia/Yakutsk\tMSK+06 - Lena River' | sed 's/\\t/\t/g' > "$fixture/zoneinfo/zone.tab"
    cat > "$fixture/calamares-desktop-icon.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Add Calamares Desktop Icon
Exec=add-calamares-desktop-icon
NoDisplay=true
EOF
    cat > "$fixture/lxqt-powermanagement.desktop" <<'EOF'
[Desktop Entry]
Type=Application
TryExec=lxqt-powermanagement
Exec=lxqt-powermanagement
X-LXQt-Module=true
EOF
    cat > "$fixture/Main.qml" <<'EOF'
                    Timer {
                        id: time
                        onTriggered: {
                            dateTime.text = Qt.formatDateTime(new Date(), "dddd, dd MMMM yyyy HH:mm AP")
                        }
                    }
EOF
    cat > "$fixture/calamares-install-debian" <<'EOF'
#!/bin/sh
export QT_AUTO_SCREEN_SCALE_FACTOR=1
xhost +si:localuser:root
pkexec calamares
xhost -si:localuser:root
EOF
    cat > "$fixture/settings.conf" <<'EOF'
---
modules-search: [ local ]

sequence:
- show:
  - welcome
- exec:
  - packages
  - plymouthcfg
  - initramfscfg
  - initramfs
- show:
  - finished
EOF
    cat > "$fixture/modules/packages.conf" <<'EOF'
---
backend: apt
operations:
  - remove:
      - 'live-boot'
      - 'calamares-settings-debian'
EOF
}
write_fixture
(cd "$fixture" && sh "$WORK/0250-local.hook")
python3 - "$fixture" <<'PY2'
import sys
import yaml
root = sys.argv[1]
settings = yaml.safe_load(open(root + '/settings.conf'))
assert settings['instances'] == [{'id': 'bootkit-live-parts', 'module': 'shellprocess',
                                  'config': 'shellprocess-bootkit-live-parts.conf'}]
assert settings['sequence'][1]['exec'] == [
    'packages', 'plymouthcfg', 'shellprocess@bootkit-live-parts', 'initramfscfg', 'initramfs']
packages = yaml.safe_load(open(root + '/modules/packages.conf'))
assert packages['operations'][0]['remove'] == [
    'live-boot', 'calamares-settings-debian', 'calamares', 'live-boot-initramfs-tools']
PY2
grep -qx 'zone: "Yakutsk"' "$fixture/modules/locale.conf" ||
    { echo 'FAIL: fallback time zone is not Asia/Yakutsk' >&2; exit 1; }
[ "$(grep '^Exec=' "$fixture/calamares-desktop-icon.desktop")" = 'Exec=bootkit-install-icon' ] ||
    { echo 'FAIL: install icon autostart was not replaced' >&2; exit 1; }
grep -qx 'NoDisplay=true' "$fixture/calamares-desktop-icon.desktop" ||
    { echo 'FAIL: install icon autostart lost its other lines' >&2; exit 1; }
# 配列の初期値を English (US) にするため、Calamares を米国英語の表示で起こす。
grep -qx 'LANGUAGE=en_US pkexec calamares' "$fixture/calamares-install-debian" ||
    { echo 'FAIL: Calamares is not started with LANGUAGE=en_US' >&2; exit 1; }
[ "$(wc -l < "$fixture/calamares-install-debian")" = 5 ] ||
    { echo 'FAIL: Calamares launcher lost its other lines' >&2; exit 1; }
[ "$(grep '^Exec=' "$fixture/lxqt-powermanagement.desktop")" = 'Exec=bootkit-powermanagement' ] ||
    { echo 'FAIL: power management autostart was not replaced' >&2; exit 1; }
grep -qx 'TryExec=lxqt-powermanagement' "$fixture/lxqt-powermanagement.desktop" ||
    { echo 'FAIL: power management autostart lost its other lines' >&2; exit 1; }
# ログイン画面の時刻を ISO 式の日付と 24 時間表示にする(午前・午後を付けない)。
grep -qF 'dateTime.text = Qt.formatDateTime(new Date(), "yyyy-MM-dd(ddd) HH:mm")' "$fixture/Main.qml" ||
    { echo 'FAIL: greeter clock still shows AM/PM' >&2; exit 1; }
[ "$(wc -l < "$fixture/Main.qml")" = 6 ] ||
    { echo 'FAIL: greeter lost its other lines' >&2; exit 1; }
if (cd "$fixture" && sh "$WORK/0250-local.hook") 2>/dev/null; then
    echo 'FAIL: Calamares hook ran twice' >&2; exit 1
fi
# Asia/Yakutsk が一覧に無ければ、UTC は zone.tab に無いので Asia/Tokyo を選ぶ。
write_fixture
sed -i '/Yakutsk/d' "$fixture/zoneinfo/zone.tab"
(cd "$fixture" && sh "$WORK/0250-local.hook")
if ! grep -qx 'region: "Asia"' "$fixture/modules/locale.conf" || ! grep -qx 'zone: "Tokyo"' "$fixture/modules/locale.conf"; then
    echo 'FAIL: fallback time zone did not move on to Asia/Tokyo' >&2; exit 1
fi
write_fixture
sed -i '/initramfscfg/d' "$fixture/settings.conf"
if (cd "$fixture" && sh "$WORK/0250-local.hook") 2>/dev/null; then
    echo 'FAIL: Calamares hook ignored a missing initramfscfg' >&2; exit 1
fi
write_fixture
sed -i "/calamares-settings-debian/d" "$fixture/modules/packages.conf"
if (cd "$fixture" && sh "$WORK/0250-local.hook") 2>/dev/null; then
    echo 'FAIL: Calamares hook ignored a missing package entry' >&2; exit 1
fi
write_fixture
sed -i 's/^Exec=.*/Exec=other/' "$fixture/calamares-desktop-icon.desktop"
if (cd "$fixture" && sh "$WORK/0250-local.hook") 2>/dev/null; then
    echo 'FAIL: Calamares hook ignored a changed icon autostart' >&2; exit 1
fi
write_fixture
sed -i 's/^Exec=.*/Exec=other/' "$fixture/lxqt-powermanagement.desktop"
if (cd "$fixture" && sh "$WORK/0250-local.hook") 2>/dev/null; then
    echo 'FAIL: Calamares hook ignored a changed power management autostart' >&2; exit 1
fi
write_fixture
sed -i 's/ AP"/"/' "$fixture/Main.qml"
if (cd "$fixture" && sh "$WORK/0250-local.hook") 2>/dev/null; then
    echo 'FAIL: Calamares hook ignored a changed greeter clock' >&2; exit 1
fi
write_fixture
sed -i 's/^pkexec calamares$/pkexec other/' "$fixture/calamares-install-debian"
if (cd "$fixture" && sh "$WORK/0250-local.hook") 2>/dev/null; then
    echo 'FAIL: Calamares hook ignored a changed launcher' >&2; exit 1
fi
# 電源管理: 電池の無い機器では通知を出さない設定を先に書き、電池がある機器と既存の設定には触れない。
power=$WORK/power
run_power() {
    rm -rf "${power:?}/home"
    mkdir -p "$power/home" "$power/bin"
    printf '#!/bin/sh\necho "started $*"\n' > "$power/bin/lxqt-powermanagement"
    chmod +x "$power/bin/lxqt-powermanagement"
    HOME=$power/home XDG_CONFIG_HOME='' BOOTKIT_POWER_SUPPLY=$power/supply BOOTKIT_LID=$power/lid \
        PATH="$power/bin:$PATH" sh "$WORK/power.sh" --x
}
conf=$power/home/.config/lxqt/lxqt-powermanagement.conf
mkdir -p "$power/supply/AC" "$power/supply/hidpp_battery_0" "$power/lid"
printf 'Mains\n' > "$power/supply/AC/type"
printf 'Battery\n' > "$power/supply/hidpp_battery_0/type"
printf 'Device\n' > "$power/supply/hidpp_battery_0/scope"
[ "$(run_power)" = 'started --x' ] || { echo 'FAIL: power management was not started' >&2; exit 1; }
[ "$(cat "$conf")" = "$(printf '%s\n' '[General]' 'enableBatteryWatcher=false' 'enableIdlenessWatcher=true' 'enableLidWatcher=false' 'runCheckLevel=1')" ] ||
    { echo 'FAIL: no-battery settings were not written' >&2; exit 1; }
mkdir -p "$power/lid/LID0"
run_power > /dev/null
grep -qx 'enableLidWatcher=true' "$conf" || { echo 'FAIL: lid was not detected' >&2; exit 1; }
mkdir -p "$power/supply/BAT0"
printf 'Battery\n' > "$power/supply/BAT0/type"
[ "$(run_power)" = 'started --x' ] || { echo 'FAIL: power management was not started on battery' >&2; exit 1; }
[ ! -e "$conf" ] || { echo 'FAIL: settings were written on a machine with a battery' >&2; exit 1; }
rm -rf "${power:?}/supply/BAT0"
mkdir -p "$power/home/.config/lxqt"
HOME=$power/home XDG_CONFIG_HOME='' BOOTKIT_POWER_SUPPLY=$power/supply BOOTKIT_LID=$power/lid PATH="$power/bin:$PATH" \
    sh -c 'printf "[General]\nenableBatteryWatcher=true\n" > "$HOME/.config/lxqt/lxqt-powermanagement.conf"; sh "$1"' sh "$WORK/power.sh" > /dev/null
grep -qx 'enableBatteryWatcher=true' "$conf" || { echo 'FAIL: existing settings were overwritten' >&2; exit 1; }
grep -q '0250-calamares-live-parts.hook.chroot' "$HERE/auto/layers" ||
    { echo 'FAIL: auto/layers does not run the Calamares hook' >&2; exit 1; }
echo 'ALL PASS: LXQt-only Calamares base/delta order, exclusions and Live-part removal'
