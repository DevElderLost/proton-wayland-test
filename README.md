# proton-arm64ec-wcp

Build **Proton 9/10/11** (Android bionic, mode **arm64ec** atau **biasa**/x86_64 untuk 10/11) + **winewayland.drv**, hasilnya paket **.wcp**
yang bisa dipasang di Winlator bionic / turunannya (Cmod, Ludashi, dll).

## Pakai di Codespace

```bash
./build.sh --version 11.0-2 --code 1
# opsi: --ref <branch|tag|sha>  --repo <url>  --sdk 28|35  --compression zstd|xz
#       --series 9|10|11  --mode arm64ec|biasa
#       --prefix-pack <url|path>  --no-x11  --skip-setup
```

Hasil: `out/proton-<versi>-arm64ec.<ekstensi>` + `.sha256`.

Format keluaran diatur dengan `--format` / `OUTPUT_FORMAT` (atau input `output_format` di workflow):

| Nilai | Hasil |
|---|---|
| `wcp` (default) | `.wcp` lengkap dengan `profile.json` dan `prefixPack.txz` |
| `tar.xz` / `tar.zst` | arsip polos `bin/ lib/ share/`, tanpa prefixPack dan tanpa `profile.json` |
| `all` atau `wcp,tar.zst` | beberapa format sekaligus |

Atau lewat GitHub Actions: tab **Actions → Build Proton arm64ec (.wcp) → Run workflow**
(versi, versionCode, source repo/ref, SDK, kompresi bisa diisi dari form).

## Seri, mode, dan prefix bawaan

| Seri | Branch default (`DevElderLost/proton-wine-test`) | Patch | Mode | prefixPack |
|---|---|---|---|---|
| 9 | `proton_9.0_arm64ec_add_steam` | `patches/proton-9` | arm64ec | `prefix/proton-9.0/prefixPack.txz` |
| 10 | `proton_10.0` | `patches/proton-10` | arm64ec / biasa | `prefix/proton-10.0/prefixPack.txz` |
| 11 | `proton_11.0-3` | `patches/proton-11` | arm64ec / biasa | `prefix/proton-11.0/prefixPack.txz` |

- `--mode biasa` = Wine x86_64 + i386 untuk Android (dijalankan lewat Box64/FEX), nama paket `proton-<versi>-x86_64`.
- Seri dibaca dari `--series`, kalau kosong dari `SOURCE_REF`, lalu dari awalan versi (`10.0-4` -> 10).
- prefixPack bawaan dipasang sekali: `scripts/import-prefix.sh prefix_proton_11_dan_10.zip`, lalu commit folder `prefix/`.
  `PREFIX_PACK_SOURCE` yang diisi tetap menang atas prefixPack bawaan.

## Source GE-Proton

```bash
./build.sh --source ge --ge-ref GE-Proton11-18 --version 11.0-18 --code 1
```

Di Actions: pilih `source_flavor = ge`. Patch tambahan diambil dari `patches/ge-proton-11/`.
`wineopenxr`, `winepipewire` dan `lsteamclient` tidak dibangun. Patch 0015/0016 (winewayland) dari set
`proton-11` tidak dipakai karena tidak cocok dengan winewayland GE.

## Mengatur versi

| Variabel | Fungsi |
|---|---|
| `PROTON_VERSION` | label versi di nama file & `versionName` (`<versi>-arm64ec`) |
| `VERSION_CODE` | `versionCode` integer di `profile.json` |
| `SOURCE_REPO` / `SOURCE_REF` | source Wine/Proton yang dibangun (versi *sebenarnya* ditentukan di sini) |

Default ada di `config/build.env`; bisa di-override lewat env, argumen `build.sh`, atau input workflow.

## Catatan penting

- `SOURCE_REPO` **harus fork yang sudah punya patch Android/bionic** (default: `DevElderLost/proton-wine-test`).
  Valve Proton asli tidak bisa langsung dikompilasi untuk bionic. Patch tambahan milikmu: taruh `.patch`
  di folder `patches/`, otomatis di-apply ke source.
- `winewayland.drv` butuh `libwayland-client`, `libxkbcommon`, `libffi`: dibangun otomatis oleh
  `scripts/build-deps.sh` dan dimasukkan ke `lib/` di dalam .wcp. Data keymap ikut di `share/X11/xkb`
  (set `XKB_CONFIG_ROOT=<wcp>/share/X11/xkb` bila perlu).
- `winex11.drv` tetap dibangun (`ENABLE_X11=1`) karena Winlator bionic memakai X server.
- `prefixPack.txz` tidak bisa dibuat di host x86 (butuh menjalankan Wine). Proton 9/10/11 memakai prefixPack bawaan repo; untuk mengganti, isi `PREFIX_PACK_SOURCE`
  dengan URL `prefixPack.txz` atau `.wcp` Proton lain yang sudah punya.
- Audio: `winealsa.drv` dan `winepulse.drv` dibangun (`ENABLE_AUDIO=1`) memakai header host (`libasound2-dev`,
  `libpulse-dev`) dan stub link. `libasound.so.2` / `libpulse.so.0` bionic harus ada di imagefs Winlator saat runtime
  (tidak dibundel). Pilih driver lewat registry `HKCU\Software\Wine\Drivers` nilai `Audio` (`alsa` / `pulse`).
