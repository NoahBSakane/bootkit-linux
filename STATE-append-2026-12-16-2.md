## 2026-12-16 導入時に Live 用の部品を消す

Noah の指示(2026-12-16): bootkit-safe など、導入先に残る Live 用の部品は聞かずに導入時に消す。

### 変更

- `2e08345`: 削除用のスクリプト `config/includes.installer/usr/lib/bootkit/remove-live-parts` を追加。Debian Installer では `finish-install.d/13bootkit-live-parts` が `/target` に対して呼ぶ。live-installer の `14remove-live-packages`(`live-boot` などの purge と initramfs の再生成)より前に動く。
  - 消す物: `bootkit-safe` の init-top スクリプトと initramfs hook、それを PREREQS に書いた `init-top/udev` の上書き、`9995-bootkit-toram.sh`、`ssh-on`、検査モードの自動起動(`bootkit-survey.service` と有効化リンク、tty1 の自動ログインの drop-in、`bootkit-survey-session`)、bootkit の Calamares 設定。
  - 導入先に `calamares` があれば、先に `in-target apt-get purge calamares calamares-settings-debian` を行う。
  - どちらに失敗しても警告だけを出し、導入は続ける。
  - toram の削除は `00bootkit-layer` からこのスクリプトへ移した。
- `a32ac4b`: LXQt の Calamares で、同じスクリプトを `shellprocess@bootkit-live-parts`(`dontChroot: true`、引数 `${ROOT}`)として `initramfscfg` の直前に実行する。`packages` の削除一覧に `calamares` を足す。差し込み位置が `calamares-settings-debian` の設定で一つに定まらなければビルドを止める(hook `0250-calamares-live-parts`、`auto/layers` の LXQt 層でも実行)。
- `408f763`・`b9fa4e4`: CI の shellcheck(SC2015)と、空白を含むパスでの試験の不具合を修正。
- `5ad9fde`: `docs/layers.md`・`docs/matapad.md`・`docs/installer-verification.md` に、導入時に消す部品を記載。
- `96ad14e`: Debian Installer が起動引数の `bootkit.flavor=` をモジュールの引数と見なし、導入先の `/etc/modprobe.d/local.conf` に `options bootkit flavor=...` を書く。その行を消し、installer の見出しだけが残ればファイルごと消す。
- 残す物: 検査の道具 `survey`・`hw-*`、`kbd-toggle`・`ime-on`、SSH を既定で止める方針、`live-task-lxqt`(メタパッケージを消すとデスクトップが自動削除される恐れがあるため)。

### 試験

- 新しい試験 `tests/test-remove-live-parts.sh`: 削除・残す物・空ディレクトリの削除・2 回目の成功・Calamares の purge・失敗しても導入を続けること・modprobe の行の削除。壊した版 12 種がすべて失敗する。
- `tests/test-calamares-layers.sh`: LXQt だけに部品ができること、Debian の設定の写しに hook を当てた結果(PyYAML で読んで `instances` と `exec` の順、削除一覧の末尾が `calamares`)、2 回目と差し込み位置の欠落でビルドを止めること。
- 実 ISO から取り出した Calamares の設定(`settings.conf`・`packages.conf`)にも hook を当て、同じ結果を確かめた。
- installer の BusyBox 1.37.0(導入用 initrd から取り出したもの)で `remove-live-parts` を動かし、modprobe の行の削除とほかの行の保持を確かめた。
- make test の失敗は、これまでと同じ環境由来の 2 件(`test-ramsel.sh`、空白パスの `test-ubuntu-merge.sh`)だけ。

### CI の ISO と QEMU

- `b9fa4e4` の build-iso(実行 49728552292)は amd64・arm64 とも成功。amd64 の ISO の sha256 は `5567f5c67adca34c88d6d299d87b1e6a17f518417e8cc223b78ae744cd5aeda5` で `SHA256SUMS` と一致。取得先は `productionresultssa10.blob.core.windows.net`(Noah が追加)。
- mataPad の無人導入(USB 設定あり): 約 31 分で完了。導入先の `/etc/initramfs-tools/scripts/init-top` と `hooks` は空で、`bootkit-safe` と `udev` の上書きはない。`ssh-on`・`/usr/lib/live`・`/usr/lib/bootkit`・`/etc/calamares` もない。導入先の initrd に bootkit の部品はなく、`init-top/udev` はパッケージの物(PREREQS は空)。ホスト名は `mataPad`。
- IceWM(`bootkit.flavor=icewm`、mataPad の preseed を流用): 検査の自動起動の部品(サービス・有効化リンク・tty1 の drop-in・`bootkit-survey-session`)と `ssh-on` が消え、`survey`・`hw-*` は残った。initrd に bootkit の部品はない。
  - この組み合わせ(BIOS・RAID 1・汎用 IceWM 層)では GRUB の導入に失敗したため、`grub-installer/skip=true` で GRUB を省いて導入先だけを調べた。mataPad 層は `grub-pc` を足しているので影響しない。
- 上の 2 回の導入先には `options bootkit flavor=...` が残っていた。`96ad14e` で消すようにし、その CI(実行 49746122373)は amd64・arm64 とも成功。amd64 の ISO の sha256 は `33f2235c747385cba3152664c9537d1ddf03634b8b9819cbc0dc6b85c7c99624` で `SHA256SUMS` と一致。取得先 `productionresultssa30.blob.core.windows.net` は Noah が追加。
- `96ad14e` の ISO で mataPad の無人導入(USB 設定あり)をやり直した。質問は 0 回で約 31 分。導入先に `/etc/modprobe.d/local.conf` はなく(`options bootkit` の行だけだったためファイルごと消えた)、initrd にも bootkit への言及はない。`init-top`・`hooks` は空、`ssh-on`・`/usr/lib/live`・`/usr/lib/bootkit`・`/etc/calamares` もない。ホスト名は `mataPad`。
- 2 台を同時に導入すると、RAID の初期同期の零書き込みで qcow2 が膨らみ、一時領域が尽きた。`detect-zeroes=unmap,discard=unmap` を付けると疎に保てた。

### 未確認

- Calamares の経路は GUI のため QEMU で試していない(設定の変換だけを確かめた)。
- 汎用の IceWM・LXQt・cli を BIOS の RAID 1 に入れたときの GRUB の失敗は、今回の変更より前からの組み合わせの問題とみられる。
