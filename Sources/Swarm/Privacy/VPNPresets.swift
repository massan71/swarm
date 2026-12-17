import Foundation

/// Ready-made settings for common VPN providers.
///
/// Two ways to route peer traffic through a VPN:
/// - `.socks5`: the provider runs SOCKS5 proxies meant for P2P. Only torrent traffic goes
///   through the VPN, and no VPN app has to be running.
/// - `.tunnel`: run the provider's app and bind the engine to its tunnel interface. If the
///   tunnel drops, the engine has no route, so nothing leaks (a kill switch).
///
/// Hostnames follow each provider's published setup guides at the time of writing; providers
/// rename servers, so each preset links its documentation.
struct VPNPreset: Identifiable, Hashable {
    enum Method: Hashable {
        case socks5(host: String, port: Int, servers: [String])
        case tunnel
    }

    let id: String
    let name: String
    let method: Method
    let credentialsNote: String
    let docs: URL?

    static let custom = "custom"

    static let all: [VPNPreset] = [
        VPNPreset(
            id: "nordvpn", name: "NordVPN",
            method: .socks5(host: "amsterdam.nl.socks.nordhold.net", port: 1080, servers: [
                "amsterdam.nl.socks.nordhold.net", "stockholm.se.socks.nordhold.net",
                "atlanta.us.socks.nordhold.net", "dallas.us.socks.nordhold.net",
                "los-angeles.us.socks.nordhold.net", "new-york.us.socks.nordhold.net",
            ]),
            credentialsNote: "Use your service credentials from Nord Account → NordVPN → Manual setup, not your email and password.",
            docs: URL(string: "https://support.nordvpn.com/")),
        VPNPreset(
            id: "pia", name: "Private Internet Access",
            method: .socks5(host: "proxy-nl.privateinternetaccess.com", port: 1080, servers: ["proxy-nl.privateinternetaccess.com"]),
            credentialsNote: "Generate a SOCKS5 username (starts with “x”) and password in the PIA Client Control Panel.",
            docs: URL(string: "https://helpdesk.privateinternetaccess.com/")),
        VPNPreset(
            id: "ipvanish", name: "IPVanish",
            method: .socks5(host: "ams.socks.ipvanish.com", port: 1080, servers: [
                "ams.socks.ipvanish.com", "lon.socks.ipvanish.com", "atl.socks.ipvanish.com",
                "lax.socks.ipvanish.com", "nyc.socks.ipvanish.com",
            ]),
            credentialsNote: "Generate SOCKS5 credentials in your IPVanish account under SOCKS5 Proxy.",
            docs: URL(string: "https://support.ipvanish.com/")),
        VPNPreset(
            id: "torguard", name: "TorGuard",
            method: .socks5(host: "proxy.torguard.org", port: 1080, servers: ["proxy.torguard.org"]),
            credentialsNote: "Use your TorGuard proxy/VPN username and password (ports 1080, 1085 or 1090).",
            docs: URL(string: "https://torguard.net/support/")),
        VPNPreset(
            id: "mullvad", name: "Mullvad",
            method: .socks5(host: "10.64.0.1", port: 1080, servers: ["10.64.0.1"]),
            credentialsNote: "Connect the Mullvad app (WireGuard) first; its SOCKS5 proxy at 10.64.0.1 needs no login and only works inside the tunnel.",
            docs: URL(string: "https://mullvad.net/en/help/socks5-proxy")),
        VPNPreset(id: "protonvpn", name: "Proton VPN", method: .tunnel,
                  credentialsNote: "Connect the Proton VPN app to a P2P server (marked with ⇄), then keep the interface on Automatic.",
                  docs: URL(string: "https://protonvpn.com/support/")),
        VPNPreset(id: "surfshark", name: "Surfshark", method: .tunnel,
                  credentialsNote: "Connect the Surfshark app first (P2P is allowed on all servers).",
                  docs: URL(string: "https://support.surfshark.com/")),
        VPNPreset(id: "expressvpn", name: "ExpressVPN", method: .tunnel,
                  credentialsNote: "Connect the ExpressVPN app first. ExpressVPN has no SOCKS5 proxy.",
                  docs: URL(string: "https://www.expressvpn.com/support/")),
        VPNPreset(id: "cyberghost", name: "CyberGhost", method: .tunnel,
                  credentialsNote: "Connect the CyberGhost app to a “For torrenting” server first.",
                  docs: URL(string: "https://support.cyberghostvpn.com/")),
        VPNPreset(id: "windscribe", name: "Windscribe", method: .tunnel,
                  credentialsNote: "Connect the Windscribe app first. P2P is allowed on most locations.",
                  docs: URL(string: "https://windscribe.com/support")),
        VPNPreset(id: "airvpn", name: "AirVPN", method: .tunnel,
                  credentialsNote: "Connect AirVPN (Eddie or WireGuard) first. Forward a port in the AirVPN client area and set it as Swarm’s listening port.",
                  docs: URL(string: "https://airvpn.org/faq/")),
    ]

    static func find(_ id: String) -> VPNPreset? { all.first { $0.id == id } }

    /// Proxy presets that refuse connections without the provider's service credentials.
    var needsLogin: Bool {
        if case .socks5 = method { return id != "mullvad" }
        return false
    }
}

extension NetworkInterface {
    /// Special `bindInterface` value: follow whichever VPN tunnel is up.
    static let automaticVPN = "auto-vpn"

    /// The active VPN tunnel: a tunnel interface holding a private IPv4 address.
    static func activeVPNTunnel() -> NetworkInterface? {
        all().first { iface in
            iface.isLikelyVPN && iface.addresses.contains { $0.contains(".") }
        }
    }
}
