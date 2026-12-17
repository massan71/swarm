import Darwin
import Foundation

/// Privacy preferences for search (Tor) and peer traffic (proxy / VPN binding / anonymous mode).
struct PrivacySettings: Codable, Equatable {
    enum ProxyType: Int, Codable, CaseIterable, Identifiable {
        case none = 0, socks5 = 1, http = 2
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .none: "None"
            case .socks5: "SOCKS5"
            case .http: "HTTP"
            }
        }
    }

    var torForSearch = false
    var vpnPreset = ""              // VPNPreset.id, "custom" or ""
    var proxyType: ProxyType = .none
    var proxyHost = ""
    var proxyPort = 1080
    var proxyUsername = ""
    var bindInterface = ""          // e.g. "utun4", NetworkInterface.automaticVPN, or empty = all
    var anonymousMode = false
    /// Optional so settings saved before this option existed still decode.
    private var searchUsesProxy: Bool?

    /// Send search (sources, plugins, Ollama Cloud) through the peer proxy when Tor is off.
    var proxyForSearch: Bool {
        get { searchUsesProxy ?? true }
        set { searchUsesProxy = newValue }
    }

    private static let key = "privacySettings"

    /// The interface name to hand to the engine right now ("" = any).
    /// In automatic mode with no tunnel up this returns a name that doesn't exist, so the
    /// engine can't connect at all: a kill switch rather than a silent leak.
    var resolvedInterface: String {
        guard bindInterface == NetworkInterface.automaticVPN else { return bindInterface }
        return NetworkInterface.activeVPNTunnel()?.name ?? "vpn-down"
    }

    var protectsPeers: Bool { proxyType != .none || !bindInterface.isEmpty }

    static func load() -> PrivacySettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(PrivacySettings.self, from: data) else { return PrivacySettings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    var proxyPassword: String {
        get { SearchKeychain.get("peer-proxy") ?? "" }
        nonmutating set { SearchKeychain.set(newValue, account: "peer-proxy") }
    }
}

struct NetworkInterface: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let addresses: [String]

    /// Tunnel interfaces typically created by VPN apps.
    var isLikelyVPN: Bool {
        ["utun", "ipsec", "wg", "ppp", "tun", "tap"].contains { name.hasPrefix($0) }
    }

    /// Up interfaces with at least one routable address.
    static func all() -> [NetworkInterface] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var map: [String: [String]] = [:]
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            let flags = Int32(cur.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let sa = cur.pointee.ifa_addr else { continue }
            let family = Int32(sa.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let len = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let addr = String(cString: host)
            if addr.hasPrefix("fe80") { continue }   // link-local only
            map[String(cString: cur.pointee.ifa_name), default: []].append(addr)
        }
        return map.map { NetworkInterface(name: $0.key, addresses: $0.value) }
            .sorted { ($0.isLikelyVPN ? 0 : 1, $0.name) < ($1.isLikelyVPN ? 0 : 1, $1.name) }
    }

    static func exists(_ name: String) -> Bool { all().contains { $0.name == name } }
}
