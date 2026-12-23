#!/bin/sh
# disk-guard.sh — ディスクを消す無人インストールの前に、対象のディスクが想定どおりかを確かめる。
# 1 つでも想定と違えば、何も消さずに、終了コード 1 で終わる(preseed 側で、電源を切る)。
#
# 使い方: disk-guard.sh --expect "sda:MIN_GB:MAX_GB[:MODEL],sdb:MIN_GB:MAX_GB[:MODEL],..."
#                       [--need-empty | --os-layout] [--smartctl "コマンド"] [--smart-warn-only]
#                       [--sysfs /sys] [--dev /dev]
#   MIN_GB・MAX_GB: 容量(10 進の GB)の下限と上限。数字でなければ、失敗する(例の MIN・MAX を、書き換えないと通らない)。
#   MODEL:          省略可。互換のために受け付けるが、照合しない。型番は記録に表示するだけ。
#   --need-empty:   空のディスクだけを通す(区画がなく、先頭と末尾の 1 MiB がすべて 0)。持ち主が消してよいと
#                   言っていないディスクを消さないため。
#   --os-layout:    mataPad の区画(1: BIOS boot 1 MiB、2: OS 用 20 GiB、3: 残り)を持つディスクだけを通す。
#                   OS の区画だけを入れ直すときに使い、3 番目以降の区画には触れない。
#   --smartctl:     SMART を読むコマンド(例: "chroot /run/sq /usr/sbin/smartctl")。指定すると、はっきりした異常
#                   (健康状態が FAILING、または事前故障の属性が今しきい値以下)のディスクを通さない。読めない・
#                   記録に過去の誤りがあるだけ・使えば直る保留セクターなどは、表示だけして通す。
#   --smart-warn-only: SMART の異常を表示だけして通す(OS だけの入れ直しで、データの救出を妨げないため)。
# 確かめること(すべて満たす必要がある):
#   1. 指定した全ディスクが存在する。
#   2. USB 接続でない(sysfs の実体のパスに "/usb" を含まない)。Ventoy の USB など、取り外せる媒体を消さないため。
#   3. 取り外し可能(removable)の印がない。
#   4. 容量が、下限と上限の範囲内。
#   5. 区画の名前(ラベル)に Ventoy・VTOYEFI を含むものがない(blkid がある場合)。
#   6. 指定があれば、空であること・mataPad の区画であること・SMART にはっきりした異常がないこと。
set -u
SYSFS=/sys
DEV=/dev
EXPECT=
MODE=
SMARTCTL=
SMART_WARN_ONLY=0
while [ $# -gt 0 ]; do
	case "$1" in
		--expect) EXPECT="$2"; shift 2 ;;
		--sysfs) SYSFS="$2"; shift 2 ;;
		--dev) DEV="$2"; shift 2 ;;
		--need-empty) MODE=empty; shift ;;
		--os-layout) MODE=os-layout; shift ;;
		--smartctl) SMARTCTL="$2"; shift 2 ;;
		--smart-warn-only) SMART_WARN_ONLY=1; shift ;;
		*) echo "disk-guard: unknown option: $1" >&2; exit 2 ;;
	esac
done
[ -n "$EXPECT" ] || { echo "disk-guard: --expect is required" >&2; exit 2; }

fail=0
bad() { echo "disk-guard: NG: $*" >&2; fail=1; }

# SKIP セクター目から 2048 セクター(1 MiB)を読めて、すべて 0 なら真。読めなければ偽(空とみなさない)。
zeros_at() {
	[ "$(dd if="$1" bs=512 skip="$2" count=2048 2>/dev/null | wc -c)" -eq 1048576 ] &&
		[ "$(dd if="$1" bs=512 skip="$2" count=2048 2>/dev/null | tr -d '\000' | wc -c)" -eq 0 ]
}

# 区画の名前を、ディスク名と番号から作る(sda → sda2、nvme0n1 → nvme0n1p2)。
part_name() {
	case "$1" in *[0-9]) echo "${1}p$2" ;; *) echo "$1$2" ;; esac
}

