# Dynamata (single disk) の導入

Dynamata は dynabook B45/B(Celeron 3855U の 15.6 型ノート)の呼び名。amd64 と arm64 の統合 ISO で、`Start installer` → `Dynamata (single disk)` を選ぶ。USB の設定ファイルがあれば、UEFI 起動でも BIOS(CSM)起動でも質問なしで最後まで進み、再起動する。設定ファイルが無い場合は、インストーラーの質問に答える。設定ファイルがあるのに読めない・正しくない場合は、何も消さずに電源を切る。

## USB に置く物

置き場所と探し方は [mataPad](matapad.md#usb-に置く物) と同じで、Ventoy の USB のデータ用の区画の `bootkit` フォルダー。1 本の USB に mataPad の物と並べて置ける。

| ファイル | 用途 | 無いとき |
| --- | --- | --- |
| `bootkit/bootkit-dynamata.conf` | 無人導入の設定 | インストーラーの質問に答える |
| `bootkit/bootkit-authorized_keys` | SSH の公開鍵(mataPad・Live と共通) | 導入先にはパスワードで入る |
| `bootkit/bootkit-dynamata-post-install.tar.gz` | [導入後の束](matapad.md#導入後の束)。形式と記録の場所は mataPad と同じ | 何も走らせない |

束の名前は mataPad(`bootkit-post-install.tar.gz`)と分けてある。同じ USB で両方を導入しても、mataPad の束は Dynamata で走らない。

## 設定ファイルの書式

書式は [mataPad の設定ファイル](matapad.md#設定ファイルの書式)と同じで、`disks` に書くディスクは 1 台だけ。

```text
username=<導入先で使うログインID>
password_hash=<yescrypt または SHA-512 crypt のパスワードハッシュ>
disks=<ディスクの指定>:<最小GB>:<最大GB>
wipe=<yes か no。省略すると no>
```

- **`wipe=yes` を書くと、指定したディスクの中身(Windows と回復用の区画を含む)をすべて消す。** 書かなければ、空のディスクにだけ導入し、中身があれば何も消さずに電源を切る。
- ディスクの指定は `sda` のような名前のほか、`by-id/<名前>`・`serial=<シリアル>` でもよい。Live の `sudo disk-guard-suggest` で、内蔵ディスクの名前と容量の範囲の案を表示できる。
- 消す前の確認(USB でない・取り外し可能でない・容量が範囲内・SMART の明確な異常がない)は mataPad と同じ。
- `mode=os-only`(OS だけの入れ直し)は mataPad の区画の形だけのもので、Dynamata では断る。

## 区画

ディスクを GPT にして、次の順に作る。

| 起動方式 | 1 番目 | 2 番目 | 3 番目 |
| --- | --- | --- | --- |
| UEFI | EFI システムパーティション 538 MB | ext4 の `/`(残り全部) | swap 4096 MB |
| BIOS(CSM) | BIOS boot 1 MiB | ext4 の `/`(残り全部) | swap 4096 MB |

表の MB の値は partman の設定値で、BIOS boot は設定値が partman の単位で 2 MB、1 MiB 単位のアラインメントで丸まり、実サイズは 1 MiB になる。

UEFI では署名付きの GRUB と shim を入れるので、Secure Boot は有効のままでよい。前の OS の起動項目が本体に残っていても起動できるよう、GRUB は既定の場所(amd64 は `EFI/BOOT/BOOTX64.EFI`、arm64 は `EFI/BOOT/BOOTAA64.EFI`)にも置く。

## 導入先の構成

基本層の上に `10-icewm-matapad.squashfs`、`10-dynamata.squashfs` の順にコピーする。導入中も導入後も網は要らない。

- dynamata 層: `cockpit`・`cockpit-system`・`curl`・`python3`・`unattended-upgrades`・`avahi-daemon`・`libnss-mdns`(`config/layer-packages/dynamata.list`)。
- 基本層: `openssh-server`・`smartmontools`・`systemd-timesyncd` など。

Samba・restic・NFS サーバーなどのファイル共有の部品と、診断用の道具は入らない。役目に合わせた物は、導入後の束か `apt` で足す。

ホスト名は `Dynamata`。起動先はテキストログインで、IceWM はログイン後に `startx` で起動する。SSH と Cockpit(`https://Dynamata.local:9090`)を有効にする。有線の口は NetworkManager が受け持ち、LAN ケーブルの直結でも `ssh <利用者>@Dynamata.local` で入れる。無線 LAN は導入中に設定しない。導入後に `nmtui` で設定する。

蓋を閉じたときの動作は Debian の既定(スリープ)のまま。
