import Foundation

/// Processus de compression lancé par la fenêtre pour un seul fichier :
///
///     PDF Compress --worker <niveau> <dpi> <qualité> <corbeille 0|1> fichier.pdf
///
/// Ghostscript tourne ainsi à l'écart de l'interface : un plantage ne ferme pas l'application,
/// « Annuler » arrête le processus aussitôt, et toute la mémoire est rendue à la fin.
/// Messages sur la sortie standard, une ligne chacun (lus par `CompressionJob`) :
///
///     progress <page> <total>
///     done <remplacé 0|1> <taille d'origine> <nouvelle taille>
///     error <message>
enum WorkerMode {
    static func run(_ arguments: [String]) -> Int32 {
        guard arguments.count == 5, let settings = CompressionSettings(arguments: Array(arguments.prefix(4))) else {
            send("error Arguments invalides.")
            return 2
        }
        let url = URL(fileURLWithPath: arguments[4])
        do {
            let o = try Engine.compress(url, settings: settings) { page, total in
                send("progress \(page) \(total)")
            }
            send("done \(o.replaced ? 1 : 0) \(o.originalSize) \(o.newSize)")
        } catch {
            send("error \(error.localizedDescription)")
        }
        return 0
    }

    private static func send(_ line: String) {
        let clean = line.replacingOccurrences(of: "\n", with: " ")
        FileHandle.standardOutput.write(Data((clean + "\n").utf8))
    }
}
