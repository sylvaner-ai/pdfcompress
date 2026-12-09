import SwiftUI

/// Une ligne de la liste : nom du fichier, état, avancement et résultat.
struct FileRow: View {
    let item: CompressionModel.Item
    let cancel: () -> Void

    private var name: String { item.url.lastPathComponent }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if case .running = item.state {
                    if let fraction = item.fraction {
                        ProgressView(value: fraction)
                            .controlSize(.small)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                    }
                }
            }
            Spacer(minLength: 8)
            status
            if !item.isFinished {
                Button("Annuler", systemImage: "xmark.circle.fill", action: cancel)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Annuler")
            }
        }
        .padding(.vertical, 3)
        .help(item.url.path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(spokenState)")
        .accessibilityActions {
            if !item.isFinished {
                Button("Annuler", action: cancel)
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch item.state {
        case .pending:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .running(let page, let total):
            if total > 0 {
                Text("\(Int((Double(page) / Double(total) * 100).rounded())) %")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        case .done(let o) where o.replaced:
            HStack(spacing: 4) {
                Text(CompressionModel.percent(saved: o.originalSize - o.newSize, of: o.originalSize))
                    .monospacedDigit()
                    .fontWeight(.semibold)
                Image(systemName: "checkmark.circle.fill")
                    .transition(.symbolEffect(.appear))
            }
            .foregroundStyle(.green)
        case .done:
            Image(systemName: "checkmark.circle")
                .foregroundStyle(.secondary)
                .transition(.symbolEffect(.appear))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .transition(.symbolEffect(.appear))
        case .cancelled:
            Image(systemName: "xmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private var detail: String {
        switch item.state {
        case .pending: "En attente…"
        case .running(let page, let total): total > 0 ? "Page \(page) sur \(total)" : "Analyse du document…"
        case .done(let o) where o.replaced:
            "\(o.originalSize.formattedFileSize) → \(o.newSize.formattedFileSize) • \((o.originalSize - o.newSize).formattedFileSize) économisés"
        case .done: "Déjà optimisé, fichier inchangé"
        case .failed(let message): message
        case .cancelled: "Annulé, fichier intact"
        }
    }

    /// Description lue par VoiceOver.
    private var spokenState: String {
        switch item.state {
        case .pending: "en attente"
        case .running(let page, let total): total > 0 ? "compression, page \(page) sur \(total)" : "compression en cours"
        case .done(let o) where o.replaced:
            "compressé, \(o.originalSize.formattedFileSize) devenus \(o.newSize.formattedFileSize), \((o.originalSize - o.newSize).formattedFileSize) économisés"
        case .done: "déjà optimisé, fichier inchangé"
        case .failed(let message): "échec : \(message)"
        case .cancelled: "annulé, fichier intact"
        }
    }
}
