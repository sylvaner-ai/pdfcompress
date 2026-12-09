import AppKit
import Observation
import SwiftUI

/// File de compression de la fenêtre principale. Les fichiers sont traités un par un, chacun
/// dans un processus séparé (`CompressionJob`) : l'interface reste fluide et « Annuler »
/// agit immédiatement.
@MainActor
@Observable
final class CompressionModel {
    static let shared = CompressionModel()

    enum State: Equatable {
        case pending
        /// `total` vaut 0 tant que le nombre de pages est inconnu.
        case running(page: Int, total: Int)
        case done(CompressionOutcome)
        case failed(String)
        case cancelled
    }

    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        var state: State = .pending

        var isFinished: Bool {
            switch state {
            case .pending, .running: false
            case .done, .failed, .cancelled: true
            }
        }

        var outcome: CompressionOutcome? {
            if case .done(let o) = state { o } else { nil }
        }

        /// Avancement de ce fichier, de 0 à 1 ; nul s'il est inconnu.
        var fraction: Double? {
            switch state {
            case .pending: 0
            case .running(let page, let total): total > 0 ? Double(page) / Double(total) : nil
            case .done, .failed, .cancelled: 1
            }
        }
    }

    private(set) var items: [Item] = []
    /// Ouverture du sélecteur de fichiers (bouton ou menu Fichier > Ouvrir…).
    var isImporting = false

    private var queue: [UUID] = []
    private var current: (id: UUID, job: CompressionJob)?
    private var isDraining = false
    /// Fichiers du lot en cours (depuis le dernier moment où la file était vide).
    private var batch: [UUID] = []
    private var replacedInBatch: [URL] = []

    var isRunning: Bool { isDraining }

    // MARK: - Avancement et résultat

    /// Avancement global du lot, de 0 à 1.
    var overallProgress: Double {
        let batchItems = items.filter { batch.contains($0.id) }
        guard !batchItems.isEmpty else { return 0 }
        return batchItems.reduce(0) { $0 + ($1.fraction ?? 0) } / Double(batchItems.count)
    }

    /// Rang du fichier en cours et taille du lot, par exemple (2, 5).
    var batchPosition: (current: Int, total: Int) {
        let batchItems = items.filter { batch.contains($0.id) }
        let finished = batchItems.filter(\.isFinished).count
        return (min(finished + 1, batchItems.count), batchItems.count)
    }

    /// Tailles cumulées des fichiers traités affichés dans la liste.
    var totalBefore: Int64 { items.compactMap(\.outcome).reduce(0) { $0 + $1.originalSize } }
    var totalAfter: Int64 { items.compactMap(\.outcome).reduce(0) { $0 + $1.newSize } }

    /// Gain total, par exemple « −62 % • 4,2 Mo économisés » ; nul si rien n'a été allégé.
    var savingsSummary: String? {
        let saved = totalBefore - totalAfter
        guard totalBefore > 0, saved > 0 else { return nil }
        return "\(Self.percent(saved: saved, of: totalBefore)) • \(saved.formattedFileSize) économisés"
    }

    static func percent(saved: Int64, of original: Int64) -> String {
        let pct = Int((Double(saved) / Double(original) * 100).rounded())
        return pct > 0 ? "−\(pct) %" : "−<1 %"
    }

    // MARK: - Actions

    /// Ajoute des fichiers ou dossiers déposés ; la compression démarre aussitôt.
    /// Les dossiers sont parcourus hors du fil principal, pour ne pas figer la fenêtre.
    func add(_ urls: [URL]) {
        Task {
            let found = await Task.detached(priority: .userInitiated) { Engine.collectPDFs(from: urls) }.value
            enqueue(found)
        }
    }

    private func enqueue(_ urls: [URL]) {
        if !isDraining {
            batch.removeAll()
            replacedInBatch.removeAll()
        }
        // Un fichier déjà en attente ou en cours n'est pas ajouté une seconde fois.
        var waiting = Set(items.filter { !$0.isFinished }.map(\.url.standardizedFileURL.path))
        var added: [Item] = []
        for url in urls where waiting.insert(url.standardizedFileURL.path).inserted {
            added.append(Item(url: url))
        }
        guard !added.isEmpty else { return }
        withAnimation(.snappy) { items.insert(contentsOf: added.reversed(), at: 0) }
        queue.append(contentsOf: added.map(\.id))
        batch.append(contentsOf: added.map(\.id))
        guard !isDraining else { return }
        isDraining = true
        Task { await drain() }
    }

    /// Annule un fichier : retiré de la file s'il attend, arrêté s'il est en cours.
    func cancel(_ id: UUID) {
        if let current, current.id == id {
            current.job.cancel()
        } else if let index = queue.firstIndex(of: id) {
            queue.remove(at: index)
            setState(.cancelled, for: id)
        }
    }

    /// Annule tout le lot : le fichier en cours et ceux qui attendent.
    func cancelAll() {
        for id in queue { setState(.cancelled, for: id) }
        queue.removeAll()
        current?.job.cancel()
    }

    /// À la fermeture de l'application : arrête la compression en cours et attend son arrêt,
    /// pour ne laisser aucun fichier temporaire.
    func stopBeforeQuit() {
        queue.removeAll()
        current?.job.cancelAndWait()
    }

    func clear() {
        withAnimation(.snappy) { items.removeAll(where: \.isFinished) }
    }

    // MARK: - File

    private func drain() async {
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard let url = items.first(where: { $0.id == id })?.url else { continue }
            let job = CompressionJob(url: url, settings: .load())
            current = (id, job)
            setState(.running(page: 0, total: 0), for: id)
            do {
                let outcome = try await job.run { page, total in
                    Task { @MainActor in self.updateProgress(page: page, total: total, for: id) }
                }
                setState(.done(outcome), for: id)
                if outcome.replaced { replacedInBatch.append(url) }
            } catch is CancellationError {
                setState(.cancelled, for: id)
            } catch {
                setState(.failed(error.localizedDescription), for: id)
            }
            current = nil
        }
        isDraining = false
        finishBatch()
    }

    private func finishBatch() {
        defer { replacedInBatch.removeAll() }
        // VoiceOver annonce la fin du lot.
        AccessibilityNotification.Announcement("Compression terminée. \(savingsSummary ?? "")").post()
        guard !replacedInBatch.isEmpty, UserDefaults.standard.bool(forKey: CompressionSettings.revealInFinderKey) else { return }
        NSWorkspace.shared.activateFileViewerSelecting(replacedInBatch)
    }

    private func updateProgress(page: Int, total: Int, for id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }), case .running = items[i].state else { return }
        items[i].state = .running(page: page, total: total)
    }

    private func setState(_ state: State, for id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.snappy) { items[i].state = state }
    }
}
