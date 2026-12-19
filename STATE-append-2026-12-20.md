## 2026-12-19〜20 気になる点 7 件の反映

Noah の回答(2026-12-19): 起動の既定は Live (icewm) のまま、Live の配列は US、locale.gen の余分は消す、ログイン画面の時刻は直す、電源管理の通知は電池のある機器だけ、外した推奨は説明のうえ A の 6 つだけ戻す、mdadm.conf に ARRAY 行を足す。

### 変更(work/matapad-layers)

- `3701173`: Live の起動引数を `keyboard-layouts=us`、d-i の preseed の `xkb-keymap` も `us` にした(「配列は US」に合わせて導入先にも当てた)。`kbd-toggle` で JIS に切り替えられる。
- `e87b472`: set-locale が `/etc/locale.gen` の `en_GB`・`en_DK`・`LANG` の言語以外を注記にし、外した物があれば `--keep-existing` なしで `locale-gen` を流す(Calamares が足す `en_US`・`ru_RU` を消す)。
- `d19538b`: SDDM の debian-elarun の時刻 `HH:mm AP`(「20:22 PM」)を `yyyy-MM-dd(ddd) HH:mm` にした。テーマのパッケージを更新すると戻る。
- `7798642`: LXQt の電源管理を `bootkit-powermanagement` から起こす。電池(周辺機器の電池を除く)が無ければ、初回の確認を済ませた設定(電池の監視なし)を先に書き、初回の通知と「No battery!」を出さない。
- `a3e79bc`: mataPad の finish-install(`08bootkit-matapad`)が `mdadm-arrays` で導入先の `mdadm.conf` に ARRAY 行を書く(古い行は置き換える)。
- `2a27ab2`: diag 層に推奨から `bash-completion`・`os-prober`・`zip`・`lrzsz`・`patch`・署名付き GRUB・`shim-signed`・`mokutil` を戻した。

### QEMU(CI 50506281627 の ISO)

- d-i の mataPad(BIOS、3 台): `mdadm.conf` と initramfs に ARRAY 行、配列 us、`locale.gen` は `en_DK`・`en_GB` だけ、systemd は running。
- Calamares(BIOS): LXQt の Live は US 配列で通知なし。導入先のログイン画面は `2026-12-20(Sun) 02:25`、ログイン後も通知なし、`locale.gen` は `en_DK`・`en_GB` だけ、戻した道具あり。

### マージ

- main へ `61e3604` としてマージ。

### 意図しない動作(見つけた分)

- BIOS の Calamares 導入先に `mokutil` が残る(UEFI 用の道具、未修正)。
- d-i の導入の記録に、層のコピーで `getfattr: Operation not supported` が出る(以前から、未修正)。

### 後始末

- 一時枝 `tmp/state-append-2026-12-19` は Mac 側で消す。
