# Ventoy の USB 用の一式

Ubuntu 統合 ISO の配置・起動・ventoy.json の統合は [ubuntix](https://github.com/NoahBSakane/ubuntix) に移った。そちらの文書を参照する。

## Ventoy の更新(Mac、MBR のディスク)

Ventoy の更新ツールは Windows と Linux 用で、Mac 用はない。MBR のディスクで、Ventoy 1.1.18 の `tool/VentoyWorker.sh` の更新(Update)と同じバイト操作を再現するスクリプトを `ventoy/update-ventoy-mbr.py` に置く。第 1 パーティション(ISO などのデータ)には触れない。

```sh
# 展開した配布物(ventoy-1.1.18/)を指定する。--apply が無いと、検査と退避の計画だけを表示する。
sudo python3 -I ventoy/update-ventoy-mbr.py --ventoy-dir ./ventoy-1.1.18 /dev/rdisk4
sudo python3 -I ventoy/update-ventoy-mbr.py --ventoy-dir ./ventoy-1.1.18 --backup-dir ./backup --apply /dev/rdisk4
```

- 対象は、MBR で、第 1 パーティションの開始が 2048 セクタ(1MiB)以降で、第 2 パーティションが Ventoy の形(タイプ 0xEF、65536 セクタ、ラベル VTOYEFI)で、セキュアブート版(`/EFI/BOOT/grubx64_real.efi` がある)のディスクに限る。GPT・第 1 パーティションの開始が 2048 セクタ未満のもの・セキュアブート版でないもの・第 3 以降のパーティションがあるものは拒否する。非セキュアブート版は、本物が呼ぶ `vtoycli partresize -s` を再現していないため扱わない。
- 書き込み前に、先頭 1MiB と第 2 パーティションを `--backup-dir` へ退避し、書き込み後に全領域を読み戻して照合する。書き込みは 512 バイト境界に揃えてある(`/dev/rdisk` は端数の書き込みができない)。
- Mac のデバイスへの書き込みは root が要る。先に `diskutil unmountDisk diskN` でマウントを外す。
- 検証(2026-10-26): Alpine Linux 上の本物の `Ventoy2Disk.sh -I` で作った 2GiB の仮ディスクに、起動コード・コア領域を壊した状態を作り、本物の `-u` とこのスクリプトを同じ入力で実行して比較した。active フラグの入れ替えがある場合とない場合の両方で、先頭 1MiB と第 2 パーティションの先頭 64,883 セクタが完全に一致した。第 2 パーティションの末尾は、Alpine の busybox `dd` が書き漏らして本物の方が欠けた(約 647 セクタ)。Alpine などの busybox 環境では本物の更新スクリプトを使わない。
- 実機での実行(2026-10-26): MBR・第 2 パーティション 32MiB・セキュアブート版の 1TB の USB(第 1 パーティションにデータ約 870GB)で、`update-ventoy-mac.sh` と同じ手順(検査 → 退避 → 書き込み → 読み戻し照合)を実行し、読み戻し照合が成功した。更新後の USB の第 1 パーティションのファイルは無傷だった。更新後の Ventoy を QEMU(UEFI)の仮ディスクで起動し、1.1.18 のメニュー表示を確認した。
- Mac から呼ぶ入口: `bash ventoy/update-ventoy-mac.sh <ボリューム名> <展開した ventoy-X.Y.Z のフォルダ>`(`sudo` のパスワードが要る)。
- Apple 仮想化(UTM の Apple バックエンド)の VM に USB の NVMe ケース(SuperSpeed Plus)を渡すと、`can't set config #1, error -32` で認識できなかった。VM 経由の更新はできない。

## 検査

```sh
make test
```

通信不要の全テストには、空白を含むパスの試験を含む。実媒体の更新や ISO の実起動は実行しない。

## ISO の入れ替え(Mac、`usb-update/`)

`usb-update/usb-update.sh` は、USB の `ISO/installer/` の Windows 統合 ISO と `ISO/live/` の bootkit の ISO を入れ替えるスクリプト(macOS の bash 3.2)。既定は dry-run、`--check` は前提確認、`--run` で実行する。コピー先で SHA-256 を照合してから旧 ISO を消す。試験は `python3 -I ventoy/usb-update/test-usb-update.py`(`USB_ROOT` を偽のフォルダに差し替える)。

2026-10-28 の一回分の版で、ボリューム名(既定 `USB_ROOT=/Volumes/BELZAPS-S1T`。現在は `BELZAS1T`)、Windows ISO の置き場、GitHub Actions の run ID(40310786115)と 6 つの artifact の名前、ログの出力先が固定されている。再利用するときは、これらを現状に合わせてから `--check` で確かめる。試験は、ログの出力先の行の文字列を置き換えて動かすので、同じ行を書き換えたときは試験側も合わせる。
