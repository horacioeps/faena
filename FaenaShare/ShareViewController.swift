import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// «Compartir → Faena»: creates a task with the shared text or link. If there's no network, saves it and the app creates
/// it when opened.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        Task { @MainActor in
            let initial = await sharedText()
            let host = UIHostingController(rootView: ShareView(text: initial) { [weak self] text in
                if let text { await self?.save(text) }
                self?.extensionContext?.completeRequest(returningItems: nil)
            })
            addChild(host)
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view)
            host.didMove(toParent: self)
        }
    }

    private func save(_ text: String) async {
        if await !AppGroup.createTask(text) { AppGroup.enqueue(text) }
    }

    /// Text and link of the shared item: «título [enlace](url)» or the text as is.
    private func sharedText() async -> String {
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        var title = items.first?.attributedContentText?.string ?? ""
        var url: URL?
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
               let u = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL {
                url = u
            } else if title.isEmpty, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                      let s = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                title = s
            }
        }
        title = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if let url { return title.isEmpty ? url.absoluteString : "\(title) [enlace](\(url.absoluteString))" }
        return title
    }
}

struct ShareView: View {
    @State var text: String
    let done: (String?) async -> Void
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nueva tarea", text: $text, axis: .vertical)
                    .lineLimit(2...8)
                Text("Va a la nota diaria de hoy (o a la nota de entrada).").font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("Faena")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { Task { await done(nil) } } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Añadir") {
                        saving = true
                        Task { await done(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
        }
    }
}
