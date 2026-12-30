# アーキテクチャごとの統合 ISO

amd64 と arm64 に各1つの ISO を作る。すべての起動・導入構成で Debian の基本層 `filesystem.squashfs` を共有する。

| 選択 | 基本層から重ねる順 |
| --- | --- |
| 通常の CLI 導入 | `filesystem.squashfs` → `10-diag.squashfs` |
| 通常の IceWM 導入 | `filesystem.squashfs` → `10-diag.squashfs` → `10-icewm.squashfs` |
| 通常の LXQt 導入・Calamares | `filesystem.squashfs` → `10-diag.squashfs` → `10-lxqt.squashfs` |
| Live(CLI・IceWM・LXQt) | 同じ名前の通常の導入の層 → `10-<名前>-live.squashfs` |
| mataPad (RAID 1) 導入 | `filesystem.squashfs` → `10-icewm-matapad.squashfs` → `10-storage.squashfs` |
| Dynamata (single disk) 導入 | `filesystem.squashfs` → `10-icewm-matapad.squashfs` → `10-dynamata.squashfs` |

## ビルドと層の条件

`auto/config` は live-build の共通設定と生成物を用意する。共通の基本パッケージは `config/package-lists/base.list.chroot` に置き、live-build が読む。`0900-layers.hook.binary` は `binary_rootfs` が作った実際の基本イメージを使い、ISO のチェックサム生成前に差分層を作る。`auto/flavor` が diag と GUI のパッケージ・設定を生成し、storage・dynamata・Live 専用の層の一覧は `config/layer-packages/` の `storage.list`・`dynamata.list`・`live.list` に置く。

Live 専用の層には、導入先に要らない物だけを入れる。`avahi-daemon`(名前は `bootkit.local`)、直結用の NetworkManager の設定と wait-online の待ちを短くする drop-in、IceWM では `firefox-esr`。LXQt の Firefox は Debian の `task-lxqt-desktop` が LXQt 層に入れるので、LXQt の導入先にも入る。導入の経路はこの層を読まないので、導入時に消す手間も無い。`auto/layers check` が、`avahi-daemon` と直結用の設定と wait-online の待ちを短くする drop-in が Live と mataPad・Dynamata にだけあり、`firefox-esr` が Live の IceWM、Live と導入先の LXQt にだけあることを確かめる。

`auto/layers` は実際に重ねる下位層を overlayfs の lowerdir にしてパッケージを導入し、upperdir を xattr 付きの SquashFS に圧縮する。各層の dpkg の `status` は、下位層も含めた構成全体の台帳になる。dpkg のパッケージ情報と APT の状態の差分も同じ層に入る。IceWM は diag の上に構築する通常用と、基本層に直接載せる mataPad・Dynamata 用(`10-icewm-matapad`)を使い分ける。

ビルド中は `/dev`・`/proc`・`/sys`・`/run` を別にマウントし、サービスの自動起動を抑止する。APT キャッシュ・索引は差分から外す。`/var/log` 配下はファイルとシンボリックリンクを除き、ディレクトリを残す。カーネルと initrd は基本層のものを使う。

## 起動とインストール

Live は `module=cli`・`module=icewm`・`module=lxqt` で `/live/<名前>.module` を選ぶ。各ファイルには下位から重ねる順にイメージを書く。既定・toram・safe・survey・fail-safe は IceWM を選ぶ。

d-i の live-installer は `/cdrom/live/filesystem.squashfs` をコピーする。`00bootkit-layer` は live-installer 58 の基本コピーの後、network・openssh-server・ssl-cert・initramfs-tools の各 hook とユーザー作成より前に実行する。通常導入では diag と選択した GUI をコピーする。`bootkit.flavor` の指定なし・cli・未知の値では diag までコピーする。mataPad では専用の IceWM 層と storage 層を、Dynamata では同じ IceWM 層と dynamata 層を順にコピーする。[mataPad の導入先](matapad.md)と [Dynamata の導入先](dynamata.md)を参照。

