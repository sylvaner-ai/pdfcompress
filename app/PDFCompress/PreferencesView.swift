import SwiftUI

struct PreferencesView: View {
    @AppStorage(CompressionSettings.presetKey) private var preset = Preset.balanced.rawValue
    @AppStorage(CompressionSettings.imageDPIKey) private var imageDPI = CompressionSettings.defaultImageDPI
    @AppStorage(CompressionSettings.jpegQualityKey) private var jpegQuality = CompressionSettings.defaultJPEGQuality
    @AppStorage(CompressionSettings.trashOriginalKey) private var trashOriginal = false
    @AppStorage(CompressionSettings.revealInFinderKey) private var revealInFinder = false

    private var effective: (dpi: Int, quality: Int) {
        CompressionSettings(preset: Preset(rawValue: preset) ?? .balanced, imageDPI: imageDPI, jpegQuality: jpegQuality).effective
    }

    var body: some View {
        Form {
            Section {
                Picker("Niveau", selection: $preset) {
                    ForEach(Preset.allCases) { Text($0.label).tag($0.rawValue) }
                }

                if preset == Preset.custom.rawValue {
                    LabeledContent("Résolution des images") {
                        HStack {
                            Slider(value: double($imageDPI), in: 50...600, step: 10)
                                .accessibilityLabel("Résolution des images")
                                .accessibilityValue("\(imageDPI) points par pouce")
                            Text("\(imageDPI) dpi")
                                .monospacedDigit()
                                .frame(minWidth: 56, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                    }
                    LabeledContent("Qualité JPEG") {
                        HStack {
                            Slider(value: double($jpegQuality), in: 10...100, step: 5)
                                .accessibilityLabel("Qualité JPEG")
                                .accessibilityValue("\(jpegQuality) sur 100")
                            Text("\(jpegQuality)")
                                .monospacedDigit()
                                .frame(minWidth: 56, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                    }
                } else {
                    let e = effective
                    LabeledContent("Réglages appliqués") {
                        Text("images à \(e.dpi) dpi, qualité JPEG \(e.quality)")
                    }
                }
            } header: {
                Text("Compression")
            } footer: {
                Text("Un fichier n'est remplacé que si le résultat est au moins 5 % plus léger.")
                    .foregroundStyle(.secondary)
            }

            Section("Fichiers") {
                Toggle("Placer l'original dans la Corbeille", isOn: $trashOriginal)
                    .help("L'original remplacé reste récupérable depuis la Corbeille.")
                Toggle("Afficher les fichiers dans le Finder après traitement", isOn: $revealInFinder)
            }

            Section {
                LabeledContent("Moteur", value: "Ghostscript \(Engine.version ?? "indisponible")")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func double(_ binding: Binding<Int>) -> Binding<Double> {
        Binding(get: { Double(binding.wrappedValue) }, set: { binding.wrappedValue = Int($0.rounded()) })
    }
}
