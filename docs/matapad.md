# mataPad (RAID 1) の導入

amd64 と arm64 の統合 ISO で、`Start installer` → `mataPad (RAID 1)` を選ぶ。BIOS 起動では、下記の USB 設定で区画と一般ユーザーを指定できる。設定ファイルを読み込めなかった場合は、インストーラーの質問に答える。UEFI 起動時は対話導入で EFI システムパーティションを指定する。

## BIOS での無人導入

インストーラーが読み取れる USB の FAT パーティション直下に `bootkit-matapad.conf` を置く。インストーラーは USB の FAT パーティションを読み取り専用で開き、この名前のファイルを探す。ファイルは改行区切りの3行で、下記のプレースホルダーを置き換える。

```text
username=<導入先で使うログインID>
password_hash=<yescrypt または SHA-512 crypt のパスワードハッシュ>
disks=<デバイス名>:<最小GB>:<最大GB>:<型番>,<デバイス名>:<最小GB>:<最大GB>:<型番>,<デバイス名>:<最小GB>:<最大GB>:<型番>
```

- ログイン ID は英小文字で始まる32文字以内の英小文字・数字・アンダースコア・ハイフン。Live の `user`・`live` と `root` は指定できない。
- パスワードハッシュは `$y$` または `$6$` で始まる crypt 形式の値をそのまま記入する。アカウント・ハッシュ・実機のディスク情報は USB 上で管理する。
- デバイス名は `/dev/` を省いた Linux のディスク名。容量の上下限は整数の十進 GB、型番は大文字・小文字を区別しない部分一致で指定する。3台すべてに型番を指定する。

**無人導入では指定した3台の内容を消去する。** 区画の自動設定に入る前に `disk-guard.sh` で全台を照合し、照合に通らなければ電源を切る。各ディスクを GPT にして、1 MiB の BIOS boot、20 GiB の OS 用 RAID メンバー、残り全体の未フォーマット区画の順に作る。BIOS boot の設定値は partman の単位で 2 MB、OS 用メンバーは 21475 MB で、どちらも 1 MiB 単位のアラインメントで丸まり、OS 用メンバーの実サイズは 41,943,040 セクター(20 GiB)になる。残りの区画は GPT の種別が Linux filesystem で、ファイルシステムの署名を持たない。この区画にファイルシステムを指定しないことを確かめる partman の質問 `partman-basicmethods/method_only` には、レシピの preseed で「メニューに戻らない」と答えるため、区画の作成から導入の完了まで質問は出ない。3台の OS 区画でメタデータ 1.2 の RAID 1 を組み、ext4 の `/` にする。GRUB の導入先は3台すべて。残りの区画は、SSD の一時保管用と HDD 2台のデータ用 RAID に、導入後の作業で割り当てる。

## 導入先の構成

IceWM と日本語のフォント・入力環境、Cockpit のシステム・ストレージ管理、OpenSSH、`mdadm`、`btrfs-progs`、`smartmontools`、`restic`、`cryptsetup`、`curl` を利用できる。コンソールと SSH で導入時の一般ユーザーを使う。起動先はテキストログインで、IceWM はログイン後に `startx` で起動する。ホスト名は preseed で `mataPad` に決めており、導入中には聞かず、DHCP が名前を渡しても `mataPad` にする。導入後は `hostnamectl set-hostname` で変えられる。Cockpit は `cockpit.socket` を有効にする。

diag 層は導入しないため、`memtester`・`testdisk`・`lvm2`・`kpartx` などの診断用の道具は入らない。memtest86+ も入らず、`/boot` に実体はなく、GRUB のメニューにも項目はない。Live 用の `live-boot`・`live-config` と、安全モード・toram・`ssh-on` などの bootkit の Live 用の部品は導入時に削除し、`grub-pc` を加える。削除する部品は[層の構成](layers.md)の「起動とインストール」に書いた。

導入時は基本層の上に `10-icewm-matapad.squashfs`、`10-storage.squashfs` の順にコピーする。この構成のパッケージは基本層、IceWM、Cockpit などのストレージ管理機能と、それぞれの依存関係で決まる。