`config/includes.installer/usr/lib/live-installer.d/00bootkit-layer` は、live-build の `Repack_initrd` が includes の内容を `cpio -pumd0` で initrd のルートへ追加する経路で収録する。対象のパスと実行権を保つ。基本コピーと同じ POSIX sh・tar と、`attr-udeb` 依存の getfattr/setfattr を使い、hardlink・symlink・mode・所有者と、ACL/capabilities を含む xattr を移す。udeb では tar の除外オプション・stat・mkfifo が無効なため、find で除外済みの非重複ルート一覧を作り、tar の1回の呼出に渡す。デバイス番号は ls -ln で調べ、FIFO は mknod の p 型で作る。一覧から外した祖先ディレクトリの mode と所有者も明示的に復元する。tar は FIFO を介し、作成側・展開側の終了状態を両方確認する。展開用の巨大な tar を RAM に保存しない。

除外するのは `/boot`・`/etc/fstab`・`/etc/crypttab`・`/etc/default/locale`・`/var/cache/apt`・`/var/lib/apt/lists`。installer の対象ディスク構成・ロケールと、その後の kernel/initrd の生成を守る。導入先の `/boot` は後続の initramfs-tools の hook で再生成する。xattr の移植からも同じパスを除く。コピー前に文字デバイス 0/0 と overlay の opaque/whiteout 属性を拒否する。ビルド時も、除外するキャッシュ等の upper エントリーを除去してから `auto/assert-additive` で検査し、圧縮後の再マウントでも検査する。削除を必要とする GUI パッケージ変更は、この方式ではビルド失敗になる。

通常導入は層のコピーに失敗しても終了コード 0 で継続する。diag 層で失敗した場合は GUI 層のコピーを省く。mataPad と Dynamata の完了処理は両層のコピー成功を確認し、失敗を終了コードに反映する。コピーを開始した後に失敗した場合は、一部が適用された可能性をログに記録する。

LXQt の Calamares は `/etc/calamares/modules/unpackfs.conf` に従い、基本層・diag 層・LXQt 層の順に展開する。後ろの2層は d-i の除外パスに加えて `/var/log` も除外する。

導入先には Live 用の bootkit の部品を残さない。対象は安全モードの `bootkit-safe`(init-top スクリプト・initramfs hook・それを依存に書いた `init-top/udev` の上書き)、toram の `9995-bootkit-toram.sh`、Live 用の `ssh-on` とその sshd の設定、USB の鍵で SSH を開く `usb-ssh`(スクリプト)と `bootkit-usb-ssh.service`(unit・有効化リンク)とその sshd の設定、`usb-files`・`usb-keys`、検査モードの自動起動(`bootkit-survey.service` とその有効化リンク・`getty@tty1.service.d/survey.conf`・`bootkit-survey-session`)、bootkit が置く Calamares の設定(`unpackfs.conf`・`shellprocess-bootkit-live-parts.conf`・`locale.conf`)と `bootkit-install-icon`、ロケール書式の `0055-bootkit-locale`、導入先の書式と BIOS 用 GRUB の処理を担う `set-locale`・`remove-bios-efi-boot` と削除スクリプト自身の `remove-live-parts`、Debian Installer が起動引数の `bootkit.flavor=` をモジュールの引数と見なして `/etc/modprobe.d/local.conf` に書く `options bootkit` の行と、部品を消して空になったディレクトリも消す。検査の道具 `survey` と `hw-*` は導入先でも使えるように残す。削除は `config/includes.installer/usr/lib/bootkit/remove-live-parts` が行う。d-i では `finish-install.d/13bootkit-live-parts` が、live-installer の `14remove-live-packages` による `live-boot` などの削除と initramfs の再生成より前に実行する。Calamares 本体が導入先にあれば、同じ手順で purge する。`live-tools` も同じ手順で purge する。`14remove-live-packages` の対象に無く、残すと `update-initramfs` が Live 用の台本に差し替わったままになる(Calamares では Debian の削除一覧が消す)。LXQt の Calamares では、同じスクリプトを `shellprocess@bootkit-live-parts` として `initramfscfg` の直前に実行し、`packages` の削除一覧に `calamares` と `live-boot-initramfs-tools` を加える。後者は Debian の削除一覧になく、残すと導入先の initrd に live の scripts が入る(d-i では `14remove-live-packages` が消す)。差し込み位置が `calamares-settings-debian` の設定で一つに定まらない場合はビルドを止める。どちらの経路でも、削除に失敗しても導入は続ける。

