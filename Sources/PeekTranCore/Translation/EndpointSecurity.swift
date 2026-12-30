import Darwin
import Foundation

/// Which API endpoints may be reached over plain `http`.
///
/// Owner decision: unencrypted http is allowed only to this Mac and to private
/// networks; every other remote address must be `https`. "Private" means:
/// - loopback: `localhost`, `127.0.0.0/8`, `::1`;
/// - LAN: `10/8`, `172.16/12`, `192.168/16`, link-local `169.254/16` and
///   `fe80::/10`, unique-local `fc00::/7`, Bonjour `*.local`, and unqualified
///   host names (`mac-mini`) — which only resolve on a local network;
/// - Tailscale: `100.64.0.0/10` (CGNAT range Tailscale hands out) and
///   `*.ts.net` (MagicDNS), since remote access is meant to go through the
///   user's own tailnet, whose traffic is already WireGuard-encrypted.
///
/// The same rule is enforced in three places: Settings (clear error),
/// `OpenAICompatibleTranslator` (refuses before any request), and the app's
/// ATS configuration in `Scripts/Info.plist`.
public enum EndpointSecurity {
    /// Whether `host` (as in `URL.host`: no brackets, any case) is loopback or a private/Tailscale address.
    public static func isPrivateHost(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        guard !host.isEmpty else { return false }
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        if host.hasSuffix(".local") || host == "ts.net" || host.hasSuffix(".ts.net") { return true }

        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            let address = UInt32(bigEndian: v4.s_addr)
            return isIPv4(address, in: 0x7F00_0000, bits: 8)
                || isIPv4(address, in: 0x0A00_0000, bits: 8)
                || isIPv4(address, in: 0xAC10_0000, bits: 12)
                || isIPv4(address, in: 0xC0A8_0000, bits: 16)
                || isIPv4(address, in: 0xA9FE_0000, bits: 16)
                || isIPv4(address, in: 0x6440_0000, bits: 10) // 100.64.0.0/10
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            if bytes == [UInt8](repeating: 0, count: 15) + [1] { return true } // ::1
            if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0x80 { return true } // fe80::/10
            if bytes[0] & 0xFE == 0xFC { return true } // fc00::/7
            return false
        }
        // A bare name without any dot can only be resolved on the local network.
        return !host.contains(".")
    }

    private static func isIPv4(_ address: UInt32, in network: UInt32, bits: Int) -> Bool {
        let mask: UInt32 = bits == 0 ? 0 : ~UInt32(0) << UInt32(32 - bits)
        return address & mask == network & mask
    }

    /// Whether `url` may be requested: https anywhere, http only to a private host.
    public static func allows(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return url.host?.isEmpty == false
        case "http": return url.host.map(isPrivateHost) ?? false
        default: return false
        }
    }

    /// Whether a redirect may be followed to `url`: the same rule as a first
    /// request. ATS is wide open (see `Scripts/Info.plist`), so without this a
    /// server on the LAN could bounce the request, with its text and token,
    /// to plain http on the public internet.
    public static func allowsRedirect(to url: URL) -> Bool { allows(url) }

    /// Throws `TranslationError.insecureEndpoint` for plain http to a public host.
    public static func validate(_ url: URL) throws {
        if url.scheme?.lowercased() == "http", !(url.host.map(isPrivateHost) ?? false) {
            throw TranslationError.insecureEndpoint
        }
    }
}

extension EndpointSecurity {
    /// Whether a connection from `address` (a literal IP, as the socket reports
    /// it) may use the shared node: loopback, LAN or Tailscale only — the same
    /// networks plain http is allowed to. Names never qualify (a peer address is
    /// always numeric), and an IPv4-mapped IPv6 address counts as its IPv4.
    public static func isAllowedSource(_ address: String) -> Bool {
        var host = address.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        if host.lowercased().hasPrefix("::ffff:") { host = String(host.dropFirst(7)) }
        var v4 = in_addr()
        var v6 = in6_addr()
        guard inet_pton(AF_INET, host, &v4) == 1 || inet_pton(AF_INET6, host, &v6) == 1 else { return false }
        return isPrivateHost(host)
    }
}

/// Refuses redirects that `EndpointSecurity` would not allow as a first
/// request. A blocked redirect is not followed: the task completes with the
/// 3xx response itself (no body, nothing sent on), which callers report as an
/// insecure endpoint. Every `URLSession` that talks to a user-chosen or
/// shared-node address must use this delegate.
public final class EndpointRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public static let shared = EndpointRedirectGuard()

    /// A session with default configuration whose redirects are guarded.
    public static let session = URLSession(configuration: .default, delegate: shared, delegateQueue: nil)

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(request.url.map(EndpointSecurity.allowsRedirect(to:)) == true ? request : nil)
    }
}
