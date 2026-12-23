#!/bin/sh
# 書式を揃える set-locale と、それを呼ぶ d-i・Calamares・Live の手順を試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
script=$HERE/config/includes.installer/usr/lib/bootkit/set-locale
hook=$HERE/config/includes.installer/usr/lib/finish-install.d/14bootkit-locale
WORK=$(mktemp -d "$HERE/test-locale.XXXXXX")
trap 'rm -rf "$WORK"' 0
trap 'exit 1' HUP INT TERM
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[ -x "$script" ] || fail 'set-locale に実行権限がない'
[ -x "$hook" ] || fail '14bootkit-locale に実行権限がない'
grep -qx 'if ! /usr/lib/bootkit/set-locale /target; then' "$hook" || fail 'd-i が導入先に set-locale を流さない'
# 13bootkit-live-parts が /usr/lib/bootkit を導入先から消しても、d-i は installer 側の写しを使う。
[ "$(printf '%s\n' 14bootkit-locale 13bootkit-live-parts | LC_ALL=C sort | head -n 1)" = 13bootkit-live-parts ] ||
    fail '並び順が想定と違う'

# chroot の代わりに、呼ばれた引数を記録する。
mkdir -p "$WORK/bin"
cat > "$WORK/bin/chroot" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$CHROOT_LOG"
EOF
chmod +x "$WORK/bin/chroot"
export CHROOT_LOG="$WORK/chroot.log"
root=$WORK/root
make_root() {
    rm -rf "$root" "$CHROOT_LOG"
    mkdir -p "$root/etc/default"
    printf 'LANG=C.UTF-8\n' > "$root/etc/locale.conf"
    ln -s ../locale.conf "$root/etc/default/locale"
    printf '%s\n' '# en_GB.UTF-8 UTF-8' '# en_DK.UTF-8 UTF-8' '# ja_JP.UTF-8 UTF-8' '# en_US.UTF-8 UTF-8' > "$root/etc/locale.gen"
}
run() { PATH="$WORK/bin:$PATH" sh "$script" "$root"; }
value() { sed -n "s/^$1=//p" "$root/etc/locale.conf"; }
expect() {
    [ "$(value "$1")" = "$2" ] || fail "$1 が $2 でない: $(value "$1")"
}
expect_formats() {
    expect LC_COLLATE C.UTF-8
    [ "$(readlink "$root/etc/default/locale")" = ../locale.conf ] || fail '/etc/default/locale が locale.conf へのリンクでない'
    expect LC_TIME en_DK.UTF-8
    expect LC_NUMERIC C.UTF-8
    expect LC_PAPER en_GB.UTF-8
    expect LC_MEASUREMENT en_GB.UTF-8
    if [ "$(wc -l < "$CHROOT_LOG")" -ne 1 ] || ! grep -qx "$root /usr/sbin/locale-gen --keep-existing" "$CHROOT_LOG"; then
        fail 'locale-gen を一度だけ流していない'
    fi
    grep -qx 'en_GB.UTF-8 UTF-8' "$root/etc/locale.gen" || fail 'en_GB を生成しない'
    grep -qx 'en_DK.UTF-8 UTF-8' "$root/etc/locale.gen" || fail 'en_DK を生成しない'
}

# Live: 英語(米)は英語(英)になる。
make_root
printf 'LANG=en_US.UTF-8\n' > "$root/etc/default/locale"
[ -L "$root/etc/default/locale" ] || fail '前提が違う'
run
expect LANG en_GB.UTF-8
expect_formats
if grep -qx 'en_US.UTF-8 UTF-8' "$root/etc/locale.gen"; then fail '使わない en_US を生成する'; fi
# 二度流しても同じ。
cp "$root/etc/locale.conf" "$WORK/first"
cp "$root/etc/locale.gen" "$WORK/first.gen"
rm -f "$CHROOT_LOG"
run
cmp "$WORK/first" "$root/etc/locale.conf" || fail '二度目で内容が変わる'
cmp "$WORK/first.gen" "$root/etc/locale.gen" || fail '二度目で locale.gen が変わる'

# d-i: 基本層の locale.conf(C.UTF-8)が写り、/etc/default/locale は写らない。
# C.UTF-8 は英語(英)になる。
make_root
rm "$root/etc/default/locale"
run
expect LANG en_GB.UTF-8
expect LC_COLLATE C.UTF-8
expect_formats

# ファイルが無いときも同じ扱い。
make_root
rm "$root/etc/default/locale" "$root/etc/locale.conf"
run
expect LANG en_GB.UTF-8
expect LC_COLLATE C.UTF-8
expect_formats

