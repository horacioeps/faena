import SwiftUI

/// A task's cover art (AI drawing stored by the server). It's downloaded with the token and cached on the device: the
/// file name is its hash, so it never changes.
struct CoverImage: View {
    let file: String
    var side: CGFloat
    @State private var image: Image?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: side > 100 ? 10 : 6).fill(Color.white)
            if let image { image.resizable().scaledToFit() }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side > 100 ? 10 : 6))
        .overlay(RoundedRectangle(cornerRadius: side > 100 ? 10 : 6).strokeBorder(Color.secondary.opacity(0.25)))
        .task(id: file) { image = await CoverCache.shared.image(file) }
        .accessibilityHidden(true)
    }
}

actor CoverCache {
    static let shared = CoverCache()
    private var memory: [String: Image] = [:]

    private var dir: URL {
        let d = URL.cachesDirectory.appending(path: "Faena/caratulas")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func image(_ file: String) async -> Image? {
        if let i = memory[file] { return i }
        let local = dir.appending(path: file)
        var data = try? Data(contentsOf: local)
        if data == nil, let api = APIClient.fromSettings(), let got = try? await api.cover(file) {
            try? got.write(to: local, options: .atomic)
            data = got
        }
        guard let data, let i = Self.decode(data) else { return nil }
        memory[file] = i
        return i
    }

    private static func decode(_ data: Data) -> Image? {
        #if os(macOS)
        NSImage(data: data).map { Image(nsImage: $0) }
        #else
        UIImage(data: data).map { Image(uiImage: $0) }
        #endif
    }
}
