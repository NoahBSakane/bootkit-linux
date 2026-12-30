# 統合 ISO のインストール検証

実行担当が QEMU で行う検証。単体試験の偽 mount では、initrd 内の道具・実 squashfs・パッケージ整合性は検証できない。2026-10-29 に、amd64(UEFI)・arm64(UEFI)の icewm・lxqt・cli と、amd64 の `bootkit.flavor=` なしの導入を実施した。結果は『結果(2026-10-29)』。2026-12-16 に amd64 BIOS の導入と Calamares の導入を実施した。結果は『結果(2026-12-16)』の節。下の手順のうち、フレーバーの未知の値・層の欠落・mount 失敗の異常系は未実施。

## 対象と隔離

amd64 BIOS、amd64 UEFI、arm64 UEFI のそれぞれで、icewm・lxqt・cli の3通りを別々の新規空ディスクに導入する(計9通り)。ホストの物理ディスク・USB・既存の VM ディスクは接続しない。`qemu-img create -f qcow2 <専用パス> 32G` で試験用ディスクを作り、対応する QEMU に `-drive file=<専用パス>,format=qcow2,if=virtio` と ISO を渡す。UEFI の可変領域も試験ごとに分ける。既存の `tests/qemu-boot.py` はディスクを接続しない起動試験用なので、導入は別の QEMU コマンドで行う。

## d-i の3フレーバー

1. トップの6項目、先頭・既定の `Live (icewm)`、Other flavors と Safe / Survey の中身を確認する。amd64 の survey は3機種、arm64 は自動 survey なし。各 Live 項目のカーネル行で、module と safe/survey/toram の引数も確認する。
2. `Start installer` から検査対象の `Start installer (<flavor>)` を選び、カーネル行に対応する `bootkit.flavor=` があることを確認する。
3. d-i の shell で `/proc/cmdline` と `/usr/lib/live-installer.d/00bootkit-layer` の存在・実行権を確認する。getfattr/setfattr、tar、squashfs mount の利用可否も記録する。
4. 空の試験ディスクだけを対象に、区画・ユーザー・bootloader を設定して完了する。GUI の層移植がオフラインで可能なことを確かめる回は、ネットワークアダプターを付けず、ネットワークミラーを使わない。通常の d-i が追加取得を要求する場合は、それと層移植を分けて記録する。
5. `/var/log/syslog` の `bootkit-layer:` に、フレーバー・サイズ・秒数・`layer applied (offline)` があることを確認する。cli では diag 層、icewm と lxqt では diag 層と選んだ GUI 層を順にコピーする。導入後に調べられるよう installer のログを保存する。
6. ISO を外してディスクから再起動し、作成したユーザーでログインする。root で `dpkg --audit` が無出力、`apt-get check` が終了コード0になることを確認する。
7. icewm は IceWM セッション、lxqt は LXQt セッションを起動し、端末を開く。cli は GUI が入っていないことを確認する。hostname・locale・fstab、再生成した initrd と bootloader、ユーザーと権限も確認する。

## Calamares と異常系

LXQt の Live セッションから、同じ隔離条件で Calamares を起動する。`/etc/calamares/modules/unpackfs.conf` の3エントリーとログの展開順(基本 → diag → LXQt)を確認する。導入先に `calamares` と `/etc/calamares`、`bootkit-safe` の部品、`ssh-on` が残っていないことも確認する。導入後は上と同じ再起動・dpkg・apt・GUI の確認を行う。

d-i は別の空ディスクで、引数なし、cli、未知の値では基本層と diag 層を順にコピーすることを確認する。引数を外す試験以外では installer のほかの引数を保つ。層の欠落やマウント失敗時は理由を表示し、終了コード 0 で継続することを確認する。diag 層で失敗した場合は GUI 層のコピーを省く。whiteout/opaque は ISO ビルド時に拒否されるため、実インストール試験用の通常 ISO に混入させない。

結果には ISO の SHA-256、コミット、QEMU の版・アーキテクチャ・firmware、選択フレーバー、各コマンドの出力と終了コード、GUI の結果、未完了の段階を記録する。コピー・属性復元に失敗したログがあれば、成功扱いにしない。

