## 2026-12-15 CI 再ビルドの ISO での導入試験・toram の RAM 実測・main へのマージ

### CI の ISO

- `work/matapad-layers` の `edf4689` で build-iso を手動実行(実行 49495754703)。amd64・arm64 とも成功。
- `bootkit-linux-amd64.iso` は 5,112,446,976 バイト。sha256 は `efa0bbffb54892eabe6c8523b3003d442947fe87111d535471ac7afc0360ef8c` で、成果物の `SHA256SUMS` と一致。
- ISO の `/preseed-matapad-raid1.cfg` は `edf4689` の `examples/preseed-matapad-raid1.cfg` と一致。
- `/live` の層は `filesystem.squashfs` だけが 748,064,768 バイト(前回比 +8,192)で、ほかは前回と同じ大きさ。

### QEMU 導入試験(前回と同じ条件)

- 設定ファイルなし: 成功。ホスト名の質問で止まり、3 台の qcow2 は 196 KiB のまま。
- 設定ファイルあり: 成功。質問は 0 回で、起動から約 30 分で導入を終えて再起動した。シリアルの記録に `No file system is specified` ・ `<Go Back>` ・ `<Yes>` ・ `<Continue>` は 0 件。
- 導入後のディスク: 3 台とも p1 `2048`–`4095`(`EF02`)、p2 `4096`–`41947135`(`FD00`)、p3 `41947136`–`83884031`(`8300`、署名なし)。`sgdisk -v` は問題なし。p2 は `mdadm --examine` で `Version : 1.2` ・ `raid1` ・ `Raid Devices : 3` ・ `Array State : AAA`。md の上は ext4 で、`/etc/fstab` の `/` はその UUID。`memtester` ・ `kpartx` ・ `testdisk` ・ `lvm` ・ `/boot/memtest86+x64.bin` はない。登録パッケージは 887 で、最初の導入と名前まで一致。
- 起動: 3 台だけで起動し、`mpadmin` でログイン。`findmnt -no SOURCE,FSTYPE /` が `/dev/md0 ext4` 、`/proc/mdstat` が `md0 : active raid1` ・ `[3/3] [UUU]` 。
  - 1 回目の起動試験は、GRUB が initrd を読んだ直後にホストの QEMU が segfault して終了した(ホストの `dmesg` に `qemu-system-x86` の segfault)。同じディスクで 2 回目を起動し、45 秒でログイン画面が出た。

### toram の RAM 実測

条件: QEMU の TCG、`-smp 4`。`/live/vmlinuz` と `/live/initrd.img` を直接起動し、引数は `Live system, copy to RAM` と同じで、`quiet` を外して `console=ttyS0,115200` を加えた。起動後にシリアルで `user` としてログインし、`df -k /run/live/medium` と `/proc/meminfo` を読んだ。

- 全量のコピー: `toram` に値がないため、live-boot は `Copying whole medium to RAM` で媒体の全ファイルを `/run/live/medium` の tmpfs にコピーする。`/dev/sr0` は起動後にマウントされていない。
- RAM 8 GiB(`ff0fb3a` の ISO): tmpfs の大きさ 5,365,020 KiB、使用量 5,110,288 KiB。IceWM が起動し、`MemAvailable` は 2,574,376 kB。
- RAM 6 GiB(`ff0fb3a` の ISO): 全量をコピーして起動。`MemAvailable` は 531,300 kB。
- RAM 5.75 GiB(`ff0fb3a` の ISO): 全量をコピーして起動。`MemAvailable` は 294,632 kB。
- RAM 5.75 GiB(`edf4689` の ISO): 全量をコピーして起動。tmpfs の大きさ 5,365,032 KiB、使用量 5,110,300 KiB、`MemAvailable` は 293,840 kB。
- RAM 5.5 GiB(`ff0fb3a` の ISO): live-boot の事前の比較は通ってコピーを始めたが、起動から約 84 秒で rsync が OOM killer に強制終了された。それでも起動は続き、ログイン画面まで出た。tmpfs の使用量は 5,067,444 KiB で、全量より 42,844 KiB 少ない。
- 算出値(5.12 GiB の tmpfs)と実測値の関係: tmpfs の大きさは算出値どおりで、起動まで含めると RAM 5.75 GiB で足り、5.5 GiB では足りない。

### 文書とマージ

- `README.md` の copy to RAM の説明に、全量コピーの仕組みと実測値を追記(`eca0e2e`、数値を `edf4689` の ISO に更新した `3f42bbf`)。
- `docs/matapad.md` に、レシピが `partman-basicmethods/method_only` に答えるため質問が出ないことを追記(`29dbde5`)。
- `work/matapad-layers` を main にマージ(マージコミット `fc1aba8`、早送りではない)。main への push で走った build-iso の実行 49521828694 は amd64・arm64 とも成功。
