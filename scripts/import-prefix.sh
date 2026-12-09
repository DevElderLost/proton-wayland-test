#!/usr/bin/env bash
# Pasang prefixPack bawaan dari zip (isi: proton-10.0/prefixPack.txz, proton-11.0/prefixPack.txz)
# ke prefix/ di repo ini, supaya build .wcp Proton 10/11 tidak perlu URL prefixPack.
# Pakai:  scripts/import-prefix.sh prefix_proton_11_dan_10.zip
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ZIP="${1:?pakai: scripts/import-prefix.sh <file.zip>}"
[ -f "$ZIP" ] || { echo "zip tidak ditemukan: $ZIP" >&2; exit 1; }
mkdir -p "$ROOT/prefix"
unzip -o -q "$ZIP" -d "$ROOT/prefix"
for v in 10.0 11.0; do
  f="$ROOT/prefix/proton-$v/prefixPack.txz"
  [ -f "$f" ] || { echo "prefix/proton-$v/prefixPack.txz tidak ada di zip" >&2; exit 1; }
  tar -tJf "$f" >/dev/null || { echo "prefixPack proton-$v rusak" >&2; exit 1; }
  echo "OK $f ($(du -h "$f" | cut -f1))"
done
echo "Selesai. Jalankan: git add prefix && git commit -m 'prefix: prefixPack bawaan Proton 10/11'"
