# Script de l'Action rapide « Compresser avec PDF Compress » (Automator ou Raccourcis, action
# « Exécuter un script shell », entrée transmise « comme arguments »).
# Il appelle le mode ligne de commande de l'application, avec les réglages de ses Préférences,
# puis affiche un message de fin : le résumé, suivi de la cause de chaque échec. Le script
# n'écrit rien en sortie : dans une Action rapide, le Finder enregistrerait ce texte dans un
# fichier à côté des PDF.
APP="/Applications/PDF Compress.app/Contents/MacOS/PDF Compress"
TITRE="Compression terminée"
if [ ! -x "$APP" ]; then
  TITRE="PDF Compress introuvable"
  MESSAGE="Installez PDF Compress dans le dossier Applications."
else
  ERREURS="$(mktemp)"
  SORTIE="$("$APP" --compress "$@" 2>"$ERREURS")"
  CODE=$?
  MESSAGE="$(printf '%s\n' "$SORTIE" | tail -n 1)"
  if [ -z "$MESSAGE" ]; then
    MESSAGE="PDF Compress s'est arrêté avant la fin (code $CODE)."
  fi
  if [ "$CODE" -ne 0 ]; then
    TITRE="Compression terminée avec des erreurs"
    DETAILS="$(head -n 10 "$ERREURS")"
    if [ -n "$DETAILS" ]; then
      MESSAGE="$MESSAGE

$DETAILS"
    fi
  fi
  rm -f "$ERREURS"
fi
osascript -e 'on run argv' -e 'display alert (item 1 of argv) message (item 2 of argv)' -e 'end run' "$TITRE" "$MESSAGE" > /dev/null
