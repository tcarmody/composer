import SwiftUI

/// A publisher's own mark, from its site's `/favicon.ico`, with a globe until it loads or
/// when the site has none. Decorative: the name next to it carries the meaning.
struct FaviconView: View {
    let pageURL: String?
    var size: CGFloat = 14

    /// `https://<host>/favicon.ico` for a web page's URL.
    nonisolated static func iconURL(forPage page: String?) -> URL? {
        guard let page, let url = URL(string: page),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty else { return nil }
        return URL(string: "https://\(host)/favicon.ico")
    }

    var body: some View {
        AsyncImage(url: Self.iconURL(forPage: pageURL)) { phase in
            if let image = phase.image {
                image.resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.2))
            } else {
                Image(systemName: "globe").font(.system(size: size * 0.8)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