## 結果(2026-10-29)

対象は commit 31193a8 の CI(run 40729162574)の ISO。SHA-256 は amd64
`ff624d4e4655a57d72f98feebe0e7b72f15694ef3671df126203e18f65bd8403`、
arm64 `8d40589fe13b987d6eb483f426c091c3cbbeec535560410d7ebbea5d9a90a645`。
QEMU は 11.1.2。amd64 は TCG、arm64 は HVF(Apple Silicon)。
UEFI は edk2、ネットワークなし(`-net none`)。
試験ディスクは新規の空の 32GiB qcow2(virtio)。

メニューは amd64(UEFI・BIOS)と arm64(UEFI)で確認した。
トップ 6 項目(先頭・既定が Live (icewm))、Other flavors(cli・lxqt)、
Safe / Survey、Start installer の 3 項目(各 `bootkit.flavor=` を確認)、
Advanced install options、Utilities を確認した。
Live の icewm・cli・lxqt(`module=` 値、cli は icewm と startlxqt が無いこと)が起動した。

導入は `Start installer` の各フレーバーで、すべて合格した。

| アーキテクチャ | フレーバー | `bootkit-layer:` の syslog | 導入後の使用容量 |
| --- | --- | --- | --- |
| amd64 | icewm | bytes=386256896、seconds=144、offline で成功 | ― |
| amd64 | lxqt | bytes=2414972928、seconds=1395(TCG)、offline で成功 | 9.0G / 29G |
| amd64 | cli | 行なし(`00bootkit-layer` は無言で終了) | 2.6G / 29G |
| amd64 | `bootkit.flavor=` なし | cli と同じ(行なし、`/target` に icewm・startlxqt なし) | ― |
| arm64 | icewm | bytes=368545792、seconds=24、offline で成功 | ― |
| arm64 | lxqt | bytes=2317918208、seconds=170、offline で成功 | 9.5G / 29G |
| arm64 | cli | 行なし | 3.1G / 29G |

導入後は全 7 通りで共通の確認をした。
作成ユーザーでログインした。
`dpkg --audit` が無出力、`apt-get check` が終了 0。
icewm は IceWM、lxqt は LXQt のセッションが起動した。
cli は icewm・startlxqt が無い。

観察(合否に影響なし)は次のとおり。

- 導入後の LXQt のセッションで Ctrl+Alt+T が反応しなかった(Alt+F2 の runner から端末は起動できた。原因は未調査)。
- cli の導入では `bootkit-layer:` の行が出ない(層なしの表明の行は無い)。
- 導入システムの `/proc/cmdline` に `bootkit.flavor=` は無い(導入システム独自の cmdline のため)。

この時点の未実施は amd64 BIOS(syslinux)での導入、実機(Ventoy からの起動)、
Calamares、フレーバーの未知の値・層の欠落・mount 失敗の異常系。

## 結果(2026-12-16)

CI の amd64 ISO を QEMU(BIOS、仮想ディスクのみ)で導入した。

- amd64 BIOS、icewm、mataPad の preseed、3 台の RAID 1:
  - 修正前は grub-installer が終了 1 で失敗した。grub-pc を入れる前の `dpkg -P` が、診断層の署名付き GRUB(Protected)と、それに依存する shim で止まっていた。mataPad の層には EFI の GRUB が無いので失敗しない。
  - 導入中に `post-base-installer.d/50bootkit-bios-grub` で shim 一式と署名付き GRUB を外すようにした(`tests/test-bios-grub.sh`)。
  - 修正後の ISO では GRUB が 3 台すべてに入り、ディスクだけで起動した。`/dev/md0` は clean で、ログイン画面まで出た。
  - 導入中に hw-detect の `50install-firmware` が終了 1 を返した警告が出たが、導入は続いた(2026-12-17 に原因を特定して修正)。
