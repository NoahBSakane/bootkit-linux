#!/bin/sh
# DHCP の無い直結でも有線の口に住所を持たせ、起動待ちを短くする設定を試す。
set -eu
HERE=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
conf=$HERE/config/direct-link/etc/NetworkManager/conf.d/bootkit-direct-link.conf
dropin=$HERE/config/direct-link/etc/systemd/system/NetworkManager-wait-online.service.d/timeout.conf
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
[ -f "$conf" ] || fail '直結用の設定がない'
# 有線の口すべてに効く。
grep -qx 'match-device=type:ethernet' "$conf" || fail '有線の口への指定がない'
# DHCP が無くても IPv4 リンクローカルを使い、DHCP は待ち続ける。
grep -qx 'ipv4.link-local=4' "$conf" || fail 'IPv4 リンクローカル(fallback)の指定がない'
grep -qx 'ipv4.dhcp-timeout=2147483647' "$conf" || fail 'DHCP の期限なし指定がない'
# 直結用の設定と同じ条件で置かれ、wait-online の待ちを 10 秒にする。
[ -f "$dropin" ] || fail 'wait-online の待ちを短くする設定がない'
grep -qx '\[Service\]' "$dropin" || fail 'wait-online の [Service] の見出しがない'
grep -qx 'Environment=NM_ONLINE_TIMEOUT=10' "$dropin" || fail 'wait-online の待ちの指定がない'
echo 'ALL PASS: 直結設定の住所・起動待ち'
