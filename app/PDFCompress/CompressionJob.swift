import Foundation

/// Compression d'un fichier dans un processus séparé (`WorkerMode`), lancé depuis la fenêtre.
/// Un seul à la fois : `CompressionModel` les exécute l'un après l'autre.
final class CompressionJob: @unchecked Sendable {
    let url: URL
    private let settings: CompressionSettings
    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false

    init(url: URL, settings: CompressionSettings) {
        self.url = url
        self.settings = settings
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// Lance la compression et attend sa fin. `progress(page, total)` est appelé hors du fil
    /// principal. Lève `CancellationError` après `cancel()`.
    func run(progress: @escaping @Sendable (Int, Int) -> Void) async throws -> CompressionOutcome {
        guard let executable = Bundle.main.executableURL else {
            throw CompressionError(message: "Application introuvable.")
        }
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = ["--worker"] + settings.arguments + [url.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try process.run()
        }

        var result: Result<CompressionOutcome, Error>?
        for try await line in pipe.fileHandleForReading.bytes.lines {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard let kind = parts.first else { continue }
            let rest = parts.count > 1 ? parts[1] : ""
            switch kind {
            case "progress":
                let n = rest.split(separator: " ").compactMap { Int($0) }
                if n.count == 2 { progress(n[0], n[1]) }
            case "done":
                let n = rest.split(separator: " ").compactMap { Int64($0) }
                if n.count == 3 {
                    result = .success(CompressionOutcome(originalSize: n[1], newSize: n[2], replaced: n[0] == 1))
                }
            case "error":
                result = .failure(CompressionError(message: rest))
            default:
                break
            }
        }
        process.waitUntilExit()

        if let result { return try result.get() }
        removeTemporaryFiles()
        if isCancelled { throw CancellationError() }
        throw CompressionError(message: "Ghostscript s'est arrêté de façon inattendue. Le fichier d'origine est intact.")
    }

    /// Arrête la compression aussitôt. L'original n'est pas touché : seul le fichier
    /// temporaire est abandonné, puis supprimé.
    func cancel() {
        lock.withLock {
            cancelled = true
            guard process.isRunning else { return }
            process.terminate()
            let pid = process.processIdentifier
            // Filet de sécurité si le processus ne s'arrête pas de lui-même.
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    /// Annule et attend l'arrêt effectif (à la fermeture de l'application).
    func cancelAndWait() {
        cancel()
        if process.processIdentifier != 0 { process.waitUntilExit() }
        removeTemporaryFiles()
    }

    /// Fichiers temporaires du processus arrêté (`.pdfcompress-<pid>-<n>.tmp`, voir le moteur).
    private func removeTemporaryFiles() {
        let pid = process.processIdentifier
        guard pid != 0 else { return }
        let fm = FileManager.default
        let folder = url.resolvingSymlinksInPath().deletingLastPathComponent()
        let prefix = ".pdfcompress-\(pid)-"
        let names = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".tmp") {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
