## 2026-12-17〜19 mata-storage 向けの変更、Calamares の配列と書式

Noah の指示(2026-12-17): mata-storage 向けに、自動起動・消去前の確認の緩和・OS だけの入れ直しを入れる(「うん、ええし許可不要やろそれ？さっさとやってくれ」)。Calamares の配列は US(「キーボード配列はUSやからね」)。12-17 に止め、12-19 に「再開して」で再開した。

### 変更(work/matapad-layers)

- `fc06d8d`: 起動メニューは 10 秒で Live (icewm) を自動で起動。USB の FAT・exFAT の区画の直下の `bootkit-authorized_keys` で、Live に鍵だけの SSH(`bootkit-usb-ssh`)。消去前の確認は型番を照合せず記録に表示するだけ、SMART は FAILING か事前故障の属性が閾値以下のときだけ止める。`bootkit-matapad.conf` に `wipe=`・`mode=`(`full`・`os-only`)を足し、`os-only` は 2 番目の区画の OS 用 RAID 1 だけを作り直す。
- `8090908`: d-i の initrd の `/lib` がリンクでなくなる不具合を直す(os-only の partman hook を `/usr/lib` の下へ)。
- `7492ff0`: os-only でも導入完了の画面で止まらず再起動する(`reboot_in_progress` を preseed)。
- `9d54421`: lxqt 層が `xdg-user-dirs`・`shim-signed`・`grub-efi-$arch-signed`・`mokutil` を自分で入れる(489a764 で diag の推奨を外したため、Install アイコンと shim が消えていた)。
- `1abf2fd`・`bda67fb`: installer で SMART を読めるよう、媒体の `/pool-udeb` から squashfs・loop の部品を `anna-install` し、`depmod -a` する。
- `0426fce`: Calamares を `LANGUAGE=en_US` で起こし、配列の初期値を English (US) にする(表示言語から決まり、Live の en_GB では UK だった。LANG は pkexec が戻すが LANGUAGE は通る)。
- `155b4ce`: set-locale が自分で決めない `LC_*` の行を消し、言語に従わせる(位置が分からず Asia/Yakutsk になると、Calamares が ru_RU の通貨・住所などを書いていた)。remove-live-parts が空の `usr/lib/live` を消す。

### QEMU

- `bda67fb` の ISO: d-i の os-only で `disk-guard: OK ... smart=ok` を 3 台で確認。UEFI Secure Boot で Calamares 導入、導入先は SB 有効で起動、署名付き shim・GRUB あり。
- `155b4ce` の ISO(CI 50075754326): BIOS で起動メニューの自動起動(IceWM)、LXQt の Calamares は American English・English (US) が初期値。導入先は BIOS で起動し、`locale.conf` に ru_RU なし、`/usr/lib/live`・calamares・live-boot なし、grub-pc だけ、失敗したユニットなし。

### マージ

- main へ `f29f446` としてマージ。

### 意図しない動作(見つけた分、すべて)

- 試験で、コンテナの電源を切ってしまった。
- `fc06d8d` で d-i の initrd の `/lib` が壊れた(`8090908` で修正)。
- os-only の glob の誤り、os-only が完了画面で止まる(`7492ff0`)。
- 489a764 の後、LXQt の Install アイコンと shim が消えた(`9d54421`)。
- d-i で SMART が動かなかった(`1abf2fd`・`bda67fb`)。
- Calamares の配列の初期値が UK(`0426fce`)。
- Calamares の導入先に ru_RU の書式と空の `usr/lib/live` が残った(`155b4ce`)。
- 未修正: Calamares が導入先の `locale.gen` に `en_US`・`ru_RU` を足す(生成されるだけで使わない)。SDDM のログイン画面の時刻が `20:22 PM` のように 24 時間表示に PM が付く。LXQt の Live で初回に電源管理の通知(No battery 等)が出る。

### 後始末

- 一時枝 `tmp/state-append-2026-12-17-2` は Mac 側で消す。
