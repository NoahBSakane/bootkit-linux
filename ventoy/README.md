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

`usb-update/usb-update.sh` は、USBの `ISO/live/` のbootkitのISOを、`bootkit-linux-iso-amd64` と `bootkit-linux-iso-arm64` の2つの成果物で入れ替えるスクリプト(macOSの `bash 3.2` で動く)。`WINDOWS_SOURCE_DIR` を指定したときだけ、WindowsのISOも入れ替える。既定はdry-run、`--check` は前提確認、`--run` で実行する。

- `USB_ROOT` は必須で、USBのマウントポイントを指定する。末尾の `/` は取り除いて扱う。`--run` ではマウントポイントで外付けのディスクであることを確かめる。`--check` とdry-runでは、マウントポイントでないフォルダも偽のUSBとして読み取りだけで扱う。
- `WINDOWS_SOURCE_DIR` を指定すると、そのフォルダの `SHA256SUMS` に書かれた `.iso` を `ISO/installer/` へコピーし、その値で照合する。指定しなければWindowsの工程を飛ばす。`SHA256SUMS` のISOの名前も、ファイル名だけ(`/` を含まない、`.iso` で終わる)を受け付け、`.` で始まる名前・`.partial-` を含む名前・先頭が `-` の名前・非ASCII文字を含む名前・`~` を含む名前と、大文字小文字を区別しない重複は拒否する。行末がCRの行は拒否し、黙って取り除かない。拡張子が大文字小文字を問わず `.iso` で終わる名前のうち、小文字の `.iso` でないもの(`.ISO` など)は拒否する。`.iso` で終わらない名前の行は、飛ばした名前を `SKIP:` として表示して飛ばし、残りのISOで進める。末尾に空白・タブ・ピリオドが付いた名前で `.iso` で終わるように見える行と、名前が空の行は拒否する。`WINDOWS_REMOVE` を指定しているときは、`SKIP:` が1件でもあれば拒否する。
- `WINDOWS_REMOVE` は、空白区切りのファイル名で指定した古いWindowsのISOを、Windowsのコピーと照合がすべて通った後に `ISO/installer/` から消す。ファイル名だけ(`/` を含まない、`.iso` で終わる)を受け付け、改行・タブ・復帰コード・非ASCII文字を含む名前・`.` で始まる名前・`.partial-` を含む名前・先頭が `-` の名前・`~` を含む名前と、`SHA256SUMS` からコピーするISOと同じ名前(大文字小文字を区別しない)は拒否する。`WINDOWS_SOURCE_DIR` が無いときに `WINDOWS_REMOVE` だけを指定すると、前提確認で拒否する。空白だけの値は未指定として扱う。
- `USB_UPDATE_MOUNT_CMD` などの `USB_UPDATE_*_CMD` 型の差し替え口は試験専用で、本番では設定しない。本番の命令は、macOSの絶対パス(`/sbin/mount`・`/usr/sbin/diskutil`・`/bin/df`・`/bin/cp`・`/bin/mv`・`/bin/sync`・`/usr/bin/tee` など)で固定する。`gh` だけはmacOS標準の命令ではないため、既定では `PATH` から探す。
- `BOOTKIT_RUN_ID` を指定しなければ、`NoahBSakane/bootkit-linux` の `build-iso.yml` のmainでの最新の成功したrunを `gh api` で求めてIDを表示する。認証に使うアカウントは `GH_ACCOUNT`(既定 `NoahBSakane`)で変えられる。
- ログの既定の出力先は `$HOME/Library/Logs/bootkit-usb-update/usb-update-<日時>.log` で、`USB_UPDATE_LOG` で変えられる。ログを作るのは `--run` のときだけで、`--run` の標準出力と標準エラーは画面とログの両方へ出す。dry-runと `--check` は出力先を表示するだけでログを作らない。出力先は絶対パスで `.`・`..` の成分を含まず(相対パスや `.`・`..` を含む指定は `--check` とdry-runでも失敗する)、シンボリックリンクでもディレクトリでもなく、USBの中でも `WINDOWS_SOURCE_DIR` の実体の中でもなく、リンク数が2以上でなく、既存のファイルなら名前が `.log` で終わるものだけを `--run` では受け付ける。`--run` はUSBを変更する前にログを開けることを確かめ、開けなければUSBを変えずに失敗する。実行中にログへ書けなくなっても失敗して終了し、成功は返さない。
- 最初に `ISO/installer/` と `ISO/live/` の古い部分ファイル(`.*.partial-*` と `.partial-*`)を消す。コピーは一時ファイルに書いてSHA-256を照合してから置き換え、各工程のコピーと照合が通るまで、その工程の旧ISOを消さない。`ISO/live/` の古い `bootkit-linux-*.iso` は、新しい2つの照合が通った後に新しい名前と違うものだけを消す。

```sh
USB_ROOT=/Volumes/USB_NAME ventoy/usb-update/usb-update.sh --check
WINDOWS_SOURCE_DIR=/path/to/windows WINDOWS_REMOVE="old1.iso old2.iso" USB_ROOT=/Volumes/USB_NAME ventoy/usb-update/usb-update.sh --run
```

試験は `tests/test-usb-update.sh` から実行する(`python3 -I ventoy/usb-update/test-usb-update.py` を呼ぶ)。実際のUSBやネットワークには触れない。
