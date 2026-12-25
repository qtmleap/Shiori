import Foundation

/// Events surfaced from the Jellyfin `/socket` WebSocket that matter to library syncing.
public enum JellyfinLibraryEvent: Equatable, Sendable {
    /// The WebSocket handshake completed.
    case connected
    /// The server reported that library content changed (items added, removed, or updated).
    case libraryChanged
}

/// A decoded Jellyfin WebSocket frame (`{"MessageType": ..., "Data": ...}`).
public enum JellyfinSocketMessage: Equatable, Sendable {
    case libraryChanged
    /// The server demands a `KeepAlive` reply; `timeout` is its inactivity limit in seconds when provided.
    case forceKeepAlive(timeout: TimeInterval?)
    case other

    public static func parse(_ text: String) -> JellyfinSocketMessage {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["MessageType"] as? String
        else {
            return .other
        }
        switch type {
            case "LibraryChanged":
                return .libraryChanged
            case "ForceKeepAlive":
                return .forceKeepAlive(timeout: (object["Data"] as? NSNumber)?.doubleValue)
            default:
                return .other
        }
    }

    /// Frame sent to the server to prove the client is alive.
    public static let keepAliveFrame = #"{"MessageType":"KeepAlive"}"#
}

/// Pure helpers for the Jellyfin WebSocket endpoint.
public enum JellyfinLibraryEventsEndpoint {
    /// `http(s)://host[:port][/base]` → `ws(s)://host[:port][/base]/socket`.
    ///
    /// Reverse-proxy sub-paths are preserved. Credentials (userinfo), query, and fragment are dropped so that no
    /// secret can end up in the URL — authentication travels in request headers only.
    public static func webSocketURL(serverURL: String) -> URL? {
        guard var components = URLComponents(string: serverURL),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty
        else {
            return nil
        }
        switch scheme {
            case "http": components.scheme = "ws"
            case "https": components.scheme = "wss"
            default: return nil
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        components.path = path + "/socket"
        components.user = nil
        components.password = nil
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Interval at which `KeepAlive` frames are sent, derived from the server's inactivity timeout.
    public static func keepAliveInterval(serverTimeout: TimeInterval?) -> TimeInterval {
        guard let serverTimeout, serverTimeout.isFinite, serverTimeout > 0 else { return 30 }
        return min(max(serverTimeout / 2, 5), 60)
    }
}
