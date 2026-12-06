#!/usr/bin/env bash
# Vérifie que la libgs embarquée (scripts/build-ghostscript.sh) produit les mêmes PDF que le
# Ghostscript de Homebrew de même version, utilisé comme dans les versions précédentes de
# l'application (ressources copiées sur disque et passées avec -I).
# Les PDF de test (engine/tests/make_corpus.py) sont compressés aux trois niveaux, puis comparés
# objet par objet (engine/tests/same_pdf.py).
# Usage : scripts/compare-ghostscript.sh "chemin/vers/PDF Compress.app"
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$(cd "$1" && pwd)"
FRAMEWORKS="$APP/Contents/Frameworks"
BREW="$(brew --prefix)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

ENGINE="$ROOT/engine/target/aarch64-apple-darwin/release/libpdfcompress_engine.a"
LIBGS_APP="$(find "$FRAMEWORKS" -name 'libgs*.dylib' | head -n 1)"
LIBGS_BREW="$BREW/lib/libgs.dylib"

# Référence : libgs de Homebrew, ressources disposées comme dans l'ancienne application.
PREFIX="$(brew --prefix ghostscript)"
INIT_FILE="$(find -L "$PREFIX/" -name gs_init.ps -path '*/Resource/Init/*' | head -n 1)"
VERSION_DIR="$(dirname "$(dirname "$(dirname "$INIT_FILE")")")"
mkdir -p "$WORK/ref-resources"
cp -RL "$VERSION_DIR/Resource" "$WORK/ref-resources/"
for d in lib iccprofiles; do
  if [ -d "$VERSION_DIR/$d" ]; then cp -RL "$VERSION_DIR/$d" "$WORK/ref-resources/"; fi
done
clang -I "$ROOT/engine/include" "$ROOT/engine/tests/compress_all.c" "$ENGINE" "$LIBGS_BREW" -o "$WORK/ref"

# Nouvelle version : la libgs embarquée, retrouvée par le même chemin que l'application.
mkdir -p "$WORK/app/MacOS"
ln -s "$FRAMEWORKS" "$WORK/app/Frameworks"
clang -I "$ROOT/engine/include" "$ROOT/engine/tests/compress_all.c" "$ENGINE" "$LIBGS_APP" \
  -o "$WORK/app/MacOS/new"

python3 -I "$ROOT/engine/tests/make_corpus.py" "$WORK/corpus"
# PDF produit par Ghostscript lui-même (image encodée en JPEG), en plus du corpus.
gs -q -sDEVICE=pdfwrite -dNOPAUSE -dBATCH -sOutputFile="$WORK/corpus/jpeg.pdf" "$ROOT/engine/tests/fixtures/sample.ps"

REF_VERSION="$("$WORK/ref" 1 - | head -n 1)"
NEW_VERSION="$("$WORK/app/MacOS/new" 1 - | head -n 1)"
echo "Référence (Homebrew) : $REF_VERSION ; application : $NEW_VERSION"
if [ "$REF_VERSION" != "$NEW_VERSION" ]; then
  echo "::error::Homebrew fournit $REF_VERSION, l'application embarque $NEW_VERSION : mettre à jour GS_VERSION dans scripts/build-ghostscript.sh pour pouvoir comparer."
  exit 1
fi

STATUS=0
COUNT=0
for preset in 0 1 2; do
  for side in ref new; do
    rm -rf "$WORK/$side-$preset"
    cp -R "$WORK/corpus" "$WORK/$side-$preset"
  done
  "$WORK/ref" "$preset" "$WORK/ref-resources" "$WORK/ref-$preset"/*.pdf > /dev/null
  "$WORK/app/MacOS/new" "$preset" - "$WORK/new-$preset"/*.pdf > /dev/null
  for f in "$WORK/corpus"/*.pdf; do
    name="$(basename "$f")"
    COUNT=$((COUNT + 1))
    if ! python3 -I "$ROOT/engine/tests/same_pdf.py" "$WORK/ref-$preset/$name" "$WORK/new-$preset/$name"; then
      echo "::error::Résultat différent : $name (niveau $preset)"
      STATUS=1
    fi
  done
done

if [ "$STATUS" -eq 0 ]; then
  echo "::notice::PDF identiques à ceux du Ghostscript de Homebrew : $COUNT comparaisons ($(ls "$WORK/corpus" | wc -l | tr -d ' ') PDF × 3 niveaux)"
fi
exit "$STATUS"
