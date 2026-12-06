#!/usr/bin/env bash
# Compile la libgs embarquée dans l'application : même version et mêmes bibliothèques que le
# Ghostscript de Homebrew, mais réduite à ce dont la compression a besoin.
#   - Ressources (Init, polices, CMap, profils ICC) intégrées à la bibliothèque, compressées :
#     plus de dossier Contents/Resources/gs.
#   - Sans OCR (Tesseract, Leptonica, libarchive…), libtiff, libidn ni pilotes d'imprimante :
#     seuls les pilotes pdfwrite/ps2write sont compilés.
# Les PDF produits sont identiques à ceux du Ghostscript de Homebrew de même version
# (vérifié par scripts/compare-ghostscript.sh).
#
# Usage : scripts/build-ghostscript.sh dossier-de-sortie   → dossier-de-sortie/lib/libgs.dylib
# Prérequis : brew install pkgconf fontconfig freetype jbig2dec jpeg-turbo libpng little-cms2 openjpeg
#
# Pour changer de version : mettre à jour GS_VERSION, GS_TAG et GS_SHA256 (voir la formule
# Homebrew « ghostscript », qui sert de référence pour la comparaison).
set -euo pipefail

GS_VERSION="10.08.0"
GS_TAG="gs10080"
GS_SHA256="94943e3c4adb7115d132b3c28b913672f2e62e6a9d802f7e754e716b1634174a"

mkdir -p "$1/lib"
PREFIX="$(cd "$1" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

curl -fsSL --retry 3 -o "$WORK/ghostpdl.tar.xz" \
  "https://github.com/ArtifexSoftware/ghostpdl-downloads/releases/download/$GS_TAG/ghostpdl-$GS_VERSION.tar.xz"
echo "$GS_SHA256  $WORK/ghostpdl.tar.xz" | shasum -a 256 -c -
tar -xf "$WORK/ghostpdl.tar.xz" -C "$WORK"
cd "$WORK/ghostpdl-$GS_VERSION"

# Comme Homebrew : bibliothèques du système et de Homebrew plutôt que les copies fournies,
# pour obtenir exactement les mêmes résultats.
rm -rf expat freetype jbig2dec jpeg lcms2mt leptonica libpng openjpeg tesseract tiff zlib

BREW="$(brew --prefix)"
for dep in fontconfig freetype jbig2dec jpeg-turbo libpng little-cms2 openjpeg; do
  P="$(brew --prefix "$dep")"
  # CPATH/LIBRARY_PATH plutôt que CPPFLAGS/LDFLAGS : ils valent aussi pour les outils
  # auxiliaires compilés pendant le build (soobj/aux), qui ignorent CPPFLAGS.
  export CPATH="${CPATH:+$CPATH:}$P/include"
  export LIBRARY_PATH="${LIBRARY_PATH:+$LIBRARY_PATH:}$P/lib"
  export PKG_CONFIG_PATH="${PKG_CONFIG_PATH:-}:$P/lib/pkgconfig"
done
export PATH="$BREW/bin:$PATH"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"

./configure \
  --prefix="$PREFIX" \
  --disable-cups --disable-gtk --disable-dbus --without-x --without-versioned-path \
  --without-tesseract --without-libtiff --without-libidn --without-libpaper \
  --with-drivers=pdfwrite,ps2write,eps2write

make -j"$(sysctl -n hw.ncpu)" so

LIB="$(find sobin -name 'libgs.*.dylib' -type f | head -n 1)"
if [ -z "$LIB" ]; then
  echo "libgs introuvable après compilation" >&2
  exit 1
fi
cp "$LIB" "$PREFIX/lib/libgs.dylib"
install_name_tool -id "$PREFIX/lib/libgs.dylib" "$PREFIX/lib/libgs.dylib"
echo "libgs $GS_VERSION compilée : $(du -h "$PREFIX/lib/libgs.dylib" | cut -f1)"
otool -L "$PREFIX/lib/libgs.dylib"
