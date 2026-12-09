import SwiftUI

struct PDFCompressApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = CompressionModel.shared

    var body: some Scene {
        Window("PDF Compress", id: "main") {
            ContentView()
                .environment(model)
        }
        .defaultSize(width: 440, height: 560)
        .commands {
            // Fichier > Ouvrir… (⌘O), à la place de « Nouveau », sans objet ici.
            CommandGroup(replacing: .newItem) {
                Button("Ouvrir…") { model.isImporting = true }
                    .keyboardShortcut("o")
            }
        }

        Settings {
            PreferencesView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Fichiers déposés sur l'icône de l'application (Dock, Finder) ou ouverts avec elle.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { CompressionModel.shared.add(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Une compression en cours est annulée proprement : l'original reste intact.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { CompressionModel.shared.stopBeforeQuit() }
    }
}