# Calamares: 英語以外の言語は残す。決める書式は上書きし、決めない書式(通貨など)の行は消して言語に従わせる。
# 導入器がリンクでない /etc/default/locale を書いた場合も、その内容を引き継ぐ。
make_root
rm "$root/etc/default/locale"
printf '%s\n' 'LANG=ja_JP.UTF-8' 'LC_MONETARY=ja_JP.UTF-8' 'LC_TIME=ja_JP.UTF-8' 'LC_NUMERIC=ja_JP.UTF-8' 'LANGUAGE=ja' > "$root/etc/default/locale"
run
expect LANG ja_JP.UTF-8
expect LANGUAGE ja
if grep -q '^LC_MONETARY=' "$root/etc/locale.conf"; then fail '決めない書式の行が残る'; fi
expect_formats
grep -qx 'ja_JP.UTF-8 UTF-8' "$root/etc/locale.gen" || fail '選んだ言語を生成しない'
[ "$(grep -c '^LC_TIME=' "$root/etc/locale.conf")" -eq 1 ] || fail 'LC_TIME が重なる'

# Calamares は時刻帯の地域から書式を書く。位置が分からず Asia/Yakutsk になったときの ru_RU は残さない。
make_root
rm "$root/etc/default/locale"
printf '%s\n' 'LC_ADDRESS=ru_RU.UTF-8' 'LC_IDENTIFICATION=ru_RU.UTF-8' 'LC_MONETARY=ru_RU.UTF-8' \
    'LC_NAME=ru_RU.UTF-8' 'LC_TELEPHONE=ru_RU.UTF-8' 'LANG=en_US.UTF-8' 'LC_TIME=ru_RU.UTF-8' > "$root/etc/default/locale"
run
expect LANG en_GB.UTF-8
expect_formats
if grep -q 'ru_RU' "$root/etc/locale.conf"; then fail '時刻帯の地域の書式(ru_RU)が残る'; fi

# Calamares は表示言語(en_US)と地域の書式(ru_RU)を生成対象に足す。使わない物は注記にし、作り直して消す。
make_root
printf '%s\n' 'en_GB.UTF-8 UTF-8' 'en_US.UTF-8 UTF-8' 'ru_RU.UTF-8 UTF-8' '# ja_JP.UTF-8 UTF-8' 'en_DK.UTF-8 UTF-8' > "$root/etc/locale.gen"
printf '%s\n' 'LANG=en_US.UTF-8' 'LC_MONETARY=ru_RU.UTF-8' > "$root/etc/locale.conf"
run
expect LANG en_GB.UTF-8
if grep -q '^en_US\|^ru_RU' "$root/etc/locale.gen"; then fail '使わない言語を生成対象に残す'; fi
grep -qx '# en_US.UTF-8 UTF-8' "$root/etc/locale.gen" || fail 'en_US を注記にしない'
grep -qx 'en_GB.UTF-8 UTF-8' "$root/etc/locale.gen" || fail 'en_GB を外した'
grep -qx 'en_DK.UTF-8 UTF-8' "$root/etc/locale.gen" || fail 'en_DK を外した'
grep -qx "$root /usr/sbin/locale-gen" "$CHROOT_LOG" || fail '外した言語を消すように作り直さない'
# 二度目は外す物がないので、生成済みの分を残したまま流す。
rm -f "$CHROOT_LOG"
run
grep -qx "$root /usr/sbin/locale-gen --keep-existing" "$CHROOT_LOG" || fail '二度目に作り直す'
# 英語以外を選んだときは、その言語を残す。
make_root
printf '%s\n' 'ja_JP.UTF-8 UTF-8' 'ru_RU.UTF-8 UTF-8' > "$root/etc/locale.gen"
printf '%s\n' 'LANG=ja_JP.UTF-8' > "$root/etc/locale.conf"
run
grep -qx 'ja_JP.UTF-8 UTF-8' "$root/etc/locale.gen" || fail '選んだ言語を外した'
grep -qx '# ru_RU.UTF-8 UTF-8' "$root/etc/locale.gen" || fail 'ru_RU を注記にしない'

# @ の付く名前は、文字コードをドットから @ の前まで取り、locale.gen の名前からは文字コードを除く。
make_root
printf '%s\n' 'LANG=sr_RS.UTF-8@latin' > "$root/etc/locale.conf"
run
expect LANG sr_RS.UTF-8@latin
grep -qx 'sr_RS@latin UTF-8' "$root/etc/locale.gen" || fail 'sr_RS.UTF-8@latin を sr_RS@latin UTF-8 にしない'
if grep -q 'sr_RS\.UTF-8@latin' "$root/etc/locale.gen"; then fail '@ の付く名前をそのまま書く'; fi
# 既に注記で入っていれば、それを使う。
make_root
printf '%s\n' 'LANG=sr_RS.UTF-8@latin' > "$root/etc/locale.conf"
printf '%s\n' 'en_GB.UTF-8 UTF-8' 'en_DK.UTF-8 UTF-8' '# sr_RS@latin UTF-8' > "$root/etc/locale.gen"
run
grep -qx 'sr_RS@latin UTF-8' "$root/etc/locale.gen" || fail '注記の sr_RS@latin を生かさない'

