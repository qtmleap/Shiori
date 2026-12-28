import CryptoKit
import Foundation
import JellyfinSDK

extension JellyfinClient {
    // MARK: - Server URL

    /// Trims the input and adds a missing scheme: `http` for hosts on the local network (which rarely have a
    /// certificate), `https` for everything else. An explicit scheme is kept.
    public static func normalizeServerURL(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowercased = trimmed.lowercased()
        if !lowercased.hasPrefix("http://"), !lowercased.hasPrefix("https://") {
            guard let host = URL(string: "http://\(trimmed)")?.host, !host.isEmpty else { return nil }
            trimmed = "\(isLocalOrPrivateHost(host) ? "http" : "https")://\(trimmed)"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let url = URL(string: trimmed), url.host != nil else { return nil }
        return trimmed
    }

    /// The `https` address of the server at `serverURL`, when its endpoint `path` was answered by `answerURL` over TLS on
    /// the same host. `nil` when it was not, or the answer came from somewhere that does not end in `path`.
    static func upgradedServerURL(_ serverURL: String, answeredBy answerURL: URL?, path: [String]) -> String? {
        guard let answerURL, SameOriginPolicy.isHTTPSUpgrade(from: URL(string: serverURL), to: answerURL),
              answerURL.pathComponents.suffix(path.count).map({ $0.lowercased() }) == path.map({ $0.lowercased() })
        else {
            return nil
        }
        let base = path.reduce(answerURL) { url, _ in url.deletingLastPathComponent() }
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.query = nil
        components.fragment = nil
        return components.url.flatMap { normalizeServerURL($0.absoluteString) }
    }

    /// Hosts that can only be reached from the local network, a VPN or this device. The SDK's rule, which the sign-in
    /// screen follows too: a public host is never tried without TLS unless the user typed `http://`.
    static func isLocalOrPrivateHost(_ host: String) -> Bool {
        JellyfinServerURL.isLocalOrPrivateHost(host)
    }

    /// Identity of the server a login belongs to. Servers that report none get one derived from their URL, so signing in
    /// again finds the same library.
    static func resolvedServerId(authServerId: String?, publicInfoId: String?, serverURL: String) -> String {
        for candidate in [authServerId, publicInfoId] {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "url-\(shortDigest(of: JellyfinLibraryScope.normalizedURL(serverURL)))"
    }

    /// The first 64 bits of the SHA-256 digest as 16 hex characters.
    nonisolated static func shortDigest(of text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
