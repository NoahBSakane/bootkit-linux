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
        grep -qx '    - command: "/usr/lib/bootkit/remove-live-parts ${ROOT}"' "$shellconf" ||
            { echo 'FAIL: shellprocess does not run remove-live-parts on ROOT' >&2; exit 1; }
        grep -qx 'dontChroot: true' "$shellconf" ||
            { echo 'FAIL: shellprocess runs inside the target' >&2; exit 1; }
        [ -x "$hook" ] || { echo 'FAIL: Calamares live-parts hook is missing' >&2; exit 1; }
        python3 - "$localeconf" <<'PY'
import sys
import yaml
conf = yaml.safe_load(open(sys.argv[1]))
assert conf['geoip'] == {'style': 'json', 'url': 'https://geoip.kde.org/v1/calamares', 'selector': ''}
assert (conf['region'], conf['zone']) == ('America', 'New_York')
PY
        [ -x "$iconscript" ] || { echo 'FAIL: install icon script is missing' >&2; exit 1; }
        sh -n "$iconscript"
        grep -qx 'add-calamares-desktop-icon' "$iconscript" ||
            { echo 'FAIL: install icon script does not create the icon' >&2; exit 1; }
        # shellcheck disable=SC2016
        grep -qx '    gio set -t string "$icon" metadata::trust true' "$iconscript" ||
            { echo 'FAIL: install icon is not marked trusted' >&2; exit 1; }
        cp "$hook" "$WORK/0250.hook"
    else
        for path in "$config" "$remover" "$shellconf" "$hook" "$localeconf" "$iconscript"; do
            [ ! -e "$path" ] || { echo "FAIL: LXQt-only file outside LXQt: $path" >&2; exit 1; }
        done
    fi
done

# Run the generated hook against a small copy of the Debian settings files.
fixture=$WORK/fixture
mkdir -p "$fixture/modules"
# The hook runs from inside the fixture so that the path may hold spaces.
sed -e "s#/etc/calamares#.#g" -e "s#/etc/xdg/autostart#.#g" "$WORK/0250.hook" > "$WORK/0250-local.hook"
write_fixture() {
    cat > "$fixture/calamares-desktop-icon.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Add Calamares Desktop Icon
Exec=add-calamares-desktop-icon
NoDisplay=true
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
[ "$(grep '^Exec=' "$fixture/calamares-desktop-icon.desktop")" = 'Exec=bootkit-install-icon' ] ||
    { echo 'FAIL: install icon autostart was not replaced' >&2; exit 1; }
grep -qx 'NoDisplay=true' "$fixture/calamares-desktop-icon.desktop" ||
    { echo 'FAIL: install icon autostart lost its other lines' >&2; exit 1; }
if (cd "$fixture" && sh "$WORK/0250-local.hook") 2>/dev/null; then
    echo 'FAIL: Calamares hook ran twice' >&2; exit 1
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
grep -q '0250-calamares-live-parts.hook.chroot' "$HERE/auto/layers" ||
    { echo 'FAIL: auto/layers does not run the Calamares hook' >&2; exit 1; }
echo 'ALL PASS: LXQt-only Calamares base/delta order, exclusions and Live-part removal'
