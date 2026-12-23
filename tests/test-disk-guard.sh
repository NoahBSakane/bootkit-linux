#!/bin/bash
# disk-guard.sh の試験。偽の sysfs と偽のディスクを作り、通る場合と、通らない場合(USB・取り外し可能・容量・存在・数字でない指定・
# 空でない・mataPad の区画でない・SMART の異常)を確かめる。型番は照合しない。
set -u
ulimit -c 0 2>/dev/null || :
HERE="$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)" || exit 1
GUARD="${GUARD:-$HERE/config/includes.binary/disk-guard.sh}"
case "$GUARD" in
    /*) ;;
    *)
        dir=$(CDPATH='' cd -- "$(dirname "$GUARD")" && pwd) || exit 1
        GUARD="$dir/$(basename "$GUARD")"
        ;;
esac
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T" || exit 1
pass=0; failn=0
mk() { # name path sectors removable model
  mkdir -p "$T/devices/$2/block/$1/device"
  echo "$3" > "$T/devices/$2/block/$1/size"; echo "$4" > "$T/devices/$2/block/$1/removable"; echo "$5" > "$T/devices/$2/block/$1/device/model"
  mkdir -p "$T/block"; ln -s "../devices/$2/block/$1" "$T/block/$1"
}
mk sda pci0/ata1 468862128 0 "SanDisk SDSSDHII240G"      # 240GB の SSD(SATA)
mk sdb pci0/ata2 1953525168 0 "ST1000LM014-1EJ164"       # 1TB の HDD
mk sdc pci0/usb2/1-1 1953525168 0 "SHARGE DISK"           # 1TB の USB(取り外せない扱い)
mk sdd pci0/ata3 1953525168 1 "REMOVABLE HDD"             # 取り外し可能の印つき
mk sde pci0/ata4 4194304 0 "TOSHIBA MQ01ABD100"             # 2 GiB の空のディスク(偽物は小さくする)
mk sdf pci0/ata5 4194304 0 "TOSHIBA MQ01ABD100"             # 2 GiB の、末尾に GPT の控えがあるディスク
mk sdg pci0/ata6 4194304 0 "TOSHIBA MQ01ABD100"             # 2 GiB の、区画があるディスク
mk sdk pci0/ata7 468862128 0 "STUB 126"                     # smartctl を実行できない
mk sdl pci0/ata8 468862128 0 "STUB 127"                     # smartctl を実行できない
mk sdm pci0/ata9 468862128 0 "STUB SIGNAL"                  # smartctl がシグナルで終了
mk sdn pci0/ata10 468862128 0 "STUB BIT7 FAILING"           # ビット7 と故障ビット
mk sdo pci0/ata11 468862128 0 "STUB BIT7 BIT2 FAILING"      # ビット7・ビット2・故障ビット
mk sdp pci0/ata12 468862128 0 "STUB BIT7 BIT4 FAILING"      # ビット7・ビット4・故障ビット
mk sdq pci0/ata13 468862128 0 "STUB SIGFPE"                 # SIGFPE で終了
mk sdr pci0/ata14 468862128 0 "STUB SIGXCPU"                # SIGXCPU で終了
mk sdt pci0/ata15 0 0 "EMPTY SIZE"                         # サイズが読めない
: > "$T/block/sdt/size"
mk sdu pci0/ata16 0 0 "MISSING SIZE"                       # サイズがない
rm "$T/block/sdu/size"
mkdir -p "$T/dev" "$T/block/sdg/sdg1" && touch "$T/block/sdg/sdg1/partition"
for d in sde sdf sdg; do truncate -s 2G "$T/dev/$d"; done
printf 'EFI PART' | dd of="$T/dev/sdf" bs=512 seek=4194303 conv=notrunc 2>/dev/null
# mataPad の区画(1: 1 MiB、2: 20 GiB、3: 残り)を持つ偽のディスク。
mklayout() { # name s1 s2 [p3]
  mk "$1" "pci0/ata-$1" 468862128 0 "HDD $1"
  for i in 1 2 3; do
    eval "sz=\${$((i+1)):-}"
    [ -n "$sz" ] || continue
    mkdir -p "$T/block/$1/$1$i"; touch "$T/block/$1/$1$i/partition"; echo "$sz" > "$T/block/$1/$1$i/size"
  done
}
mklayout sdh 2048 41943040 400000000
mklayout sdi 2048 41943040
mklayout sdj 4096 41943040 400000000
# smartctl の代わり。ディスクの名前に応じて終了コードを返す。--smartctl はコマンドの文字列を単語に分けて使うので、
# 置き場所のパスに空白があってもよいよう、PATH から名前で呼ぶ。
mkdir -p "$T/bin"
PATH=$T/bin:$PATH
export PATH
cat > "$T/bin/bootkit-test-smartctl" <<'STUB'
#!/bin/sh
for a; do d=$a; done
case "$d" in
  */sda) exit 0 ;;        # 正常
  */sdb) exit 192 ;;      # 過去の誤りの記録だけ(使えば直る保留セクターなど)
  */sde) exit 2 ;;        # 読めない(USB の橋渡しや仮想ディスク)
  */sdh) exit 8 ;;        # 健康状態が FAILING
  */sdi) exit 16 ;;       # 事前故障の属性が今しきい値以下
  */sdk) exit 126 ;;
  */sdl) exit 127 ;;
  */sdm) kill -TERM $$ ;;
  */sdn) exit 136 ;;
  */sdo) exit 140 ;;
  */sdp) exit 152 ;;
  */sdq) kill -8 $$ ;;
  */sdr) kill -24 $$ ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$T/bin/bootkit-test-smartctl"
