# PDF Compress

Petite application macOS pour compresser des fichiers PDF par glisser-déposer, ou depuis le Finder avec une Action rapide.

- Déposez un ou plusieurs PDF (ou des dossiers) dans la fenêtre ou sur l'icône de l'application, ou choisissez-les avec **Fichier > Ouvrir…** (⌘O) : ils sont compressés **sur place**, sans copie ni question.
- L'avancement s'affiche page par page ; **Annuler** (ou Échap) arrête tout aussitôt, sans toucher aux originaux. Chaque fichier est traité dans un processus séparé : un plantage de Ghostscript ne ferme pas l'application.
- L'original n'est remplacé que si le résultat est au moins 5 % plus léger, ce qui évite de ré-encoder ses images pour un gain négligeable. Le remplacement passe par un fichier temporaire et un renommage atomique, l'original n'est donc jamais laissé à moitié écrit. Les étiquettes, commentaires et date de création du Finder sont conservés ; un alias symbolique reste un alias. Un PDF protégé par mot de passe est laissé intact. Le résultat est écrit physiquement sur le disque avant l'échange, et un fichier modifié pendant sa compression n'est pas remplacé.
- Niveau par défaut **Équilibré** (images à 150 dpi, qualité JPEG 70). Les préférences (⌘,) proposent Forte, Légère ou des réglages personnalisés, ainsi que deux options : placer l'original dans la Corbeille, et afficher les fichiers dans le Finder après traitement.
- Une Action rapide du Finder compresse les PDF sélectionnés sans ouvrir la fenêtre, avec les mêmes réglages.

L'interface est en SwiftUI ; le moteur, en Rust, pilote [Ghostscript](https://www.ghostscript.com/) en tant que bibliothèque, embarquée dans l'application : rien à installer.

## Installer

1. Ouvrez l'onglet **Actions** du dépôt, choisissez la dernière exécution réussie du workflow **Build** sur `main` et téléchargez l'artefact **PDF-Compress-macOS**.
2. Décompressez-le, ouvrez le `.dmg` et glissez **PDF Compress** dans **Applications**.

L'application cible les Mac à puce Apple sous macOS 14 ou plus récent. Elle est signée et notarisée lorsque les secrets décrits dans [docs/signature.md](docs/signature.md) sont configurés ; sinon, au premier lancement, faites **clic droit → Ouvrir**.

## Action rapide du Finder

Elle fonctionne sans signature Apple :

1. Ouvrez l'app **Raccourcis** et créez un raccourci nommé par exemple « Compresser avec PDF Compress ».
2. Dans son panneau d'informations (ⓘ), cochez **Utiliser comme action rapide** et **Finder**, et réglez l'entrée reçue sur **Fichiers PDF** et **Dossiers**.
3. Ajoutez l'action **Exécuter un script shell**, choisissez **Transmettre l'entrée : comme arguments**, et collez le contenu de [scripts/action-rapide.sh](scripts/action-rapide.sh).
4. Dans le Finder, sélectionnez des PDF ou des dossiers, puis clic droit → **Actions rapides** → votre raccourci. Un message « Compression terminée » résume le gain et indique la cause de chaque échec.

Le script appelle le mode ligne de commande de l'application, utilisable aussi dans le Terminal :
`"/Applications/PDF Compress.app/Contents/MacOS/PDF Compress" --compress fichier.pdf dossier…`

## Développer

Prérequis : Xcode 16 ou plus récent, Rust, `brew install ghostscript xcodegen dylibbundler pkgconf`.

```sh
cd engine && cargo test          # tests du moteur (Ghostscript requis)
cd app && xcodegen && open PDFCompress.xcodeproj
```

Xcode compile le moteur Rust avant l'application (`scripts/build-engine.sh`). En développement, l'application utilise la libgs de Homebrew.

Construire une version autonome (comme la CI) :

```sh
scripts/build-ghostscript.sh gs-dist   # libgs allégée : sans OCR, ressources intégrées (~5 min)
xcodebuild -project app/PDFCompress.xcodeproj -scheme PDFCompress -configuration Release -derivedDataPath app/build GS_LIB_DIR="$PWD/gs-dist/lib" build
APP="app/build/Build/Products/Release/PDF Compress.app"
scripts/bundle-ghostscript.sh "$APP"   # embarque libgs et ses dépendances, retire les symboles
scripts/check-bundle.sh "$APP"         # vérifie la compression sans Homebrew
scripts/compare-ghostscript.sh "$APP"  # PDF identiques à ceux du Ghostscript de Homebrew
scripts/package.sh "$APP" PDF-Compress.dmg
```

La version de Ghostscript est fixée dans `scripts/build-ghostscript.sh` : la mettre à jour quand Homebrew
en publie une nouvelle (la comparaison échoue tant que les deux versions diffèrent).

## Organisation

- `engine/` : moteur Rust (bibliothèque statique) et son interface C `include/pdfcompress.h`.
- `app/` : application SwiftUI, mode ligne de commande et projet XcodeGen (`project.yml`).
- `scripts/` : compilation du moteur, intégration de Ghostscript, signature et notarisation.
- `docs/signature.md` : configuration de la signature Developer ID.
