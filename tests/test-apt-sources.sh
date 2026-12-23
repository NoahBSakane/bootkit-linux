#!/bin/sh
# 導入先に Debian の取得元とセキュリティ更新を書く finish-install の hook と、preseed の指定を試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
hook=$HERE/config/includes.installer/usr/lib/finish-install.d/12bootkit-apt-sources
preseed=$HERE/config/includes.installer/preseed.cfg
WORK=$(mktemp -d "$HERE/test-apt-sources.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[ -x "$hook" ] || fail '実行権限がない'
# 10apt-cdrom-setup より後に動く(finish-install は名前順に動かす)。
[ "$(printf '%s\n' 12bootkit-apt-sources 10apt-cdrom-setup | LC_ALL=C sort | head -n 1)" = 10apt-cdrom-setup ] \
    || fail '10apt-cdrom-setup より前に並ぶ'
# 網の取得元が無いと失敗する apt-setup の手順を選ばず、効かない mirror/* を書かない。
grep -qx 'd-i apt-setup/services-select multiselect' "$preseed" || fail 'preseed が apt-setup の手順を止めていない'
if grep -q '^d-i mirror/' "$preseed"; then fail 'preseed に効かない mirror/* がある'; fi
target=$WORK/target
list=$target/etc/apt/sources.list
cdrom='deb cdrom:[Debian GNU/Linux trixie - Official Snapshot amd64 LIVE/INSTALL Binary 20261217-02:06]/ trixie main contrib non-free-firmware'
make_target() {
    rm -rf "$target"
    mkdir -p "$target/etc/apt" "$target/usr/lib"
    printf '%s\n' 'PRETTY_NAME="Debian GNU/Linux 13 (trixie)"' 'VERSION_CODENAME=trixie' 'ID=debian' > "$target/usr/lib/os-release"
    ln -s ../usr/lib/os-release "$target/etc/os-release"
}
run() { BOOTKIT_TARGET=$target sh "$hook" 2> "$WORK/err"; }
expect_net() {
    components=$1
    grep -qx "deb http://deb.debian.org/debian/ trixie $components" "$list" || fail "本体の行がない: $components"
    grep -qx "deb http://deb.debian.org/debian/ trixie-updates $components" "$list" || fail "更新の行がない: $components"
    grep -qx "deb http://security.debian.org/debian-security trixie-security $components" "$list" || fail "セキュリティ更新の行がない: $components"
    [ "$(grep -c '^deb ' "$list")" = 3 ] || fail '有効な行が 3 つでない'
    if LC_ALL=C grep -q '[^ -~]' "$list"; then fail 'ASCII 以外の文字を書いた'; fi
}
# ISO の行だけ: その行はコメントにして残し、同じ区分で網の行を足す。
make_target
printf '%s\n' "$cdrom" > "$list"
run || fail '終了状態が 0 でない'
grep -qxF "# $cdrom" "$list" || fail 'ISO の行がコメントで残っていない'
expect_net 'main contrib non-free-firmware'
grep -q 'trixie: main contrib non-free-firmware' "$WORK/err" || fail '書いた内容を記録しない'
# 10apt-cdrom-setup が先にコメントにした場合も、区分を読む。
make_target
printf '#%s\n' "$(printf '%s' "$cdrom" | sed 's/ contrib non-free-firmware$//')" > "$list"
run
expect_net main
[ "$(grep -c 'cdrom:' "$list")" = 1 ] || fail 'ISO の行が増えた'
# 網の行が既にあれば何もしない。
make_target
printf '%s\n' "# $cdrom" 'deb [arch=amd64] https://mirror.example/debian trixie main' > "$list"
cp "$list" "$WORK/before"
run
cmp -s "$list" "$WORK/before" || fail '網の行があるのに書き換えた'
# 一覧を書き換えられないときは、元の一覧を残して警告する。
make_target
printf '%s\n' "$cdrom" > "$list"
cp "$list" "$WORK/before"
mkdir -p "$WORK/failcat"
printf '#!/bin/sh\nexit 1\n' > "$WORK/failcat/cat"
chmod +x "$WORK/failcat/cat"
PATH="$WORK/failcat:$PATH" BOOTKIT_TARGET=$target sh "$hook" 2> "$WORK/err" || fail '書き込み失敗で終了状態が 0 でない'
cmp -s "$list" "$WORK/before" || fail '書き込みに失敗したときに元の一覧が変わった'
grep -q 'WARNING' "$WORK/err" || fail '書き込み失敗の警告がない'

# 一覧が無ければ作り、既定の区分にする。installer の umask にかかわらず誰でも読める。
make_target
(umask 077; run)
expect_net 'main contrib non-free-firmware'
[ "$(stat -c %a "$list")" = 644 ] || fail '新しい一覧の権限が 644 でない'
# 区分に不正な文字があれば既定の区分にする。
make_target
printf '%s\n' 'deb cdrom:[x]/ trixie main;rm' > "$list"
run
expect_net 'main contrib non-free-firmware'
# 版の名前が読めなければ触らず、導入は止めない。
make_target
printf '%s\n' "$cdrom" > "$list"
rm "$target/etc/os-release"
cp "$list" "$WORK/before"
run || fail '版の名前が無いと失敗した'
cmp -s "$list" "$WORK/before" || fail '版の名前が無いのに書き換えた'
grep -q 'WARNING' "$WORK/err" || fail '警告を出さない'
make_target
printf '%s\n' 'VERSION_CODENAME="tri xie"' > "$target/usr/lib/os-release"
printf '%s\n' "$cdrom" > "$list"
cp "$list" "$WORK/before"
run
cmp -s "$list" "$WORK/before" || fail '不正な版の名前で書き換えた'
echo 'PASS: apt sources hook'