diag 層の `openvpn`・`rpcbind`・`nfs-common` は、パッケージの導入時に自動起動が有効になる。使う設定がなく、`rpcbind` は外から接続を受けるので、`auto/layers` が diag 層を作るときに無効にする。Live と導入先の両方に効き、手で start すれば動く。導入先では `remove-live-parts` も同じ有効化のリンクを消す。`openipmi` は BMC の無い機械では起動に失敗し、systemd が degraded になる。diag 層の drop-in `openipmi.service.d/bmc.conf` で、SMBIOS の IPMI 情報(型 38)か ACPI の IPMI 機器(`IPI0001`)があるときだけ起動する。

diag 層は推奨パッケージを入れない(`--no-install-recommends`)。推奨経由で入っていた `pcscd`・`opensc`・`usbmuxd`・`samba-common-bin`・`dnsmasq-base` などは入らない。道具が使う物(`polkitd`・`thin-provisioning-tools`・`python3-pyfuse3`・`usb.ids`・`mtools`・`unzip`・`openipmi`)と、推奨から戻した物(`bash-completion`・`os-prober`・`zip`・`lrzsz`・`patch`、Secure Boot の起動修復用の署名付き GRUB・`shim-signed`・`mokutil`)は `config/layer-packages/diag.list` に書く。UEFI の導入で要る署名付き GRUB と shim の .deb は、live-build が ISO の pool(`/pool/main`)に入れる。

LXQt 層では、推奨経由で入る印刷(`cups-daemon`・`cups-browsed`)と LAN の機器探し(`avahi-daemon`)を purge する。どれも外から接続を受ける。`avahi-daemon` は直結で名前を引くために、Live 専用の層と storage 層・dynamata 層だけで入れ直す。各層の最後に、その層で入り、もう何にも要られないパッケージだけを purge する。下の層のパッケージは消さない(`apt-get autoremove` をそのまま使うと、下の層の `wakeonlan` まで消してビルドが止まった)。diag 層の `wakeonlan` は、forky 版より前に依存を解いた trixie 版の `drbl` の依存として入り、forky 版の `drbl` は依存しないので、ここで消える。残すと導入先の `apt autoremove` が消す。purge の postrm は空のディレクトリを `rmdir` する(apparmor の `disable` など)。下の層のディレクトリを消すと whiteout になるので、purge の間は空のディレクトリに一時の印(`.bootkit-keep`)を置く。

基本層と各層の最後に、`/etc/.updated` と `/var/.updated` の時刻を `/usr` に合わせる(`9990-update-done.hook.chroot`)。これが無いと、systemd の `ConditionNeedsUpdate` により `ldconfig`・hwdb・journal の索引の再生成が Live の起動のたびに走る。

survey の起動は `systemd-udev-settle` に依存しない。依存させると、survey を使わない通常の起動でも機器の認識を最大で十数秒待つ。`bootkit-survey-session` が、survey を実行するときだけ `udevadm settle` で待つ。

