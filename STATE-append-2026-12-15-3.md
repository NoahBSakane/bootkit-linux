## 2026-12-15 toram の層の絞り込み・mataPad のホスト名

### 変更

- `bd3c244`: live-boot の部品 `auto/bootkit-toram` を追加し、`auto/config` が `config/includes.chroot/usr/lib/live/boot/9995-bootkit-toram.sh` に置く。live-boot は部品を名前順に読むため、標準の `9990-toram-todisk.sh` の `copy_live_to` を置き換える。
  - `toram` に値がなく、`<モジュール>.module` がある場合だけ、モジュールのファイルとそこに書かれたイメージを tmpfs にコピーする。モジュールがない場合・`todisk`・`toram=<ファイル>` は標準の定義を読み直して使う。
  - tmpfs の大きさはコピー量に 2% と 1 MiB を足した値。そこへ起動後の Live 用の 512 MiB を加えた値を initramfs 時点の `MemAvailable` と比べ、足りなければコピーせずに媒体から起動する。
  - コピーの終了状態を確かめ、失敗したら tmpfs を外して媒体から起動する(標準は rsync の失敗を無視して、欠けたコピーのまま起動していた)。
  - 試験 `tests/test-toram.sh`。コピーの範囲・RAM 不足・コピーの失敗・層の欠け・`live` の外を指すモジュール・標準の定義への委譲を確かめ、壊した版 4 種で失敗することも確かめた。
- `11b9c16`: `preseed-matapad.cfg` に `d-i netcfg/hostname string mataPad` と `d-i netcfg/get_hostname string mataPad` を追加。Noah の判断で無人導入を優先し、導入中には聞かない。
- `785cb80`・`2f15b21`: README の copy to RAM の説明と `docs/matapad.md` のホスト名を更新。
- `work/matapad-layers` を main にマージ(マージコミット `185a38b`、早送りではない)。

### CI の ISO

- `11b9c16` で build-iso を手動実行(実行 49570147795)。amd64・arm64 とも成功。
- `bootkit-linux-amd64.iso` は 5,112,446,976 バイト、sha256 は `b4282546cf884eb897f617c89d62bdf5597818e3a081162b2f01a8d08537f6f2` で `SHA256SUMS` と一致。
- `/live/initrd.img` の `usr/lib/live/boot/9995-bootkit-toram.sh` は `auto/bootkit-toram` と一致。
- 成果物のダウンロード先は `productionresultssa17.blob.core.windows.net` で、Noah が Network access に追加した。

### toram の RAM 実測(QEMU、前回と同じ条件)

- コピーするのは `icewm.module`・`filesystem.squashfs`・`10-diag.squashfs`・`10-icewm.squashfs` だけ。使用量 1,400,840 KiB、tmpfs の大きさ 1,429,880 KiB。`/dev/sr0` は起動後にマウントされていない。
- RAM 3 GiB: コピーして IceWM まで起動。`MemAvailable` は 1,320,628 kB。
- RAM 2.5 GiB: コピーして IceWM まで起動(画面で確認、`icewm` と `Xorg` の処理あり)。`MemAvailable` は 804,900 kB。
- RAM 2,368 MiB: コピーして IceWM まで起動。`MemAvailable` は 610,384 kB。
- RAM 2,304 MiB: `bootkit-toram: not enough memory (1909544k available, 1954165k needed ...)` で媒体から起動し、IceWM まで起動。
- RAM 2 GiB: 同じく媒体から起動し、IceWM まで起動。
- 起動後の `systemctl --failed` は `openipmi.service` だけ(仮想機に IPMI がないため)。
- コピーの途中の失敗は事前の比較で起きないため QEMU では再現せず、`tests/test-toram.sh` でだけ確かめた。

### mataPad の無人導入(USB 設定あり)

- 質問は 0 回で、約 29 分で導入を終えて再起動。導入先の `/etc/hostname` は `mataPad`、`/etc/hosts` に `127.0.1.1 mataPad`。
- 導入したディスクだけで起動し、`mataPad login:` と Cockpit の `https://mataPad:9090/` の案内が出た。
- 導入先に `/usr/lib/live/boot/9995-bootkit-toram.sh` が使われないまま残る(`live-boot` は削除済み)。`bootkit-safe` と同じく Live の `includes.chroot` から来る。

### ntfs-3g の版の混在(調査のみ)

- diag 層の forky の hook が `apt-get install -y -t forky` を使うため、依存先の `ntfs-3g`・`libgcrypt20`・`libgpg-error0`・`libgpg-error-l10n`・`libisal2` まで forky に上がる(CI のビルドログで「7 upgraded」)。`docs/forky-pins.md` の「`libisal2` は trixie」と実際がずれる。hook の版の検査対象(`libc6` など)に `libgcrypt20` は入っていない。
- diag 層には `libntfs-3g89t64`(trixie、`testdisk`・`libwim15t64` が使う)と `libntfs-3g92`(forky、`partclone`・`ntfs-3g` が使う)が同居。icewm-matapad・storage は trixie の `ntfs-3g` だけ。
- partclone が要るのは `libntfs-3g92` だけで、`ntfs-3g` などを trixie に留めても動く見込み。未実装。

### make test

- `test-ramsel.sh`(root で ro の確認が通る)と空白パスの `test-ubuntu-merge.sh`(unsquashfs の buffer overflow)が失敗。変更前の `29dbde5` でも同じで、この環境に由来する。
