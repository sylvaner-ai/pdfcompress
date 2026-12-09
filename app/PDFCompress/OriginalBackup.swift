import Foundation

/// Copie de l'original, prise avant la compression quand l'option « Placer l'original dans
/// la Corbeille » est active. Sur APFS, la copie est un clone : instantanée, sans espace
/// disque supplémentaire tant que l'original n'est pas remplacé.
struct OriginalBackup {
    private let copy: URL

    /// Clone l'original dans un dossier temporaire du même volume (condition pour pouvoir
    /// ensuite le placer dans la Corbeille de ce volume).
    init(of url: URL) throws {
        let fm = FileManager.default
        let source = url.resolvingSymlinksInPath()
        do {
            let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: source, create: true)
            copy = folder.appendingPathComponent(source.lastPathComponent)
            try fm.copyItem(at: source, to: copy)
        } catch {
            throw CompressionError(message: "Impossible de conserver l'original : le fichier n'a pas été compressé.")
        }
    }

    /// Place la copie dans la Corbeille si l'original a été remplacé, sinon la supprime.
    func finish(originalReplaced: Bool) {
        let fm = FileManager.default
        if originalReplaced {
            try? fm.trashItem(at: copy, resultingItemURL: nil)
        }
        try? fm.removeItem(at: copy.deletingLastPathComponent())
    }
}
