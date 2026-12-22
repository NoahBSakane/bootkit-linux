#!/bin/sh
# Portable checks; actual squashfs/overlay isolation runs in the binary hook.
set -eu
HERE=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "$HERE/test-layers.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
for script in auto/build auto/layers; do bash -n "$HERE/$script"; done
for script in auto/modules auto/flavor; do sh -n "$HERE/$script"; done
if command -v shellcheck >/dev/null 2>&1; then
    shellcheck "$HERE/auto/build" "$HERE/auto/layers" "$HERE/auto/modules" "$HERE/auto/flavor"
fi
# 推奨パッケージ・自動起動・起動ごとの再生成を、要らないところで持たない(実物は CI の build で確かめる)。
layers=$HERE/auto/layers
# shellcheck disable=SC2016
grep -q '10-diag) list=$dir/diag.packages; options=(--no-install-recommends modemmanager-)' "$layers"
grep -q 'systemctl disable openvpn.service rpcbind.service rpcbind.socket nfs-client.target' "$layers"
grep -q 'apt-get purge -y cups-daemon cups-browsed avahi-daemon' "$layers"
grep -q 'apt-get -s autoremove --purge' "$layers"
# shellcheck disable=SC2016
grep -q 'comm -23 - <(cut -f1 "$dir/before.packages"' "$layers"
grep -q "find /etc -xdev -type d -empty -exec touch '{}/.bootkit-keep' ';'" "$layers"
grep -q 'find /etc -xdev -name .bootkit-keep -type f -delete' "$layers"
if grep -q 'apt-get autoremove' "$layers"; then echo 'FAIL: autoremove may purge lower-layer packages' >&2; exit 1; fi
grep -q 'Purging packages no longer needed in %s' "$layers" || { echo 'FAIL: layers do not purge their own orphans' >&2; exit 1; }
grep -q 'config/hooks/live/9990-update-done.hook.chroot' "$layers"
[ -x "$HERE/config/hooks/live/9990-update-done.hook.chroot" ]
grep -qx 'touch -r /usr /etc/.updated /var/.updated' "$HERE/config/hooks/live/9990-update-done.hook.chroot"
sh "$HERE/auto/modules" generate "$WORK/live"
for image in filesystem 10-diag 10-icewm 10-lxqt 10-storage 10-cli-live 10-icewm-live 10-lxqt-live; do printf 'fake\n' > "$WORK/live/$image.squashfs"; done
sh "$HERE/auto/modules" check "$WORK/live"
[ "$(find "$WORK/live" -name '*.module' -exec basename {} \; | sort)" = "$(printf '%s\n' cli.module icewm.module lxqt.module)" ]
for flavor in cli icewm lxqt; do
    {
        printf '%s\n' filesystem.squashfs 10-diag.squashfs
        [ "$flavor" = cli ] || printf '10-%s.squashfs\n' "$flavor"
        printf '10-%s-live.squashfs\n' "$flavor"
    } > "$WORK/expected-module"
    cmp "$WORK/expected-module" "$WORK/live/$flavor.module"
done
# Each malformed manifest must fail independently.
for condition in missing-base missing-delta reversed extra-layer absent-image; do
    sh "$HERE/auto/modules" generate "$WORK/live"
    case "$condition" in
        missing-base) printf '10-icewm.squashfs\n' > "$WORK/live/icewm.module" ;;
        missing-delta) printf 'filesystem.squashfs\n10-diag.squashfs\n' > "$WORK/live/icewm.module" ;;
        reversed) printf 'filesystem.squashfs\n10-lxqt.squashfs\n10-diag.squashfs\n' > "$WORK/live/lxqt.module" ;;
        extra-layer) printf '10-lxqt.squashfs\n' >> "$WORK/live/icewm.module" ;;
        absent-image) rm "$WORK/live/10-lxqt.squashfs" ;;
    esac
    if sh "$HERE/auto/modules" check "$WORK/live" > "$WORK/$condition.log" 2>&1; then
        echo "FAIL: accepted $condition" >&2; exit 1
    fi
    printf 'fake\n' > "$WORK/live/10-lxqt.squashfs"
    echo "PASS: rejected $condition"
done
# Verify real stage orchestration, including failure propagation through tee.
hook=$HERE/config/hooks/live/0900-layers.hook.binary
sh -n "$hook"
sed -n '/^\.\.\/auto\/layers /p' "$hook" > "$WORK/hook-stages"
# shellcheck disable=SC2016
printf '%s\n' '../auto/layers build "$PWD/live"' '../auto/layers check "$PWD/live"' > "$WORK/expected"
cmp "$WORK/expected" "$WORK/hook-stages"
mkdir -p "$WORK/build/auto" "$WORK/bin"
cp "$HERE/auto/build" "$WORK/build/auto/"
cat > "$WORK/bin/lb" <<'STUB'
#!/bin/sh
set -e
printf '%s\n' "$*" >> "$STAGES"
[ "$1" != "${FAIL_STAGE:-}" ]
case "$1" in
    chroot)
        mkdir -p chroot/etc/apt/sources.list.d
        cp "$FIXTURES/sources.list" chroot/etc/apt/
        cp "$FIXTURES/security.sources" chroot/etc/apt/sources.list.d/
        ;;
    installer)
        printf '%s\n' 'deb file:/run/live/medium trixie main' > chroot/etc/apt/sources.list
        rm -f chroot/etc/apt/sources.list.d/security.sources
        ;;
    binary)
        cmp "$FIXTURES/sources.list" .layers/apt-sources/sources.list
        cmp "$FIXTURES/security.sources" .layers/apt-sources/sources.list.d/security.sources
        ;;
esac
STUB
cat > "$WORK/build/auto/layers" <<'STUB'
#!/bin/sh
printf '%s\n' layers >> "$STAGES"
STUB
chmod +x "$WORK/bin/lb" "$WORK/build/auto/layers"
STAGES=$WORK/stages; export STAGES
FIXTURES=$WORK; export FIXTURES
printf '%s\n' 'deb https://mirror.example/debian trixie main contrib non-free-firmware' \
    'deb https://mirror.example/debian trixie-updates main' > "$FIXTURES/sources.list"
printf '%s\n' 'Types: deb' 'URIs: https://security.example/debian' 'Suites: trixie-security' \
    'Components: main' 'Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg' > "$FIXTURES/security.sources"
(cd "$WORK/build" && PATH="$WORK/bin:$PATH" bash auto/build)
printf '%s\n' bootstrap chroot installer binary source > "$WORK/expected"
cmp "$STAGES" "$WORK/expected"
: > "$STAGES"
if (cd "$WORK/build" && PATH="$WORK/bin:$PATH" FAIL_STAGE=chroot bash auto/build); then
    echo 'FAIL: swallowed lb failure' >&2; exit 1
fi
printf '%s\n' bootstrap chroot > "$WORK/expected"
cmp "$STAGES" "$WORK/expected"
echo 'ALL PASS: modules, layer syntax, build stages and failure propagation'
