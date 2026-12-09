import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(CompressionModel.self) private var model
    @State private var isTargeted = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            DropZone(isTargeted: isTargeted, isCompact: !model.items.isEmpty) {
                model.isImporting = true
            }
            if !model.items.isEmpty {
                List(model.items) { item in
                    FileRow(item: item) { model.cancel(item.id) }
                }
                .listStyle(.inset)
                Divider()
                FooterBar()
            }
        }
        .frame(minWidth: 380, minHeight: 440)
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return !urls.isEmpty
        } isTargeted: { isTargeted = $0 }
        .fileImporter(isPresented: $model.isImporting, allowedContentTypes: [.pdf, .folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.add(urls) }
        }
    }
}