# ドットの無い名前は文字コードが分からないので、不正な行を足さない。既にある行は生かす。
make_root
printf '%s\n' 'LANG=de_DE@euro' > "$root/etc/locale.conf"
printf '%s\n' 'en_GB.UTF-8 UTF-8' 'en_DK.UTF-8 UTF-8' '# de_DE@euro ISO-8859-15' > "$root/etc/locale.gen"
run
grep -qx 'de_DE@euro ISO-8859-15' "$root/etc/locale.gen" || fail '既にある de_DE@euro の行を生かさない'
if grep -qx 'de_DE@euro de_DE@euro' "$root/etc/locale.gen"; then fail '文字コードの分からない名前で行を足す'; fi
make_root
printf '%s\n' 'LANG=ja_JP' > "$root/etc/locale.conf"
printf '%s\n' 'en_GB.UTF-8 UTF-8' 'en_DK.UTF-8 UTF-8' '# ja_JP.EUC-JP EUC-JP' > "$root/etc/locale.gen"
run
grep -qx 'ja_JP.EUC-JP EUC-JP' "$root/etc/locale.gen" || fail '既にある ja_JP の行を生かさない'
if grep -q '^ja_JP ' "$root/etc/locale.gen"; then fail '文字コードの分からない名前で行を足す'; fi
make_root
printf '%s\n' 'LANG=ja_JP' > "$root/etc/locale.conf"
printf '%s\n' 'en_GB.UTF-8 UTF-8' 'en_DK.UTF-8 UTF-8' > "$root/etc/locale.gen"
run
if grep -q '^ja_JP' "$root/etc/locale.gen"; then fail '文字コードの分からない名前で行を足す'; fi

# 並べ替えは、前の指定によらず文字コード順にする。
make_root
printf '%s\n' 'LANG=en_IE.UTF-8' 'LC_COLLATE=de_DE.UTF-8' > "$root/etc/default/locale"
run
expect LANG en_GB.UTF-8
expect_formats
if grep -qx 'de_DE.UTF-8 UTF-8' "$root/etc/locale.gen"; then fail '使わない並べ替えの言語を生成する'; fi

# 置き換えに失敗しても、元の locale.conf を残す。
make_root
printf '%s\n' 'LANG=ja_JP.UTF-8' > "$root/etc/locale.conf"
cp "$root/etc/locale.conf" "$WORK/conf.before"
mkdir -p "$WORK/failmv"
printf '#!/bin/sh\nexit 1\n' > "$WORK/failmv/mv"
chmod +x "$WORK/failmv/mv"
if PATH="$WORK/failmv:$PATH" sh "$script" "$root" >/dev/null 2>&1; then
    fail 'locale.conf を置き換えられないのに成功した'
fi
cmp "$WORK/conf.before" "$root/etc/locale.conf" || fail '置き換えに失敗したときに locale.conf を失った'

# Live は live-config の後に set-locale を流し、起動引数の既定は en_GB にする。
grep -q 'locales=en_GB.UTF-8 ' "$HERE/auto/config" || fail 'Live の既定の言語が en_GB でない'
grep -q 'cp config/includes.installer/usr/lib/bootkit/set-locale config/includes.chroot/usr/lib/bootkit/set-locale' "$HERE/auto/config" ||
    fail '基本層に set-locale を入れていない'
grep -qx 'if /usr/lib/bootkit/set-locale / > /dev/null 2>&1; then' "$HERE/auto/config" ||
    fail 'live-config の部品が set-locale を流さない'
grep -q 'config/includes.chroot/usr/lib/live/config/0055-bootkit-locale' "$HERE/auto/config" ||
    fail 'live-config の部品を locales(0050)の後に置いていない'
grep -qx 'locale-gen --keep-existing' "$HERE/auto/config" || fail 'ビルド時に言語を生成しない'
grep -q 'usr/lib/bootkit/set-locale' "$HERE/config/includes.installer/usr/lib/bootkit/remove-live-parts" ||
    fail '導入先から set-locale を消さない'
echo 'ALL PASS: set-locale formats, collation, idempotence and callers'
