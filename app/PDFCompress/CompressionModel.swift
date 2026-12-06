import Foundation

/// File de compression de la fenêtre principale.
@MainActor
final class CompressionModel: ObservableObject {
    static let shared = CompressionModel()

    enum State {
        case pending
        case running
        case done(CompressionOutcome)
        case failed(String)
    }

    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        var state: State = .pending

        var isFinished: Bool {
            switch state {
            case .pending, .running: false
            case .done, .failed: true
            }
        }

        var outcome: CompressionOutcome? {
            if case .done(let o) = state { o } else { nil }
        }
    }

    @Published private(set) var items: [Item] = []

    /// Tailles cumulées des fichiers traités affichés dans la liste.
    var totalBefore: Int64 { items.compactMap(\.outcome).reduce(0) { $0 + $1.originalSize } }
    var totalAfter: Int64 { items.compactMap(\.outcome).reduce(0) { $0 + $1.newSize } }

    private var queue: [UUID] = []
    private var isRunning = false

    /// Ajoute des fichiers ou dossiers déposés ; la compression démarre aussitôt.
    /// Les dossiers sont parcourus hors du fil principal, pour ne pas figer la fenêtre.
    func add(_ urls: [URL]) {
        Task {
            let found = await Task.detached(priority: .userInitiated) { Engine.collectPDFs(from: urls) }.value
            enqueue(found)
        }
    }

    private func enqueue(_ urls: [URL]) {
        // Un fichier déjà en attente ou en cours n'est pas ajouté une seconde fois.
        var waiting = Set(items.filter { !$0.isFinished }.map(\.url.standardizedFileURL.path))
        for url in urls where waiting.insert(url.standardizedFileURL.path).inserted {
            let item = Item(url: url)
            items.insert(item, at: 0)
            queue.append(item.id)
        }
        guard !isRunning, !queue.isEmpty else { return }
        isRunning = true
        Task { await drain() }
    }

    func clear() {
        items.removeAll(where: \.isFinished)
    }

    // Le moteur traite un fichier à la fois : la file est vidée dans l'ordre.
    private func drain() async {
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard let url = items.first(where: { $0.id == id })?.url else { continue }
            setState(.running, for: id)
            do {
                let outcome = try await Engine.compressInBackground(url, settings: .load())
                setState(.done(outcome), for: id)
            } catch {
                setState(.failed(error.localizedDescription), for: id)
            }
        }
        isRunning = false
    }

    private func setState(_ state: State, for id: UUID) {
        if let i = items.firstIndex(where: { $0.id == id }) { items[i].state = state }
    }
}
