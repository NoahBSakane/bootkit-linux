# auto/flavor が set -e と限定リストの引数を先頭に付ける hook 本体。
# shellcheck shell=sh
set -e
[ "$#" -gt 0 ] || { echo 'forky package list is empty' >&2; exit 1; }
source_parts=/etc/apt/sources.list.d
preference_parts=/etc/apt/preferences.d
if [ -n "${APT_CONFIG:-}" ]; then
    apt_paths=$(apt-config shell source_parts Dir::Etc::sourceparts/d preference_parts Dir::Etc::preferencesparts/d)
    eval "$apt_paths"
fi
source_file="${source_parts%/}/forky.list"
pin_file="${preference_parts%/}/forky.pref"
cleanup() {
    status=$?
    trap - 0 HUP INT TERM
    # 一つ失敗しても残りの後始末を試し、失敗を成功に変えない。
    if rm -f "$source_file" "$pin_file" ${all_before:+"$all_before"}; then :; else status=1; fi
    if rm -f "/var/lib/apt/lists/"*_dists_forky_* "/var/lib/apt/lists/partial/"*_dists_forky_*; then :; else status=1; fi
    if apt-get update -o APT::Get::List-Cleanup=true; then :; else status=1; fi
    if apt-get clean; then :; else status=1; fi
    exit "$status"
}
trap cleanup 0
trap 'exit 1' HUP INT TERM
# 基盤の導入前後を比較する。
protected='libc6 libc-bin libsystemd0 libudev1 systemd udev apt dpkg'
# shellcheck disable=SC2086
before=$(dpkg-query -W -f='${binary:Package} ${Version}\n' $protected)
# 限定リスト以外が forky から入らないことを、導入前後の全体の一覧で確かめる。
all_before=$(mktemp)
dpkg-query -W -f='${binary:Package} ${Version}\n' > "$all_before"
mkdir -p "$source_parts" "$preference_parts"
printf '%s\n' 'deb http://deb.debian.org/debian forky main' > "$source_file"
{
    printf '%s\n' 'Package: *' 'Pin: release n=forky' 'Pin-Priority: 100' ''
    for package do
        printf 'Package: %s\nPin: release n=forky\nPin-Priority: 990\n\n' "$package"
    done
} > "$pin_file"
apt-get update
# -t forky は依存先まで forky を候補にするので使わず、限定リストは pin 990 で forky を選ぶ。
apt-get install -y "$@"
for package do
    installed=$(dpkg-query -W -f='${Version}' "$package")
    policy=$(apt-cache policy "$package")
    # policy の版見出しと、その版の取得元を対応付ける。
    if ! printf '%s\n' "$policy" | awk -v installed="$installed" '
        $1 == "***" { version = $2; next }
        NF == 2 && $2 ~ /^[0-9]+$/ { version = $1; next }
        version == installed && /[[:space:]]forky\// { found = 1 }
        END { exit !found }
    '; then
        echo "forky version was not installed: $package ($installed)" >&2
        exit 1
    fi
done
# shellcheck disable=SC2086
after=$(dpkg-query -W -f='${binary:Package} ${Version}\n' $protected)
if [ "$before" != "$after" ]; then
    printf 'Protected package versions changed:\nbefore:\n%s\nafter:\n%s\n' "$before" "$after" >&2
    exit 1
fi
# 限定リスト以外で、新しく入ったか版が変わったパッケージを拾う。
changed=$(dpkg-query -W -f='${binary:Package} ${Version}\n' | awk -v listed="$*" '
    BEGIN {
        n = split(listed, names, " ")
        for (i = 1; i <= n; i++) keep[names[i]] = 1
    }
    NR == FNR { old[$1] = $2; next }
    NF == 2 {
        name = $1
        sub(/:.*/, "", name)
        if (!(name in keep) && old[$1] != $2) print $1, $2
    }' "$all_before" -)
spilled=
while read -r package version; do
    [ -n "$package" ] || continue
    policy=$(apt-cache policy "$package")
    # その版に forky 以外の取得元があれば、forky からの波及ではない。
    if ! printf '%s\n' "$policy" | awk -v installed="$version" '
        $1 == "***" { current = $2; next }
        NF == 2 && $2 ~ /^[0-9]+$/ { current = $1; next }
        current == installed && /:\/\// && !/[[:space:]]forky\// { found = 1 }
        END { exit !found }
    '; then
        spilled="$spilled $package=$version"
    fi
done <<CHANGED
$changed
CHANGED
if [ -n "$spilled" ]; then
    echo "Packages outside the forky list came from forky:$spilled" >&2
    exit 1
fi
