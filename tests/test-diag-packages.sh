#!/bin/sh
# 共通の道具・GUI 限定パッケージを、コピーと lb のスタブで検査する。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-$HERE}/test-diag-packages.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
SOURCE=${DIAG_SOURCE_ROOT:-$HERE}
cp -R "$SOURCE/auto" "$SOURCE/config" "$WORK/"
mkdir -p "$WORK/bin"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/lb"
chmod +x "$WORK/bin/lb"
PATH=$WORK/bin:$PATH
export PATH
python3 - "$WORK" "$HERE/tests/test-diag-packages.sh" "${1:-}" <<'PYTHON'
from collections import Counter
from pathlib import Path
import os
import shutil
import subprocess
import sys

root, script, mode = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
required = '''f2fs-tools jfsutils wget lsof strace jq git smbclient vim
sg3-utils screen net-tools traceroute whois mtr-tiny rfkill wireless-tools
 iotop sysstat ipmitool kexec-tools openvpn wireguard-tools minicom picocom
sleuthkit ewf-tools 7zip xorriso squashfs-tools lftp borgbackup gnupg zerofree
vim-tiny upower acpi lm-sensors stress-ng memtester hdparm iw
ethtool usbutils pciutils dmidecode nwipe chntpw dislocker'''.split()

def require(ok, message):
    if not ok:
        sys.exit('FAIL: ' + message)

def packages(path):
    return [name for line in path.read_text().splitlines()
            for name in line.split('#', 1)[0].split()]

lists = root / 'config/package-lists'
base = set(packages(lists / 'base.list.chroot'))
require(set('openssh-server mdadm btrfs-progs smartmontools live-boot live-config initramfs-tools'.split()) <= base,
        '基本層の必須パッケージが欠落')
require({'e2fsprogs', 'kmod', 'util-linux', 'procps', 'coreutils', 'sudo'} <= base,
        '移管した基本パッケージが基本層に無い')
require('systemd-timesyncd' in base, '基本層に時刻合わせ(systemd-timesyncd)が無い')
require(not ({'nwipe', 'chntpw', 'dislocker', 'clonezilla', 'cockpit'} & base),
        '基本層に差分パッケージが混入')
# 2725ad8 の参照集合に無い keyboard 設定の追加導入は、基本層に入れない。
# keyboard-configuration 自体は参照にもあるので残す。
console_setup = {'console-setup', 'console-setup-linux'}
require(not (console_setup & base), '参照に無い console-setup が基本層に混入')
require('kbd' not in base, '参照に無い kbd が基本層に混入')
for arch in ('amd64', 'arm64'):
    target = root / arch
    target.mkdir()
    subprocess.run(['sh', 'auto/flavor', 'diag', str(target), arch], cwd=root, check=True)
    names = packages(target / 'diag.packages')
    require(set(required) <= set(names), '共通パッケージが欠落')
    require('openipmi' in names, 'openipmi が diag 層に無い')
    dropin = target / 'config/includes.chroot/etc/systemd/system/openipmi.service.d/bmc.conf'
    require(dropin.read_text() == '[Unit]\n'
            'ConditionPathExists=|/sys/firmware/dmi/entries/38-0\n'
            'ConditionPathExistsGlob=|/sys/bus/acpi/devices/IPI0001:*\n',
            'openipmi が BMC のある機械だけで起動する条件になっていない')
    require(all(n == 1 for n in Counter(names).values()), '共通パッケージが重複')
    require(not (base & set(names)), '基本層と diag 層の指定が重複')
    require(not (console_setup & set(names)), '参照に無い console-setup が diag 層に混入')
    require('kbd' not in names, '参照に無い kbd が diag 層に混入')
    expected = {'grub-pc-bin', 'grub-efi-amd64-bin', 'memtest86+'} if arch == 'amd64' else {'grub-efi-arm64-bin'}
    boot_tools = {'grub-pc-bin', 'grub-efi-amd64-bin', 'grub-efi-arm64-bin', 'memtest86+'}
    require(set(names) & boot_tools == expected, f'{arch} の修復ツールが不正')
    storage = packages(root / 'config/layer-packages/storage.list')
    require(storage[:6] == ['cockpit', 'cockpit-storaged', 'cockpit-system', 'restic', 'cryptsetup', 'curl'] and
            sorted(storage[6:]) == sorted('samba mergerfs xfsprogs attr hdparm lm-sensors fio time python3 gpg gpgv '
                                          'unattended-upgrades avahi-daemon libnss-mdns'.split()),
            'storage 層の一覧が不正')
    # 導入後の束が apt を使わずに済むよう、保管機が要る物は基本層か storage 層のどちらか一方にある。
    require(set('e2fsprogs util-linux mdadm btrfs-progs smartmontools systemd-timesyncd'.split()) <= base,
            '保管機が要る物が基本層に無い')
    require(not (base & set(storage)), '基本層と storage 層の指定が重複')
    dynamata = packages(root / 'config/layer-packages/dynamata.list')
    require(sorted(dynamata) == sorted('cockpit cockpit-system curl python3 unattended-upgrades avahi-daemon '
                                       'libnss-mdns'.split()), 'Dynamata の層の一覧が不正')
    require(not (base & set(dynamata)), '基本層と Dynamata の層の指定が重複')
    require(packages(root / 'config/layer-packages/live.list') == ['avahi-daemon'], 'Live 専用の層の一覧が不正')
    require('firefox-esr' not in base | set(names) | set(storage) | set(dynamata), '導入先に入る層に Firefox が混入')
    require(not list(lists.glob('storage.list*')), 'live-build の一覧に storage が混入')
    # GUI → CLI の切り替え後にも混入しないことを確認する。
    for flavor in ('lxqt', 'icewm', 'cli'):
        subprocess.run(['sh', 'auto/config'], cwd=root,
                       env=dict(os.environ, ARCH=arch, FLAVOR=""), check=True)
        subprocess.run(["sh", "auto/flavor", flavor], cwd=root, check=True)
        visible = [name for path in lists.glob('*.list.chroot') for name in packages(path)]
        require(visible.count('gparted') == (0 if flavor == 'cli' else 1),
                'gparted のフレーバー分離が不正')
        gui = set(packages(lists / f'{flavor}.list.chroot')) if flavor != 'cli' else set()
        require(set(visible) == base | gui, 'live-build の一覧に diag または storage が混入')
        require(not (console_setup & set(visible)), '参照に無い console-setup が live-build の一覧に混入')
        if flavor == 'icewm':
            require('kbd' in gui, 'icewm の kbd が欠落')
        else:
            require('kbd' not in set(visible), '参照に無い kbd が混入')
    print(f'PASS: {arch} の基本・diag・storage の一覧と修復ツール')
