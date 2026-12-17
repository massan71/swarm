import AppKit
import Foundation

/// `Swarm --selftest-search "<query>" [--tor]`: runs a real search through every built-in source,
/// waits for DHT swarm checks, prints a report and quits. Used for headless testing.
@MainActor
enum SearchSelfTest {
    /// This process's listening TCP sockets and UDP sockets (via lsof).
    static func sockets() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-nP", "-a", "-p", String(ProcessInfo.processInfo.processIdentifier), "-iTCP", "-sTCP:LISTEN"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try? p.run()
        p.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let lines = text.split(separator: "\n").dropFirst().map { "    " + ($0.split(separator: " ").suffix(2).joined(separator: " ")) }
        return lines.isEmpty ? "    (no listening sockets)" : lines.joined(separator: "\n")
    }

    static func run(_ query: String, viaTor: Bool) async {
        let model = AppModel.shared
        func out(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
        if viaTor {
            model.updatePrivacy { $0.torForSearch = true }
            let t0 = Date()
            let ok = await model.tor.waitUntilReady()
            out("tor: \(ok ? "ready" : "FAILED \(model.tor.state)") in \(Int(Date().timeIntervalSince(t0)))s, socks port \(model.tor.socksPort)")
        }
        let engine = model.searchEngine
        let t0 = Date()
        engine.run(query)
        while engine.isSearching { try? await Task.sleep(for: .milliseconds(200)) }
        out("search '\(query)': \(engine.results.count) merged results in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
        for p in engine.providers { out("  \(p.name): \(engine.states[p.id].map { "\($0)" } ?? "-")") }
        while engine.isCheckingDHT { try? await Task.sleep(for: .milliseconds(500)) }
        let withDHT = engine.results.filter { $0.dhtPeers > 0 }.count
        let hashed = engine.results.filter { $0.infoHash != nil }.count
        out("dht: \(withDHT) of \(hashed) hashed results have live peers (\(model.server.dhtNodes) DHT nodes)")
        for r in engine.visibleResults(filter: "", library: []).prefix(8) {
            out(String(format: "  %6.1f  dht=%-4d seeds=%-4d %@  [%@]  %@", r.relevance, r.dhtPeers, r.seeders,
                       r.webSeeded ? "web" : "   ", r.sources.joined(separator: ","), r.name))
        }
        if let top = engine.results.first(where: { $0.magnet == nil && $0.torrentURL != nil }) {
            let m = await engine.magnet(for: top)
            out("magnet from .torrent: \(m?.prefix(70) ?? "FAILED")")
        }
        if viaTor { model.updatePrivacy { $0.torForSearch = false } }
        if CommandLine.arguments.contains("--killswitch") {
            let before = model.server.connectionStatus
            let saved = model.privacy
            model.updatePrivacy { $0.bindInterface = NetworkInterface.automaticVPN }
            out("killswitch on; tunnel: \(NetworkInterface.activeVPNTunnel()?.name ?? "none"); status: \(model.peerPrivacyStatus?.text ?? "-")")
            try? await Task.sleep(for: .seconds(4))
            await model.refresh()
            out("connection before: \(before), after: \(model.server.connectionStatus); engine error: \(model.lastError ?? "none")")
            out("sockets while blocked:\n" + sockets())
            model.updatePrivacy { $0 = saved }
            try? await Task.sleep(for: .seconds(3))
            await model.refresh()
            out("restored: \(model.server.connectionStatus), privacy status: \(model.peerPrivacyStatus?.text ?? "none")")
            out("sockets after restore:\n" + sockets())
        }
        NSApp.terminate(nil)
    }
}
