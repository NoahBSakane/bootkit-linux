## 2026-12-16 forky の対象の絞り直し・導入先の toram 部品の削除

### 変更

- `909e3f1`: diag 層の forky の hook(`auto/forky-hook.sh`)から `-t forky` を外した。限定リスト(`clonezilla`・`drbl`・`partclone`・`libntfs-3g92`)は pin 990 だけで forky を選ぶ。
  - 導入前後の全パッケージの一覧を比べ、限定リスト以外で新しく入ったか版が変わったものは、その版に forky 以外の取得元があることを確かめる。forky だけの版ならビルドを止める。
  - 試験 `tests/test-forky-hook.sh` に、限定リスト外の forky への波及を検出するケースと、`apt-get install` に対象リリース指定がないことの検査を追加。壊した版 5 種で失敗することも確かめた。
- `bcd6772`: `tests/test-flavor-files.sh` の期待文字列と `docs/forky-pins.md` を更新。
- `b225019`: live-installer の hook `00bootkit-layer` が、導入先の `/usr/lib/live/boot/9995-bootkit-toram.sh` を全フレーバーで消す。live-boot の他のファイルは残し、後の live-boot の削除に任せる。試験 `tests/test-installer-layer.sh` を更新。

### CI の ISO

- `b225019` で build-iso を手動実行(実行 49696357376)。amd64・arm64 とも成功。
- forky の hook の導入は「3 upgraded, 2 newly installed」。forky から入ったのは `drbl` 5.11.25-1・`clonezilla` 5.20.20-1・`libntfs-3g92` 1:2026.11.30-2・`partclone` 0.3.56-1 だけで、`libisal2` は trixie の 2.31.1-1.1。arm64 も同じ 4 つだけが forky。
- `bootkit-linux-amd64.iso` は 5,112,446,976 バイト、sha256 は `c03c15e826d4f44a0961615be7c1ce7bab6e28545d3185124892a279cb985c8e` で `SHA256SUMS` と一致。
- 成果物のダウンロード先は `productionresultssa4.blob.core.windows.net` で、Noah が Network access に追加した。

### 層のパッケージの版(amd64 の `*.packages`)

- `10-diag`・`10-icewm`: `ntfs-3g` 1:2022.10.3-5+deb13u3、`libgcrypt20` 1.11.0-7+deb13u1、`libgpg-error0` 1.51-4、`libisal2` 2.31.1-1.1 で、いずれも trixie。forky は `clonezilla` 5.20.20-1・`drbl` 5.11.25-1・`partclone` 0.3.56-1・`libntfs-3g92` 1:2026.11.30-2 だけ。
- `libntfs-3g89t64`(trixie、`ntfs-3g`・`testdisk` が使う)と `libntfs-3g92`(forky、`partclone` が使う)の同居は残る。
- `10-icewm-matapad`・`10-storage` は trixie の `ntfs-3g` だけで、前回と同じ。

### partclone の動作(diag 層を展開した chroot)

- `partclone.ntfs` と `partclone.ext4` は v0.3.56 で起動し、`libntfs-3g.so.92` と trixie の `libisal.so.2` を読む。
- 64 MiB の ext4・NTFS のイメージ(ファイル)を `-c` で保存し、`-r -O` で別のファイルに戻すと元と一致。戻した NTFS は `ntfsfix -n` で問題なし。

### mataPad の無人導入(USB 設定あり、QEMU)

- 質問は 0 回で、約 28 分で導入を終えて再起動。層の適用は icewm-matapad が 494,125,056 バイト・159 秒、storage が 27,959,296 バイト・9 秒。
- 導入先には `/usr/lib/live` 自体が残らない(`live-boot` の削除で空になったディレクトリも消えた)。導入先の initrd に live-boot の部品はなく、`bootkit-safe` だけ。
- 導入先の `/etc/hostname` は `mataPad`。`ntfs-3g` は trixie の 1:2022.10.3-5+deb13u3。
- `bootkit-safe`(`/etc/initramfs-tools/scripts/init-top/bootkit-safe`)は従来どおり導入先に残る。

### make test

- 失敗は `test-ramsel.sh` と空白パスの `test-ubuntu-merge.sh` の 2 件だけで、前回と同じくこの環境に由来する。
