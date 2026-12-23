# mataPad (RAID 1) の導入

amd64 と arm64 の統合 ISO で、`Start installer` → `mataPad (RAID 1)` を選ぶ。BIOS 起動では、下記の USB 設定で区画と一般ユーザーを指定できる。設定ファイルが無い場合は、インストーラーの質問に答える。設定ファイルがあるのに読めない場合は、何も消さずに電源を切る。UEFI 起動時は対話導入で EFI システムパーティションを指定する。

## BIOS での無人導入

### USB に置く物

Ventoy の USB のデータ用の区画(ISO を置く区画)に `bootkit` フォルダーを作り、次の 3 つを置く。exFAT のままでよい。

| ファイル | 用途 | 無いとき |
| --- | --- | --- |
| `bootkit/bootkit-matapad.conf` | 無人導入の設定 | インストーラーの質問に答える |
| `bootkit/bootkit-authorized_keys` | SSH の公開鍵(1 行 1 鍵)。Live の `user` と、導入先の一般ユーザーの両方に入れる | 導入先にはパスワードで入る |
| `bootkit/bootkit-post-install.tar.gz` | [導入後の束](#導入後の束) | 何も走らせない |

`bootkit/` に無ければ、区画の直下も探す。Ventoy のデータ用の区画のほか、USB 接続の FAT か exFAT の区画(別の USB メモリや Ventoy の `VTOYEFI`)でもよい。どの区画も読み取り専用で開く。Ventoy の `ventoy.json` に `VTOY_LINUX_REMOUNT` を書く必要はない。

Debian Installer のカーネルには exFAT の部品が無い。同じ版の Debian のカーネルから取り出した `exfat.ko` を、ISO の `/bootkit/modules/<版>/` に入れてある。

Ventoy で何も触らずに進めるには、`ventoy.json` の `control` に `VTOY_MENU_TIMEOUT` と `VTOY_DEFAULT_IMAGE` のほか、`{ "VTOY_SECONDARY_BOOT_MENU": "0" }` も書く。無いと、ISO を選んだ後の「Boot in normal mode」の画面で止まる。

### 設定ファイルの書式

1 行に 1 つ `名前=値` を書く。順番は自由で、空行と `#` で始まる行は読み飛ばす。下記のプレースホルダーを置き換える。

```text
username=<導入先で使うログインID>
password_hash=<yescrypt または SHA-512 crypt のパスワードハッシュ>
disks=<ディスクの指定>:<最小GB>:<最大GB>[:<型番>],<ディスクの指定>:<最小GB>:<最大GB>[:<型番>],<ディスクの指定>:<最小GB>:<最大GB>[:<型番>]
wipe=<yes か no。省略すると no>
mode=<full か os-only。省略すると full>
```

- `username`・`password_hash`・`disks` は必須。同じ名前を 2 回書いた場合と、知らない名前があった場合は、何も消さずに電源を切る。
- ログイン ID は英小文字で始まる32文字以内の英小文字・数字・アンダースコア・ハイフン。Live の `user`・`live` と `root` は指定できない。
- パスワードハッシュは `$y$` または `$6$` で始まる crypt 形式の値をそのまま記入する。アカウント・ハッシュ・実機のディスク情報は USB 上で管理する。
- ディスクの指定は、`/dev/` を省いた Linux のディスク名(`sda`・`nvme0n1` など)、
  `by-id/<名前>`、`/dev/disk/by-id/<名前>`、`serial=<シリアル>` のいずれか。
  デバイス名は起動ごとに変わりうるので、安定させたいときは by-id か serial を使う。
- `by-id` と `serial` はインストーラーが実在のディスク名へ解決する。
  解決できない・2 台以上に当たる・同じディスクに 2 項目が当たる・
  区画を指す(`-partN`)場合は、何も消さずに電源を切る。
- 容量の上下限は整数の十進 GB。型番は省略でき、書いても照合しない
  (実際の型番は導入の記録に表示する)。
- 以前の 3 行の形式(`wipe`・`mode` なし)はそのまま使える。ただし、中身のあるディスクは `wipe=yes` がないと消さない。

### 消す前の確認

区画の自動設定に入る前に `disk-guard.sh` で 3 台すべてを確かめ、1 台でも通らなければ、何も消さずに電源を切る。

- USB 接続でない、取り外し可能でない、容量が範囲内である。
- `mode=full` で `wipe=yes` がない場合は、ディスクが空であること(区画がなく、先頭と末尾の 1 MiB がすべて 0)。
- SMART の健康状態が FAILING でなく、事前故障の属性が閾値以下でないこと。SMART を読めないディスク(USB の橋渡しや仮想ディスク)と、過去の誤りの記録だけ(使えば直る保留セクターなど)のディスクは通す。SMART はインストーラーに道具がないため、ISO の基本層の `smartctl` を使う。使えないときは警告を記録して SMART を見ない。

### すべて作り直す(`mode=full`)

**指定した3台の内容を消去する。** 各ディスクを GPT にして、1 MiB の BIOS boot、20 GiB の OS 用 RAID メンバー、残り全体の未フォーマット区画の順に作る。BIOS boot の設定値は partman の単位で 2 MB、OS 用メンバーは 21475 MB で、どちらも 1 MiB 単位のアラインメントで丸まり、OS 用メンバーの実サイズは 41,943,040 セクター(20 GiB)になる。残りの区画は GPT の種別が Linux filesystem で、ファイルシステムの署名を持たない。この区画にファイルシステムを指定しないことを確かめる partman の質問 `partman-basicmethods/method_only` には、レシピの preseed で「メニューに戻らない」と答えるため、区画の作成から導入の完了まで質問は出ない。3台の OS 区画でメタデータ 1.2 の RAID 1 を組み、ext4 の `/` にする。GRUB の導入先は3台すべて。残りの区画は、SSD の一時保管用と HDD 2台のデータ用 RAID に、導入後の作業で割り当てる。

### OS だけ入れ直す(`mode=os-only`)

区画表と 3 番目以降の区画(データ用 RAID と一時保管用)には触れず、2 番目の区画の OS 用 RAID 1 だけを作り直して ext4 の `/` にフォーマットする。対象は、上の形(1 番目が 2,048 セクター、2 番目が 41,943,040 セクター、3 番目がある)のディスクだけで、形が違えば電源を切る。空である必要はない。SMART の異常は警告として記録するだけで止めない(データを救う手段を残すため)。

インストーラーは、2 番目の区画を使っている RAID を止め、その区画の RAID の情報を消して、新しい RAID 1 を作る。partman は自動分割を飛ばし、その RAID だけをフォーマットする設定で区画の一覧を終える。GRUB は 3 台すべてに入れ直す。ユーザーとパスワードは conf の値で作り直す。導入前の `/` の中身(設定やホームディレクトリ)は残らない。

### 入れ直しの手順の例

1. Ventoy の USB に ISO を置き、同じ区画の `bootkit/` に設定ファイルと公開鍵(要れば束も)を置く。
2. `bootkit/bootkit-matapad.conf` に `mode=os-only`(すべて消すなら `wipe=yes`)を書く。
3. mataPad を BIOS で USB から起動し、Ventoy で ISO を選ぶ。起動メニューで `Start installer` → `mataPad (RAID 1)` を選ぶ。
4. 導入が終わると再起動する。USB を抜いて、内蔵ディスクから起動する。

## 導入後の束

導入の後にしたい作業を、1 つの `bootkit-post-install.tar.gz` にまとめて USB に置くと、導入先の最初の起動で 1 回だけ root として走る。中身は決め打ちしていないので、どんな束でも使える。

- 形式: gzip で固めた tar。直下に `run.sh` を置く(`tar -czf bootkit-post-install.tar.gz -C <束のディレクトリ> .`)。ほかのファイルは自由。
- 走らせ方: 導入の最後に `/opt/bootkit-post-bundle/bundle.tar.gz` へ写す。最初の起動で `bootkit-post-bundle.service` が `/opt/bootkit-post-bundle/work` に展開し、そこを作業ディレクトリにして `./run.sh` を呼ぶ。引数は無い。
- 時期: SSH が開いた後。起動の残りを待たせないので、`run.sh` の中で `systemctl start` を使ってよい。網があるとは限らない。
- 記録: `/var/log/bootkit-post-bundle.log`(root だけが読める)に、`run.sh` の出力と終了コードを残す。結果は `/opt/bootkit-post-bundle/result` に、成功なら `ok`、失敗なら理由を 1 行で書く。
- 失敗: 導入も起動も止めない。やり直しもしない(`/opt/bootkit-post-bundle/ran` が印)。もう一度走らせるときは `sudo rm /opt/bootkit-post-bundle/ran` の後に `sudo systemctl start bootkit-post-bundle`。
- 束が無ければ、導入先に部品も記録も置かない。

束と展開した中身は導入先に残る。秘密の値を入れた束なら、`run.sh` の最後に自分で消す。

## 導入先の構成

保管機に使うパッケージを ISO から一緒に入れるので、導入中も導入後も網は要らない。

- storage 層: `samba`・`mergerfs`・`xfsprogs`・`attr`・`hdparm`・`lm-sensors`・`fio`・`time`・`python3`・`gpg`・`gpgv`・`unattended-upgrades`・`avahi-daemon`・`libnss-mdns`・`cockpit`・`cockpit-storaged`・`cockpit-system`・`restic`・`cryptsetup`・`curl`(`config/layer-packages/storage.list`)。
- 基本層: `e2fsprogs`・`util-linux`・`mdadm`・`btrfs-progs`・`smartmontools`・`systemd-timesyncd`・`openssh-server`。

Debian の既定どおり、`smbd`・`nmbd`・`avahi-daemon`・`unattended-upgrades` は自動で起動する。Samba の設定は Debian の既定のままで、共有は導入後に決める。

導入中は網を設定しない(`netcfg/enable=false`)。ケーブルの有無や DHCP の返事を待たず、質問も出ない。導入先の有線の口は NetworkManager が受け持ち、DHCP サーバーが無ければ 169.254.x.x の住所を使う。Mac と LAN ケーブルで直結しても `ssh <利用者>@mataPad.local` で入れる([README の「LAN ケーブルの直結」](../README.md#lan-ケーブルの直結))。mataPad からも、ほかの機械を `Dynamata.local` のような名前で引ける。

IceWM と日本語のフォント・入力環境、Cockpit のシステム・ストレージ管理、OpenSSH、`mdadm`、`btrfs-progs`、`smartmontools`、`restic`、`cryptsetup`、`curl` を利用できる。コンソールと SSH で導入時の一般ユーザーを使う。起動先はテキストログインで、IceWM はログイン後に `startx` で起動する。ホスト名は preseed で `mataPad` に決めており、導入中には聞かず、DHCP が名前を渡しても変わらない。導入後は `hostnamectl set-hostname` で変えられる。Cockpit は `cockpit.socket` を有効にする。`/etc/mdadm/mdadm.conf` には、導入中に組んでいた RAID(`mode=os-only` で組まれていればデータ用 RAID も)の ARRAY 行を書く。

diag 層は導入しないため、`memtester`・`testdisk`・`lvm2`・`kpartx` などの診断用の道具は入らない。memtest86+ も入らず、`/boot` に実体はなく、GRUB のメニューにも項目はない。Live 用の `live-boot`・`live-config` と、安全モード・toram・`ssh-on` などの bootkit の Live 用の部品は導入時に削除し、`grub-pc` を加える。削除する部品は[層の構成](layers.md)の「起動とインストール」に書いた。

導入時は基本層の上に `10-icewm-matapad.squashfs`、`10-storage.squashfs` の順にコピーする。この構成のパッケージは基本層、IceWM、Cockpit などのストレージ管理機能と、それぞれの依存関係で決まる。