- amd64 BIOS、Calamares(lxqt、ディスク全体を消去、MBR):
  - GUI を最後まで操作して導入し、ディスクから起動して SDDM から LXQt にログインした。導入器のアイコンは無い。
  - 導入先に Calamares 本体と設定、ssh-on、bootkit-safe、`/usr/lib/bootkit`、survey の自動起動、`modprobe.d/local.conf` は無い。survey の道具と startlxqt はある。
  - 修正前は initrd に `scripts/live` が残っていた。Calamares の削除一覧に `live-boot-initramfs-tools` を足した。
  - BIOS の導入先に grub-pc と EFI の GRUB・shim が並んで入るのは Debian の Calamares の動作のまま(起動に影響なし)。

未実施は実機(Ventoy からの起動)と、フレーバーの未知の値・層の欠落・mount 失敗の異常系。

## 結果(2026-12-17)

CI の amd64 ISO を QEMU(BIOS、仮想ディスクのみ、外への名前解決なし)で導入し、導入先を起動して調べた。

- amd64 BIOS、icewm、mataPad の preseed、3 台の RAID 1:
  - `50install-firmware` の終了 1 は、導入先の `regulatory.db`(`/etc/alternatives/` への絶対パスのリンク)へ導入先の外から `cp -a` で書いたためだった。`50bootkit-firmware` を足した後は写す処理が通り、microcode の登録まで進んだ。
  - 続いて最後の `db_set apt-setup/non-free-firmware` が質問なしで 10 を返し、終了 10 になった。質問は apt-mirror-setup のテンプレートにあり、この ISO の installer には無い。同じ hook で質問を登録するようにした。
  - 質問を登録した ISO で導入し直すと、`50install-firmware` は警告なしで終わり、導入先は RAID 1(3 台とも同期)で起動した。残る警告は `91security` の終了 1 と `98exit-installer` の終了 1(再起動は正常)だけ。
  - 導入先では `openvpn`・`rpcbind`・`nfs-client.target` が無効で、待ち受けるポートは無い。`regulatory.db` のリンクは元のまま。`mtr-packet` などのファイルの権限属性(capability)は保たれていた。
- amd64 BIOS、Calamares(lxqt、ディスク全体を消去、MBR):
  - 導入先の `openvpn`・`rpcbind`・`nfs-client.target` は無効。Calamares 本体と Live 用の部品は無い。

両方の導入先で見つかった、当時修正していない動作は次のとおり。

- `openipmi.service`(diag 層の ipmitool の推奨で入る)が、IPMI の無い機械では起動に失敗し、systemd が degraded になる。
- d-i の導入先の取得元は ISO(cdrom)だけ。apt-setup の `91security` は apt-mirror-setup が作る一覧を読めずに終了 1 になり、網の有無に関係なくセキュリティ更新の取得元が入らない。Calamares の導入先には網の取得元が入る。
- d-i の導入先は `LANG=C.UTF-8` になる。基本層の `/etc/locale.conf` に既に `LANG=` があり、preseed の `en_US.UTF-8` が書き込まれない。
- 時刻を合わせる部品(systemd-timesyncd・chrony)が無い。
- Calamares の初期値は America/New_York・us 配列。起動すると Live の配列と時刻帯も変わる。導入先に導入の記録が残らない。

このうち `openipmi`・d-i の取得元・`LANG`・Calamares の時刻帯の初期値は、その後に修正した([layers.md](layers.md) の「起動とインストール」を参照)。`systemd-timesyncd` は基本層に入れた([README.md](../README.md) の「時刻」を参照)。

## 結果(2026-12-22)

CI の amd64 ISO を、Ventoy 1.1.18 で作った USB(データ用の区画は exFAT)の仮想ディスクに置き、QEMU(BIOS、xHCI の USB)で起動した。網は LAN ケーブルの直結と同じく、DHCP サーバーも外への道も無い 1 対 1 のつなぎにした。

- 原因の再現: 直す前の ISO では、Live の `/dev/sda2` が 253:0(ISO)、`/dev/sda1` が 253:1(データ用の区画の写し)を指し、`bootkit-usb-ssh` は鍵を見つけずに黙って終わった。Ventoy の initramfs の hook が、起動の途中で名前を差し替えるため。
- Live(icewm):
  - 何も触らずに起動し、`VentoyPart:/bootkit/bootkit-authorized_keys` の鍵で `user` に SSH で入れた。パスワードと root は断られた。systemd の状態は running。
  - `bootkit.local` が 169.254.x.x と fe80:: の両方を答えた。あとから DHCP サーバーを足すと配られた住所に替わり、ケーブルを抜いて挿し直すと数秒で 169.254.x.x に戻った。
  - 鍵の無い USB では、SSH サーバーは開き、だれも入れなかった。
  - Firefox が開いた。