run() { exp=$1; shift; sh "$GUARD" --sysfs "$T" --dev "$T/dev" --expect "$exp" "$@" >/dev/null 2>&1; }
expect() { # label want(0|1) expect [options...]
  label=$1; want=$2; shift 2
  run "$@"; got=$?
  if [ "$got" = "$want" ]; then
    pass=$((pass+1)); echo "ok   $label"
  else
    failn=$((failn+1)); echo "FAIL $label (exit $got, want $want)"
  fi
}
expect "SATA の 2 台が範囲内で通る" 0 "sda:230:250:sandisk,sdb:900:1100"
expect "USB 接続のディスクは通らない" 1 "sda:230:250,sdc:900:1100"
expect "取り外し可能の印があれば通らない" 1 "sdd:900:1100"
expect "容量が下限未満なら通らない" 1 "sda:300:400"
expect "容量が上限を超えれば通らない" 1 "sdb:100:500"
expect "型番は照合しない(違う型番でも通る)" 0 "sda:230:250:Hitachi"
expect "型番にコロンがあっても通る" 0 "sda:230:250:Model:Revision"
expect "型番を書かなくても通る" 0 "sde:1:3"
expect "存在しないディスクは通らない" 1 "sda:230:250,sdz:100:200"
expect "例の MIN・MAX のままでは通らない" 1 "sda:MIN:MAX"
expect "MIN が空なら通らない" 1 "sda::500"
expect "MAX が空なら通らない" 1 "sda:100:"
expect "サイズが読めなければ通らない" 1 "sdt:0:100"
expect "サイズがなければ通らない" 1 "sdu:0:100"
expect "1 台でも悪ければ、全体が通らない" 1 "sda:230:250,sdb:900:1100,sdc:900:1100"
expect "空のディスクは、空の条件で通る" 0 "sde:1:3" --need-empty
expect "末尾にデータがあれば、空の条件で通らない" 1 "sdf:1:3" --need-empty
expect "区画があれば、空の条件で通らない" 1 "sdg:1:3" --need-empty
expect "読めないディスクは空とみなさない" 1 "sda:230:250" --need-empty
expect "消してよい場合(空の条件なし)は、データがあっても通る" 0 "sdf:1:3,sdg:1:3"
expect "mataPad の区画なら、入れ直しの条件で通る" 0 "sdh:230:250" --os-layout
expect "3 番目の区画がなければ、入れ直しの条件で通らない" 1 "sdi:230:250" --os-layout
expect "BIOS boot の大きさが違えば、入れ直しの条件で通らない" 1 "sdj:230:250" --os-layout
expect "空のディスクは、入れ直しの条件で通らない" 1 "sde:1:3" --os-layout
expect "SMART が正常・過去の記録だけ・読めないなら通る" 0 "sda:230:250,sdb:900:1100,sde:1:3" --smartctl bootkit-test-smartctl
expect "SMART が FAILING なら通らない" 1 "sdh:230:250" --smartctl bootkit-test-smartctl
expect "事前故障の属性がしきい値以下なら通らない" 1 "sdi:230:250" --smartctl bootkit-test-smartctl
expect "入れ直しでは SMART の異常を表示だけして通す" 0 "sdh:230:250" --os-layout --smartctl bootkit-test-smartctl --smart-warn-only
expect "SMART のコマンドを実行できなければ(126)通る" 0 "sdk:230:250" --smartctl bootkit-test-smartctl
expect "SMART のコマンドを実行できなければ(127)通る" 0 "sdl:230:250" --smartctl bootkit-test-smartctl
expect "SMART がシグナルで終了したら通る" 0 "sdm:230:250" --smartctl bootkit-test-smartctl
expect "SMART のビット7と故障ビットが重なれば通さない" 1 "sdn:230:250" --smartctl bootkit-test-smartctl
expect "SMART のビット7・ビット2と故障ビットが重なれば通さない" 1 "sdo:230:250" --smartctl bootkit-test-smartctl
expect "SMART のビット7・ビット4と故障ビットが重なれば通さない" 1 "sdp:230:250" --smartctl bootkit-test-smartctl
expect "SMART が SIGFPE で終了したら通さない" 1 "sdq:230:250" --smartctl bootkit-test-smartctl
expect "SMART が SIGXCPU で終了したら通さない" 1 "sdr:230:250" --smartctl bootkit-test-smartctl
out=$(sh "$GUARD" --sysfs "$T" --dev "$T/dev" --expect "sde:1:3" 2>&1)
case "$out" in
  *"model='TOSHIBA MQ01ABD100'"*) pass=$((pass+1)); echo "ok   型番を表示する" ;;
  *) failn=$((failn+1)); echo "FAIL 型番を表示しない: $out" ;;
esac
out=$(sh "$GUARD" --sysfs "$T" --dev "$T/dev" --expect "sdm:230:250" --smartctl bootkit-test-smartctl 2>&1)
case "$out" in
  *"smart=unreadable"*) pass=$((pass+1)); echo "ok   シグナル終了を読めないと表示する" ;;
  *) failn=$((failn+1)); echo "FAIL シグナル終了を読めないと表示しない: $out" ;;
esac
if [ "$failn" = 0 ]; then
  echo "ALL PASS ($pass)"; exit 0
else
  echo "FAILED ($failn)"; exit 1
fi
