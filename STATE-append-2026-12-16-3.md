## 2026-12-16 BIOS の GRUB の修正、Calamares の導入試験、CI の ISO を Release に置く

Noah の指示(2026-12-16): IceWM の失敗を直し、Calamares も確かめる(「ほな完了？IceWMの失敗気になるけど？Calamaresも」)。ISO は割って Release に置く(「割ってReleaseで」)。

### 変更

- `69f8f1c`: `config/includes.installer/usr/lib/post-base-installer.d/50bootkit-bios-grub` を追加。
  - 原因: BIOS で grub-installer が grub-pc を入れる前に `dpkg -P grub-efi-amd64-signed ...` を行う。診断層の署名付き GRUB(Protected)と、それに依存する shim 一式で止まり、grub-installer が終了 1 になる。mataPad の層には EFI の GRUB が無いので失敗しない。
  - 対処: `archdetect` が amd64 の BIOS(または `ignore_uefi` のある EFI)のとき、導入先にある shim 一式と署名付き GRUB を `--force-remove-protected` で先に外す。失敗しても警告だけで導入は続ける。
  - 試験 `tests/test-bios-grub.sh`(壊した版 10 種がすべて失敗する)。
- `15a8719`: Calamares の `packages` の削除一覧に `live-boot-initramfs-tools` を足す。足す前は導入先の initrd に `scripts/live` が残っていた。
- `3166651`: build-iso に `publish` の段を追加。push と手動実行のとき、両 ISO を `scripts/release-assets.sh` で 1900M ごとに割り、枝ごとの先行版 `ci-<枝>`(例: `ci-main`、`ci-work-matapad-layers`)を毎回作り直して置く。latest にはしない。release.yml から呼ばれたときは動かない。
- `1d0c0e7`: `docs/installer-verification.md` に『結果(2026-12-16)』を追加。README と `docs/layers.md` も更新済み。
- main へ `8930a30` としてマージ。main の build-iso(実行 49848775763)は publish まで成功し、先行版 `ci-main` に両 ISO が 3 分割で置かれた。

### 取得の手順(固定の URL)

```sh
base=https://github.com/NoahBSakane/bootkit-linux/releases/download/ci-main
for f in SHA256SUMS SHA256SUMS.parts bootkit-linux-amd64.iso.part00 bootkit-linux-amd64.iso.part01 bootkit-linux-amd64.iso.part02; do curl -fLO "$base/$f"; done
grep amd64 SHA256SUMS.parts | sha256sum -c -
cat bootkit-linux-amd64.iso.part0? > bootkit-linux-amd64.iso
grep amd64 SHA256SUMS | sha256sum -c -
```

部品の数は ISO の大きさで変わる。実際は `objects.githubusercontent.com` か `release-assets.githubusercontent.com` へ転送される(Noah が両方を追加)。`gh release download` は GraphQL を使うのでこの環境では通らない。

### CI と QEMU

- `69f8f1c` の build-iso(実行 49816558438)は成功。その amd64 の ISO で IceWM(`bootkit.flavor=icewm`、mataPad の preseed、3 台の RAID 1、USB 設定あり)を BIOS で導入した。
  - 導入の syslog に、50bootkit-bios-grub が shim 一式と署名付き GRUB を外した記録がある。grub-installer は 3 台すべてで成功した。
  - ディスクだけで起動し、`/dev/md0` は clean、ログイン画面まで出た(ホスト名 `mataPad`)。
  - hw-detect の `50install-firmware` が終了 1 を返した警告が出たが、導入は続いた(未調査)。
- `96ad14e` の ISO で Calamares(LXQt、ディスク全体を消去、MBR)を GUI で最後まで操作して導入した。約 27 分。
  - ディスクから起動して SDDM から LXQt にログインした。導入器のアイコンは無い。
  - 導入先に Calamares 本体と設定、ssh-on、bootkit-safe、`/usr/lib/bootkit`、survey の自動起動、`modprobe.d/local.conf` は無い。survey の道具と startlxqt はある。
  - initrd の `scripts/live` は `15a8719` で直した。
  - BIOS の導入先に grub-pc と EFI の GRUB・shim が並ぶのは Debian の Calamares の動作のまま(起動に影響なし)。
- `3166651` の build-iso(実行 49836901102)は publish まで成功。先行版 `ci-work-matapad-layers` から上の手順で amd64 の部品 3 つを取り、部品と結合後の ISO の sha256 がすべて一致した(`64d4dacc7050c411ce57be06aface816b60be2f8a8e3fa968f9c0230a64ca5cc`)。その ISO に、Calamares の削除一覧の修正と導入用 initrd の `50bootkit-bios-grub` が入っていることも確かめた。

### 後始末

- 一時枝 `tmp/state-append-2026-12-15-2`・`-15-3`・`-16`・`-16-2`・`-16-3` は Mac 側で消す。