LXQt の Live では、Debian の `add-calamares-desktop-icon` が作る「Install Debian」アイコンに、`/usr/local/bin/bootkit-install-icon` が信頼済みの印(`metadata::trust`)を付ける。pcmanfm-qt は印の無い起動用ファイルを開く前に確認を出す。`0250-calamares-live-parts.hook.chroot` が自動起動の `Exec` をこのスクリプトに差し替える。Calamares の時刻帯の初期値は、`/etc/calamares/modules/locale.conf` で網の位置情報(`geoip.kde.org`)から決める。位置が分からないときは `Asia/Yakutsk` にする。フックが、`Asia/Yakutsk`、UTC、`Asia/Tokyo` の順に、Calamares の一覧(`zone.tab`)にある最初の時刻帯を選ぶ。`zone.tab` に UTC は無いので、`Asia/Yakutsk` が無ければ `Asia/Tokyo` になる。どれも無ければビルドを止める。

d-i の導入先には、導入の最後に Debian の網の取得元を書く(`finish-install.d/12bootkit-apt-sources`)。導入中の取得元は ISO だけで、apt-setup の網の取得元とセキュリティ更新の生成部(`91security` など)は、この ISO に無い apt-mirror-setup に依存する。そのため preseed では生成部を選ばず(`apt-setup/services-select` を空にする)、`10apt-cdrom-setup` の後で、ISO の行を注釈にし、`deb.debian.org` の本体と `-updates`、`security.debian.org` の `-security` を足す。部品の種類(`main` など)は ISO の行から引き継ぐ。網の行が既にあれば何もしない。

amd64 の BIOS 導入では、grub-installer が grub-pc を入れる前に UEFI 用の GRUB を purge する。diag 層には保護付きの `grub-efi-amd64-signed` と、それに依存する shim が入っており、そのままでは purge が失敗して GRUB が入らない。`config/includes.installer/usr/lib/post-base-installer.d/50bootkit-bios-grub` が先に shim と署名付き GRUB を外す。BIOS の導入先では使わない `mokutil` も外す(Calamares の BIOS 導入では `remove-bios-efi-boot` が同じものを外す)。UEFI 導入と arm64 では何もしない。

Calamares で BIOS 起動の機械に導入したときは、diag 層から来た UEFI 用の GRUB と shim(`grub-efi-amd64-bin` など)を、shellprocess の `remove-bios-efi-boot` が purge する。起動ローダーは、その前に Debian の bootloader-config が `grub-pc` を入れる。UEFI 起動の機械では何もしない。

書式は `usr/lib/bootkit/set-locale` が揃える(英語は `en_GB`、日付は `en_DK` の ISO 式、数値は桁区切りなし、用紙と単位は `en_GB`、並べ替えは `C.UTF-8`)。ほかの `LC_*` の行は消して言語(`LANG`)に従わせる。`/etc/locale.gen` も、`en_GB`・`en_DK`・`LANG` の言語のほかは注記にする(Calamares が足す `en_US` や時刻帯の地域の言語を生成しない)。外した物があれば `locale-gen` で作り直す。d-i は `finish-install.d/14bootkit-locale`、Calamares は shellprocess、Live は live-config の `0050-locales` の後の `0055-bootkit-locale` から呼ぶ。trixie の基本層では `/etc/default/locale` が `/etc/locale.conf` へのリンクで、d-i は `/etc/default/locale` を写さないので `/etc/locale.conf` に書き、リンクを作り直す。基本層の `0060-bootkit-locales` が `en_GB` と `en_DK` をビルド時に生成する。

hw-detect の `post-base-installer.d/50install-firmware` は、installer の `/usr/lib/firmware` を `cp -a` で導入先へ写す。導入先の `regulatory.db` は `/etc/alternatives/` を指す絶対パスのリンクで、外から写すと installer 側の存在しないパスへ書こうとして失敗する。そのため hook が終了 1 で止まり、続くファームウェアと microcode の登録が行われなかった。`config/includes.installer/usr/lib/post-base-installer.d/50bootkit-firmware` が先に実行され、導入先に同じ名前がある項目を installer 側の一覧から外す。また hook は最後に `db_set apt-setup/non-free-firmware true` を行うが、この質問は網から取得元を設定する apt-mirror-setup のテンプレートにあり、この ISO の installer には無い。`50bootkit-firmware` は質問が無いときだけ、同じ名前の真偽値の質問を `usr/lib/bootkit/apt-setup-firmware.templates` から登録する。

