import Foundation

// Avec --compress, l'exécutable compresse les fichiers indiqués puis quitte, sans interface
// (Action rapide du Finder). Avec --worker, il compresse un fichier pour la fenêtre
// (voir WorkerMode). Sinon, il lance l'application.
let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--compress") {
    exit(CommandLineMode.run(Array(arguments[(index + 1)...])))
}
if let index = arguments.firstIndex(of: "--worker") {
    exit(WorkerMode.run(Array(arguments[(index + 1)...])))
}
PDFCompressApp.main()
