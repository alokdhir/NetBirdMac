// The management server's address, as people type it and as the daemon wants it.
import Foundation

public enum ServerAddress {
    /// NetBird Cloud, which a new profile starts with.
    public static let cloud = "https://api.netbird.io:443"

    public static func isCloud(_ url: String) -> Bool {
        URL(string: url)?.host()?.lowercased() == "api.netbird.io"
    }

    /// What was typed as a URL the daemon accepts: https unless it says
    /// otherwise. Nil if it isn't an address.
    public static func normalize(_ typed: String) -> String? {
        let s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(where: \.isWhitespace),
              let url = URL(string: s.contains("://") ? s : "https://" + s),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host(), !host.isEmpty
        else { return nil }
        return url.absoluteString
    }
}
