import SwiftUI

/// Zone de dépôt : matériau translucide, icône animée au survol d'un glisser-déposer.
struct DropZone: View {
    let isTargeted: Bool
    /// Vrai quand la liste des fichiers est affichée : la zone se fait plus discrète.
    let isCompact: Bool
    let choose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 14, style: .continuous) }

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: isTargeted ? "arrow.down.doc.fill" : "arrow.down.doc")
                .font(.system(size: isCompact ? 30 : 44, weight: .light))
                .foregroundStyle(isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: isTargeted)
                .accessibilityHidden(true)
            Text(isTargeted ? "Relâchez pour compresser" : "Déposez vos PDF ici")
                .font(.headline)
            Text("Ils sont compressés sur place, sans copie.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Choisir des fichiers…", action: choose)
                .buttonStyle(.link)
                .accessibilityHint("Ouvre une fenêtre pour sélectionner des PDF ou des dossiers.")
        }
        .multilineTextAlignment(.center)
        .padding()
        .frame(maxWidth: .infinity, minHeight: isCompact ? 150 : 300)
        .frame(maxHeight: isCompact ? 150 : .infinity)
        .background(.ultraThinMaterial, in: shape)
        .overlay {
            shape.strokeBorder(
                isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: isTargeted ? [] : [6, 4])
            )
        }
        .scaleEffect(isTargeted && !reduceMotion ? 1.015 : 1)
        .animation(.snappy, value: isTargeted)
        .animation(.snappy, value: isCompact)
        .padding(16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zone de dépôt des PDF")
        .accessibilityHint("Déposez des PDF ou des dossiers : ils sont compressés sur place.")
    }
}