if shutil.which('shellcheck'):
    subprocess.run(['shellcheck', '-s', 'sh', script], check=True)
print('PASS: 全6構成の gparted 分離')

if mode == '--mutation-check':
    mutations = {
        'missing': ('config/layer-packages/diag.list', 'f2fs-tools\n', '',
                    '共通パッケージが欠落'),
        'duplicate': ('config/layer-packages/diag.list', 'wget\n', 'wget\nwget\n',
                      '共通パッケージが重複'),
        'cli-gparted': ('auto/flavor', 'cli) ;;',
                        'cli) echo gparted > config/package-lists/cli.list.chroot ;;',
                        'gparted のフレーバー分離が不正'),
        'gui-missing': ('auto/flavor', 'calamares-settings-debian gparted >',
                        'calamares-settings-debian >', 'gparted のフレーバー分離が不正'),
        'console-setup-base': ('config/package-lists/base.list.chroot', 'keyboard-configuration\n',
                        'keyboard-configuration\nconsole-setup\n',
                        '参照に無い console-setup が基本層に混入'),
    }
    for name, (file, old, new, expected) in mutations.items():
        mutant = root / name
        mutant.mkdir()
        for directory in ('auto', 'config'):
            shutil.copytree(root / directory, mutant / directory, symlinks=True)
        path = mutant / file
        text = path.read_text()
        require(old in text, '変異条件が元ファイルにない: ' + name)
        path.write_text(text.replace(old, new))
        result = subprocess.run(['sh', script], capture_output=True, text=True,
                                env=dict(os.environ, DIAG_SOURCE_ROOT=str(mutant)))
        require(result.returncode == 1 and expected in result.stderr,
                '壊した版が所定の理由で失敗しない: ' + name + result.stderr)
        print('PASS: 壊した版を検出 (' + name + ': ' + expected + ')')
print('ALL PASS: 診断パッケージ・GUI 分離')
PYTHON
# 推奨から戻した物(2026-12-19)は、両アーキテクチャの diag 層に明示する。
for arch in amd64 arm64; do
    out=$(mktemp -d "${TMPDIR:-/tmp}/diag-rec.XXXXXX")
    sh "$HERE/auto/flavor" diag "$out" "$arch" > /dev/null
    for package in bash-completion os-prober zip lrzsz patch "grub-efi-$arch-signed" shim-signed mokutil; do
        grep -qx "$package" "$out/diag.packages" || { echo "FAIL: $arch の diag に $package がない" >&2; exit 1; }
    done
    rm -rf "${out:?}"
done
echo 'ALL PASS: 推奨から戻した物'
