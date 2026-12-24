#!/bin/sh
# DHCP の無い直結でも有線の口に住所を持たせ、IPv6 の完了を遅らせない NetworkManager 設定を試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
conf=$HERE/config/direct-link/etc/NetworkManager/conf.d/bootkit-direct-link.conf
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[ -f "$conf" ] || fail '直結用の設定がない'
# 有線の口すべてに効く。
grep -qx 'match-device=type:ethernet' "$conf" || fail '有線の口への指定がない'
# DHCP が無くても IPv4 リンクローカルを使い、DHCP は待ち続ける。
grep -qx 'ipv4.link-local=4' "$conf" || fail 'IPv4 リンクローカル(fallback)の指定がない'
grep -qx 'ipv4.dhcp-timeout=2147483647' "$conf" || fail 'DHCP の期限なし指定がない'
# 片方のアドレス族が時間切れでも接続全体を完了させ、RA の待ちを短く保つ。
grep -qx 'ipv4.may-fail=true' "$conf" || fail 'IPv4 の may-fail 指定がない'
grep -qx 'ipv6.may-fail=true' "$conf" || fail 'IPv6 の may-fail 指定がない'
grep -qx 'ipv6.ra-timeout=3' "$conf" || fail 'IPv6 の RA 待ちの短縮指定がない'
echo 'ALL PASS: 直結設定の住所・完了条件'