- mataPad の無人導入(3 台の RAID 1、`disks=` は serial と by-id):
  - 設定・鍵・束を exFAT のデータ用の区画から読み、ケーブルを挿したまま、質問なしで電源が切れるまで進んだ。
  - 導入先のホスト名は `mataPad`。起動から約 1 分半で、`mataPad.local` に導入時の一般ユーザーの鍵で SSH に入れた。
  - storage 層の一覧のパッケージはすべて入り、`dpkg --audit` は無出力。Firefox と Live 用の部品は無い。
  - 束は初回起動で 1 回だけ走って `ok` になり、再起動後は走らなかった。別に、途中で失敗する束でも試し、起動と SSH はそのままで、理由が記録に残った。
  - `libnss-mdns` を足した後の ISO で導入し直すと、mataPad から、直結した Live の `bootkit.local` を引けて、その名前で SSH サーバーまで届いた。足す前の ISO では引けなかった。


気づいた動作(修正していない)は次のとおり。

- 導入の記録に、無害な `getfattr: …: Operation not supported` が約 6,850 行出る。`10-icewm-matapad` 層に拡張属性が 1 つも無いため。
- 導入の途中で `usbutils` を足そうとして失敗する警告が出る。ISO の pool に無いため。
- QEMU では `systemd-ssh-generator` が AF_VSOCK の番号を読めず、起動のたびに失敗の行を出す。

未実施は実機での起動(USB の相性、実際の NIC、Mac との直結)、UEFI での Ventoy からの起動、arm64。

### Dynamata (single disk)

CI の amd64 ISO を光学ドライブとして QEMU につなぎ、設定・鍵・束は別の USB(FAT)に置いた。導入先は、Windows 11 と同じ並びの区画と起動項目を持つ 120 GB の仮想ディスク。

- `wipe=yes` の無い設定(BIOS): 導入を始めずに電源が切れ、ディスクの中身は 1 バイトも変わらなかった。
- `wipe=yes`(UEFI、Secure Boot 有効): 質問なしで終わり、Secure Boot のまま起動した。本体の起動項目を空にしても `EFI/BOOT` から起動した。
- `wipe=yes`(BIOS): 質問なしで終わり、起動した。
- 導入先:
  - ホスト名は `Dynamata`。systemd の状態は running で、失敗した unit は無い。
  - USB の鍵で SSH に入れた。待ち受けるのは SSH・Cockpit・mDNS だけで、`Dynamata.local` を引けた。
  - 同じ USB に mataPad の束も置いたが、走ったのは `bootkit-dynamata-post-install.tar.gz` だけ。
- 同じ ISO の mataPad (RAID 1) も質問なしで終わり、3 台とも同期した RAID 1 で起動した。

見つけて直した動作は 1 つ。Live 用の `live-tools` が d-i のどの導入先にも残り、`update-initramfs` を差し替えていた。導入時に消すようにした。

未実施は dynabook の実機(無線 LAN・蓋・電池)、UEFI での Ventoy からの起動、arm64 の導入。

## 直結での起動待ち(実機未確認)

`NetworkManager-wait-online.service` の drop-in で待ちを 10 秒にし、DHCP サーバーの無い直結では約 10 秒で起動の待ちが終わる。mataPad の導入先では storage 層の Samba(`smbd`・`nmbd`)が `network-online.target` を待つので、この待ちも約 10 秒になる。Live と Dynamata には Samba が入らない。IPv4 のリンクローカル(169.254.x.x)の住所は残る。この修正は 2026-12-22 の結果の後に加えたもので、修正後の ISO では実機・仮想環境とも未確認である。

DHCP の応答に 10 秒を超える網では、mataPad の導入先で住所をもらう前に Samba(`smbd`・`nmbd`)が動き出す。
