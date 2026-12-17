## 2026-12-17 導入時の警告の修正、diag のサービスの自動起動を止める

Noah の指示(2026-12-17): hw-detect の `50install-firmware` の警告と、diag 層の openvpn・rpcbind・nfs-client の自動起動を直す(「1と3も直して」)。同じ類の意図しない動作は全部報告する(「こういう類の非意図的なの全部報告してこい！！！」)。

### 変更

- `bbba796`: `config/includes.installer/usr/lib/post-base-installer.d/50bootkit-firmware` を追加。
  - 原因: hw-detect が導入先の外から `cp -a` で firmware を写すとき、導入先の `regulatory.db` が `/etc/alternatives/` への絶対パスのリンクなので、導入器側のリンク切れへ書こうとして失敗し、終了 1 になる。
  - 対処: 導入先に同じものがある firmware を、写す元から先に外す。試験 `tests/test-firmware-copy.sh`。
- `fccd915`: 同じ hook で debconf の質問 `apt-setup/non-free-firmware` を登録する(`config/includes.installer/usr/lib/bootkit/apt-setup-firmware.templates`)。
  - 原因: `50install-firmware` は最後に `db_set apt-setup/non-free-firmware true` を行う。質問は apt-mirror-setup のテンプレートにあり、この ISO の導入器には無い。`db_set` が 10 を返し、終了 10 になる。
  - 試験に、質問が無いときだけ登録すること、登録に失敗しても firmware の処理を続けることを足した。壊した版 6 種がすべて失敗する。
- `c3b46bd`: remove-live-parts が、導入先の diag 層の `openvpn.service`・`rpcbind.service`・`rpcbind.socket`・`nfs-client.target` の有効化リンクを消す。道具そのものは残す。
- `c6364da`・`876a090`: `docs/layers.md` と `docs/installer-verification.md` に原因と結果(2026-12-17)を書いた。

### QEMU

- `fccd915` の ISO で IceWM(mataPad の preseed、3 台の RAID 1、USB 設定あり)を BIOS で導入した。
  - syslog に `50install-firmware` の警告は無い。残る警告は `91security` の終了 1 と `98exit-installer` の終了 1(再起動は正常)。
  - ディスクから起動し、`md0` は 3 台とも同期、ホスト名 `mataPad`。diag の 4 つは無効、待ち受けるポートは無い。
- `c3b46bd` の ISO で Calamares(LXQt、ディスク全体を消去、MBR)を導入した。導入先の diag の 4 つは無効。

### マージ

- main へ `4438712` としてマージ。main の build-iso(実行 49968407819)は publish まで成功し、先行版 `ci-main` に両 ISO が 3 分割で置かれた。

### 直していない動作(Noah に選択肢付きで聞く)

- `openipmi.service` が IPMI の無い機械で起動に失敗し、導入先も Live も degraded になる。
- d-i の導入先の取得元が cdrom だけ。`91security` は apt-mirror-setup が無いため終了 1。preseed の取得元の設定も効かない。
- d-i の導入先の `LANG` が `C.UTF-8`(preseed は `en_US.UTF-8`)。基本層の `/etc/locale.conf` に `LANG=` の行があり、localechooser が書き換えない。
- 時刻を合わせる道具(systemd-timesyncd・chrony)が Live にも導入先にも無い。
- Calamares の既定がニューヨークと us 配列。起動すると Live の配列と時刻帯も US に変わる。導入先に導入の記録が残らない。
- Live で rpcbind が 111 番を全体で待ち受ける。LXQt の Live と Calamares の導入先で avahi・cups・cups-browsed・bluetooth が動く。
- Live の起動ごとに `bootkit-survey.service` の Wants で `systemd-udev-settle`(約 14 秒)が走る。
- diag は推奨パッケージ込みで入る(openipmi、pcscd、shim など)。
- Live のデスクトップの「Install Debian」が開く前に実行の確認を出す。

### 後始末

- 一時枝 `tmp/state-append-2026-12-15-2`・`-15-3`・`-16`・`-16-2`・`-16-3`・`-17` は Mac 側で消す。