`0800-installer-exfat.hook.binary` は、Debian Installer のカーネルと同じ版の `linux-image` から `exfat.ko` を取り出し、ISO の `/bootkit/modules/<版>/` に置く。d-i のカーネルの udeb に exFAT は無く、Ventoy のデータ用の区画を読めないため。版(vermagic)が違うか、ほかの部品を要るときはビルドを止める。

## 検証

`make test` は module の名前・順序、ブート設定、導入フックのコピー順と属性の引き継ぎを検査する。ISO のビルドでは Live の各構成を実イメージで再構成し、通常導入・フレーバー指定なし・mataPad・Dynamata も導入フックで別々に再現する。各構成で dpkg の登録一覧、`dpkg --audit` の無出力、`apt-get check` の終了コード 0 を検査する。CI を手動で実行して `compare_reference` を有効にした場合は、通常構成の登録パッケージ名を基準コミット `2725ad8` の同じアーキテクチャでのビルドと照合する。

## 確認した一次ソース

- [live-boot(7), trixie](https://manpages.debian.org/trixie/live-boot-doc/live-boot.7.en.html): `module=NAME` と `/live`。
- live-boot `1:20250815~deb13u1`: [9990-cmdline-old](https://sources.debian.org/src/live-boot/1%3A20250815~deb13u1/components/9990-cmdline-old/)、[9990-overlay.sh](https://sources.debian.org/src/live-boot/1%3A20250815~deb13u1/components/9990-overlay.sh/)、[9990-misc-helpers.sh](https://sources.debian.org/src/live-boot/1%3A20250815~deb13u1/components/9990-misc-helpers.sh/)。引数解析・一覧読込・層順・既定 overlay。
- live-build `1:20250505+deb13u1`: [build](https://sources.debian.org/src/live-build/1%3A20250505%2Bdeb13u1/scripts/build/build/)、[binary](https://sources.debian.org/src/live-build/1%3A20250505%2Bdeb13u1/scripts/build/binary/)、[binary_hooks](https://sources.debian.org/src/live-build/1%3A20250505%2Bdeb13u1/scripts/build/binary_hooks/)、[binary_grub_cfg](https://sources.debian.org/src/live-build/1%3A20250505%2Bdeb13u1/scripts/build/binary_grub_cfg/)。ステージ順・hook の実行場所・テンプレート変数。
- [live-installer 58, support/squashfs](https://sources.debian.org/src/live-installer/58/support/squashfs/) — d-i の固定名。
- [live-installer 58 postinst](https://salsa.debian.org/installer-team/live-installer/-/blob/58/debian/live-installer.postinst)・[依存パッケージ](https://salsa.debian.org/installer-team/live-installer/-/blob/58/debian/control): hook 順序、tar と attr-udeb。
- [live-build installer_debian-installer](https://sources.debian.org/src/live-build/1%3A20250505%2Bdeb13u1/scripts/build/installer_debian-installer/)・[Live Manual 12.3](https://live-team.pages.debian.net/live-manual/html/live-manual/customizing-installer.en.html): includes の initrd 収録。
- [Calamares unpackfs](https://github.com/calamares/calamares/blob/calamares/src/modules/unpackfs/unpackfs.conf)・[module 設定](https://github.com/calamares/calamares/blob/calamares/src/modules/README.md): 複数 entry の順序・exclude・設定パス。
- [calamares-settings-debian 13.0.13 パッケージ](https://deb.debian.org/debian/pool/main/c/calamares-settings-debian/calamares-settings-debian_13.0.13-1_all.deb): `/etc/calamares/modules/unpackfs.conf` と settings の unpackfs 呼出を確認(2026-10-29)。
- [busybox 1.37.0-6 Debian 設定](https://deb.debian.org/debian/pool/main/b/busybox/busybox_1.37.0-6.debian.tar.xz): `debian/config/pkg/udeb` の tar・find・ls・mknod・mount の構成を確認。
