import Foundation

/// Niveaux de compression (mêmes valeurs que `PCPreset` côté Rust).
enum Preset: Int, CaseIterable, Identifiable, Sendable {
    case strong = 0
    case balanced = 1
    case light = 2
    case custom = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .strong: "Forte"
        case .balanced: "Équilibrée"
        case .light: "Légère"
        case .custom: "Personnalisée"
        }
    }
}

/// Réglages de compression, mémorisés dans les préférences de l'application.
/// La fenêtre et le mode ligne de commande (Action rapide) lisent les mêmes valeurs.
struct CompressionSettings: Sendable {
    static let presetKey = "preset"
    static let imageDPIKey = "imageDpi"
    static let jpegQualityKey = "jpegQuality"
    static let trashOriginalKey = "trashOriginal"
    static let revealInFinderKey = "revealInFinder"

    /// Valeurs par défaut du mode personnalisé.
    static let defaultImageDPI = 150
    static let defaultJPEGQuality = 70

    var preset: Preset = .balanced
    var imageDPI = defaultImageDPI
    var jpegQuality = defaultJPEGQuality
    /// Garde l'original dans la Corbeille (récupérable) lorsqu'il est remplacé.
    var trashOriginal = false

    static func load(from defaults: UserDefaults = .standard) -> CompressionSettings {
        var s = CompressionSettings()
        if let raw = defaults.object(forKey: presetKey) as? Int, let p = Preset(rawValue: raw) { s.preset = p }
        if let dpi = defaults.object(forKey: imageDPIKey) as? Int { s.imageDPI = dpi }
        if let q = defaults.object(forKey: jpegQualityKey) as? Int { s.jpegQuality = q }
        s.trashOriginal = defaults.bool(forKey: trashOriginalKey)
        return s
    }

    /// Réglages transmis au processus de compression (voir `WorkerMode`).
    var arguments: [String] {
        [String(preset.rawValue), String(imageDPI), String(jpegQuality), trashOriginal ? "1" : "0"]
    }

    init(preset: Preset = .balanced, imageDPI: Int = defaultImageDPI, jpegQuality: Int = defaultJPEGQuality, trashOriginal: Bool = false) {
        self.preset = preset
        self.imageDPI = imageDPI
        self.jpegQuality = jpegQuality
        self.trashOriginal = trashOriginal
    }

    init?(arguments: [String]) {
        guard arguments.count == 4, let raw = Int(arguments[0]), let preset = Preset(rawValue: raw),
              let dpi = Int(arguments[1]), let quality = Int(arguments[2]) else { return nil }
        self.init(preset: preset, imageDPI: dpi, jpegQuality: quality, trashOriginal: arguments[3] == "1")
    }

    fileprivate var c: PCSettings {
        PCSettings(preset: UInt32(preset.rawValue), image_dpi: UInt32(clamping: imageDPI), jpeg_quality: UInt32(clamping: jpegQuality))
    }

    /// Résolution et qualité JPEG réellement appliquées.
    var effective: (dpi: Int, quality: Int) {
        var dpi: UInt32 = 0
        var quality: UInt32 = 0
        pc_effective_settings(c, &dpi, &quality)
        return (Int(dpi), Int(quality))
    }
}

struct CompressionOutcome: Sendable, Equatable {
    let originalSize: Int64
    let newSize: Int64
    /// Faux lorsque le fichier était déjà optimisé : l'original est alors laissé intact.
    let replaced: Bool
}

struct CompressionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Accès au moteur Rust.
enum Engine {
    /// Ressources de Ghostscript sur disque : présentes seulement avec la libgs de Homebrew.
    /// La libgs de l'application publiée (scripts/build-ghostscript.sh) les intègre.
    private static let resourceDirectory: String? = {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("gs", isDirectory: true),
              FileManager.default.fileExists(atPath: dir.path) else { return nil }
        return dir.path
    }()

    static let version: String? = {
        guard let s = pc_engine_version() else { return nil }
        defer { pc_string_free(s) }
        return String(cString: s)
    }()

    /// Reçoit l'avancement du moteur : page en cours et nombre total de pages (0 si inconnu).
    private final class ProgressBox {
        let report: (Int, Int) -> Void
        init(_ report: @escaping (Int, Int) -> Void) { self.report = report }
    }

    /// Compresse le PDF sur place. Bloquant : à appeler hors du fil principal.
    /// Avec `trashOriginal`, l'original remplacé est placé dans la Corbeille.
    static func compress(_ url: URL, settings: CompressionSettings, progress: ((Int, Int) -> Void)? = nil) throws -> CompressionOutcome {
        let backup = try settings.trashOriginal ? OriginalBackup(of: url) : nil
        do {
            let outcome = try compressOnly(url, settings: settings, progress: progress)
            backup?.finish(originalReplaced: outcome.replaced)
            return outcome
        } catch {
            backup?.finish(originalReplaced: false)
            throw error
        }
    }

    private static func compressOnly(_ url: URL, settings: CompressionSettings, progress: ((Int, Int) -> Void)?) throws -> CompressionOutcome {
        let box = progress.map(ProgressBox.init)
        let context = box.map { Unmanaged.passUnretained($0).toOpaque() }
        let report: PCProgressFn = { context, page, total in
            guard let context else { return }
            Unmanaged<ProgressBox>.fromOpaque(context).takeUnretainedValue().report(Int(page), Int(total))
        }
        let callback: PCProgressFn? = box == nil ? nil : report
        let out = withExtendedLifetime(box) {
            url.withUnsafeFileSystemRepresentation { path in
                if let dir = resourceDirectory {
                    return dir.withCString { pc_compress_in_place_with_progress(path, settings.c, $0, callback, context) }
                }
                return pc_compress_in_place_with_progress(path, settings.c, nil, callback, context)
            }
        }
        if let message = out.message {
            defer { pc_string_free(message) }
            throw CompressionError(message: String(cString: message))
        }
        if out.status != 0 {
            throw CompressionError(message: "Échec de la compression.")
        }
        return CompressionOutcome(originalSize: Int64(out.original_size), newSize: Int64(out.new_size), replaced: out.replaced)
    }

    /// Développe les éléments déposés : fichiers PDF et dossiers (parcourus récursivement,
    /// sans les éléments cachés), sans doublon.
    static func collectPDFs(from urls: [URL]) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        func add(_ url: URL) {
            guard url.pathExtension.lowercased() == "pdf", seen.insert(url.standardizedFileURL.path).inserted else { return }
            result.append(url)
        }
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            guard isDir.boolValue else { add(url); continue }
            let files = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])?
                .compactMap { $0 as? URL }
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending } ?? []
            files.forEach(add)
        }
        return result
    }

}

extension Int64 {
    var formattedFileSize: String { formatted(.byteCount(style: .file)) }
}
