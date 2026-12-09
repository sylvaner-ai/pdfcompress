import SwiftUI

/// Barre du bas : avancement global et « Annuler » pendant le traitement, gain total ensuite.
struct FooterBar: View {
    @Environment(CompressionModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            if model.isRunning {
                let position = model.batchPosition
                let progress = model.overallProgress
                VStack(alignment: .leading, spacing: 4) {
                    Text("Fichier \(position.current) sur \(position.total)")
                        .monospacedDigit()
                    ProgressView(value: progress)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Avancement global")
                .accessibilityValue("Fichier \(position.current) sur \(position.total), \(Int((progress * 100).rounded())) pour cent")
                Button("Annuler", role: .cancel) { model.cancelAll() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityHint("Arrête la compression. Les fichiers non traités restent intacts.")
            } else {
                if let summary = model.savingsSummary {
                    Label {
                        Text(summary)
                            .monospacedDigit()
                            .fontWeight(.medium)
                    } icon: {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.green)
                    }
                    .symbolEffect(.bounce, value: summary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Gain total : \(summary)")
                }
                Spacer()
                Button("Effacer la liste") { model.clear() }
                    .buttonStyle(.link)
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
