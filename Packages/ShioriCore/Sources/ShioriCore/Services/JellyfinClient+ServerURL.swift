import CryptoKit
import Foundation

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

    /// `localhost`, single-label names (`nas`), local-network domains and addresses that are not routed publicly.
    static func isLocalOrPrivateHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        // Zone identifiers (`fe80::1%en0`) are not part of the address.
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 { return isPrivate(withUnsafeBytes(of: ipv4) { Array($0) }) }
        if inet_pton(AF_INET6, host, &ipv6) == 1 { return isPrivate(withUnsafeBytes(of: ipv6) { Array($0) }) }
        if host.hasSuffix(".") { host.removeLast() }
        if !host.contains("."), !host.contains(":") { return true }
        return [".local", ".lan", ".home", ".home.arpa", ".internal"].contains { host.hasSuffix($0) }
    }

    /// `address`: 4 or 16 bytes in network order.
    private static func isPrivate(_ address: [UInt8]) -> Bool {
        if address.count == 4 {
            return switch (address[0], address[1]) {
                case (10, _), (127, _), (172, 16 ... 31), (192, 168), (169, 254): true
                // Carrier-grade NAT, also used by VPN overlays such as Tailscale.
                case (100, 64 ... 127): true
                default: false
            }
        }
        // IPv4-mapped (`::ffff:192.168.1.10`)
        if address.prefix(12) == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF] { return isPrivate(Array(address.suffix(4))) }
        let isLoopback = address.dropLast().allSatisfy { $0 == 0 } && address.last == 1
        let isLinkLocal = address[0] == 0xFE && address[1] & 0xC0 == 0x80
        // `fc00::/7`, the IPv6 counterpart of the private IPv4 ranges.
        let isUniqueLocal = address[0] & 0xFE == 0xFC
        return isLoopback || isLinkLocal || isUniqueLocal
    }

    /// Identity of the server a login belongs to. Servers that report none get one derived from their URL, so signing in
    /// again finds the same library.
    static func resolvedServerId(authServerId: String?, publicInfoId: String?, serverURL: String) -> String {
        for candidate in [authServerId, publicInfoId] {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty { return trimmed }
        }
        return "url-\(shortDigest(of: JellyfinLibraryScope.normalizedURL(serverURL)))"
    }

    /// The first 64 bits of the SHA-256 digest as 16 hex characters.
    nonisolated static func shortDigest(of text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