IFS_SAVE=$IFS
IFS=,
# shellcheck disable=SC2086
set -- $EXPECT
IFS=$IFS_SAVE
for entry in "$@"; do
	case "$entry" in
		*:*:*) ;;
		*) bad "bad entry: $entry"; continue ;;
	esac
	dev=${entry%%:*}
	rest=${entry#*:}
	min=${rest%%:*}
	rest=${rest#*:}
	max=${rest%%:*}
	case "$min" in *[!0-9]* | "") bad "$dev: MIN/MAX must be numbers (got '$min' '$max')"; continue ;; esac
	case "$max" in *[!0-9]* | "") bad "$dev: MIN/MAX must be numbers (got '$min' '$max')"; continue ;; esac
	blk="$SYSFS/block/$dev"
	[ -e "$blk" ] || { bad "$dev: not found"; continue; }
	real=$(readlink -f "$blk" 2>/dev/null || echo "$blk")
	case "$real" in */usb*) bad "$dev: USB-attached ($real)"; continue ;; esac
	rem=$(cat "$blk/removable" 2>/dev/null || echo 1)
	[ "$rem" = 0 ] || { bad "$dev: removable media"; continue; }
	sectors=$(cat "$blk/size" 2>/dev/null)
	case "$sectors" in ''|*[!0-9]*) bad "$dev: cannot read size"; continue ;; esac
	gb=$((sectors * 512 / 1000000000))
	if [ "$gb" -lt "$min" ] || [ "$gb" -gt "$max" ]; then bad "$dev: size ${gb}GB is outside ${min}-${max}GB"; continue; fi
	model=$(cat "$blk/device/model" 2>/dev/null | sed 's/[[:space:]]*$//')
	if command -v blkid >/dev/null 2>&1 && [ "$SYSFS" = /sys ]; then
		if blkid "$DEV/$dev"* 2>/dev/null | grep -qi -E 'LABEL="?(Ventoy|VTOYEFI)'; then bad "$dev: has a Ventoy partition"; continue; fi
	fi
	parts=0
	for p in "$blk"/"$dev"*; do
		[ -f "$p/partition" ] && parts=$((parts + 1))
	done
	case "$MODE" in
		empty)
			if [ "$parts" -gt 0 ]; then bad "$dev: has $parts partition(s); not empty (set wipe=yes to allow)"; continue; fi
			last=$((sectors - 2048))
			[ "$last" -ge 0 ] || last=0
			if ! zeros_at "$DEV/$dev" 0 || ! zeros_at "$DEV/$dev" "$last"; then
				bad "$dev: holds data in its first or last 1 MiB; not empty (set wipe=yes to allow)"; continue
			fi
			;;
		os-layout)
			p1=$(part_name "$dev" 1); p2=$(part_name "$dev" 2); p3=$(part_name "$dev" 3)
			s1=$(cat "$blk/$p1/size" 2>/dev/null || echo 0)
			s2=$(cat "$blk/$p2/size" 2>/dev/null || echo 0)
			if [ "$s1" != 2048 ] || [ "$s2" != 41943040 ] || [ ! -f "$blk/$p3/partition" ]; then
				bad "$dev: not the mataPad layout (1: 1 MiB, 2: 20 GiB, 3: data; got $s1 $s2 sectors)"; continue
			fi
			;;
	esac
	smart=
	if [ -n "$SMARTCTL" ]; then
		# shellcheck disable=SC2086
		$SMARTCTL -H -A "$DEV/$dev" > /dev/null 2>&1
		rc=$?
		# 終了コードのビット: 3 は健康状態が FAILING、4 は事前故障の属性が今しきい値以下。
		# ビット0(引数の誤り)が立つと smartctl はすぐ終わり、ほかのビットと同時に立たない。
		# よって 126 と奇数は smartctl が検査していないもの(実行できない・シグナル終了)として
		# 読めない扱いにする。偶数だけをビット列として見て、ビット 3・4 が立てば故障にする。
		# ただし 136(SIGFPE)・140(SIGUSR2)・152(SIGXCPU)など、128 以上のシグナル終了は
		# ビット7を含む故障コードと同じ値になる。シェルからは区別できないため、偶数で
		# ビット3・4が立つ場合は安全側で故障として扱う(奇数のシグナル終了は読めない扱い)。
		case "$rc" in
			126|*[13579]) smart="smart=unreadable " ;;
			*)
				if [ $((rc & 24)) -ne 0 ]; then
					if [ "$rc" -ge 128 ]; then
						reason="smartctl exit $rc (failure bits or signal)"
					else
						reason="smartctl exit $rc"
					fi
					if [ "$SMART_WARN_ONLY" = 1 ]; then
						echo "disk-guard: WARNING: $dev: SMART reports a failing disk ($reason)" >&2
						smart="smart=FAILING "
					else
						bad "$dev: SMART reports a failing disk ($reason)"; continue
					fi
				elif [ $((rc & 7)) -ne 0 ]; then
					smart="smart=unreadable "
				elif [ "$rc" -ne 0 ]; then
					smart="smart=ok(past-errors:$rc) "
				else
					smart="smart=ok "
				fi
				;;
		esac
	fi
	echo "disk-guard: OK: $dev ${gb}GB model='${model}' ${smart}$(echo "$real" | sed 's|.*/devices/||' | cut -c1-60)" >&2
done
[ "$fail" = 0 ] || { echo "disk-guard: REFUSING to continue (nothing was changed)" >&2; exit 1; }
exit 0
