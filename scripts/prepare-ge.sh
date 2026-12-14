#!/usr/bin/env bash
# Siapkan source Wine GE-Proton: Valve wine + wine-staging + patch GE (bagian Wine dari protonprep).
# Pakai: prepare-ge.sh <folder-tujuan>
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
DEST="$1"; GE="$WORK/ge-proton"; PREP=patches/protonprep-valve-staging.sh
# commit Valve yang di-revert oleh protonprep (butuh induknya -> depth 2)
GE_REVERT=e813ca5771658b00875924ab88d525322e50d39f

command -v autoreconf >/dev/null || die "autoreconf tidak ada (apt: autoconf)"
log "Clone GE-Proton $GE_REF"
rm -rf "$GE" "$DEST"
git clone --depth 1 --branch "$GE_REF" "$GE_REPO" "$GE"
git -C "$GE" submodule update --init --depth 1 wine wine-staging
git -C "$GE/wine" fetch --depth 2 origin "$GE_REVERT"

# Ambil hanya bagian yang menyentuh Wine (DXVK, vkd3d-proton, lsteamclient dll tidak dibutuhkan)
{ sed -n '/^# patch functions/,/^### (1) PREP/p' "$GE/$PREP"
  sed -n '/pushd wineopenxr$/,/popd$/p' "$GE/$PREP"
  sed -n '/^### (2) WINE PATCHING/,$p' "$GE/$PREP"
} > "$GE/wine-prep.sh"
grep -q 'pushd wine$' "$GE/wine-prep.sh" || die "struktur $PREP berubah di $GE_REF"

log "Terapkan patch Wine GE (log: $WORK/ge-prep.log)"
( cd "$GE" && bash wine-prep.sh ) > "$WORK/ge-prep.log" 2>&1 || { tail -n 40 "$WORK/ge-prep.log"; die "patch GE gagal"; }
if grep -n -E 'FAILED|hunks? ignored|can.t find file|^fatal:|^error:' "$WORK/ge-prep.log"; then die "ada patch GE yang tidak masuk, lihat $WORK/ge-prep.log"; fi
[ -x "$GE/wine/configure" ] || die "configure tidak terbentuk (autoreconf gagal)"

mkdir -p "$(dirname "$DEST")"
mv "$GE/wine" "$DEST"
rm -f "$DEST/.git"
find "$DEST" -name '*.orig' -delete
git -C "$DEST" init -q
git -C "$DEST" add -A
git -C "$DEST" -c user.name=build -c user.email=build@localhost commit -q -m "$GE_REF wine"
