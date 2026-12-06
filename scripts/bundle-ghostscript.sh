#!/usr/bin/env bash
# Embarque Ghostscript dans l'application construite : libgs et ses dépendances dans
# Contents/Frameworks, puis retire les symboles de débogage et signe (ad hoc).
# Avec la libgs de scripts/build-ghostscript.sh, les ressources PostScript (Init, polices,
# profils ICC) sont intégrées à la bibliothèque. Avec celle de Homebrew (développement),
# elles sont copiées dans Contents/Resources/gs.
# Usage : scripts/bundle-ghostscript.sh "chemin/vers/PDF Compress.app"
# Prérequis : brew install dylibbundler (et ghostscript pour la libgs de Homebrew)
set -euo pipefail

APP="$1"
BIN="$APP/Contents/MacOS/PDF Compress"
FRAMEWORKS="$APP/Contents/Frameworks"
DEST="$APP/Contents/Resources/gs"
BREW="$(brew --prefix)"

rm -rf "$DEST"
mkdir -p "$FRAMEWORKS"

# Copie libgs dans Contents/Frameworks et y fait pointer l'exécutable. dylibbundler n'est pas
# appliqué à l'exécutable lui-même : il réécrirait ses LC_RPATH Swift en doublon, ce que dyld refuse.
LIBGS_REF="$(otool -L "$BIN" | awk '/libgs\./ {print $1; exit}')"
if [ -z "$LIBGS_REF" ]; then
  echo "L'exécutable n'est pas lié à libgs" >&2
  exit 1
fi
LIBGS_NAME="$(basename "$(realpath "$LIBGS_REF")")"

# Ressources sur disque uniquement pour la libgs de Homebrew (compilée sans ressources intégrées).
# On part de gs_init.ps pour ne pas dépendre de l'organisation exacte du paquet Homebrew.
case "$(realpath "$LIBGS_REF")" in
  "$BREW"/* | /opt/homebrew/* | /usr/local/*)
    PREFIX="$(brew --prefix ghostscript)"
    INIT_FILE="$(find -L "$PREFIX/" -name gs_init.ps -path '*/Resource/Init/*' | head -n 1)"
    if [ -z "$INIT_FILE" ]; then
      echo "gs_init.ps introuvable dans $PREFIX" >&2
      exit 1
    fi
    RESOURCE_DIR="$(dirname "$(dirname "$INIT_FILE")")"
    VERSION_DIR="$(dirname "$RESOURCE_DIR")"
    echo "Ressources Ghostscript : $VERSION_DIR"
    mkdir -p "$DEST"
    cp -RL "$RESOURCE_DIR" "$DEST/Resource"
    for d in lib iccprofiles; do
      if [ -d "$VERSION_DIR/$d" ]; then cp -RL "$VERSION_DIR/$d" "$DEST/"; fi
    done
    ;;
  *) echo "Ressources Ghostscript intégrées à $LIBGS_NAME" ;;
esac
cp -fL "$LIBGS_REF" "$FRAMEWORKS/$LIBGS_NAME"
chmod u+w "$FRAMEWORKS/$LIBGS_NAME"
install_name_tool -id "@executable_path/../Frameworks/$LIBGS_NAME" "$FRAMEWORKS/$LIBGS_NAME"
install_name_tool -change "$LIBGS_REF" "@executable_path/../Frameworks/$LIBGS_NAME" "$BIN"

# Copie les dépendances de libgs et réécrit leurs chemins relativement à l'exécutable.
dylibbundler -of -b -x "$FRAMEWORKS/$LIBGS_NAME" -d "$FRAMEWORKS" -p "@executable_path/../Frameworks/" -s "$BREW/lib" -s "$(dirname "$(realpath "$LIBGS_REF")")"

# Symboles de débogage inutiles à l'exécution (environ 1 Mo). strip invalide les signatures :
# elles sont refaites juste après.
strip -x "$BIN" "$FRAMEWORKS"/*.dylib

# Signature ad hoc provisoire (obligatoire sur puce Apple) ; la signature Developer ID la remplace.
codesign --force --sign - "$FRAMEWORKS"/*.dylib
codesign --force --sign - "$APP"

echo "Ghostscript embarqué : $(du -sh "$FRAMEWORKS" | cut -f1) de bibliothèques ($(ls "$FRAMEWORKS" | wc -l | tr -d ' ') fichiers)"
if [ -d "$DEST" ]; then echo "Ressources sur disque : $(du -sh "$DEST" | cut -f1)"; fi
echo "Application : $(du -sh "$APP" | cut -f1)"
