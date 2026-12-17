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
        let args = CommandLine.arguments
        func arg(_ name: String) -> String? { args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }

        // --install-plugin <file.py|url>: install a qBittorrent plugin first.
        if let src = arg("--install-plugin") {
            let url = src.hasPrefix("http") ? URL(string: src)! : URL(fileURLWithPath: src)
            do {
                let p = try await engine.installPlugin(from: url)
                out("plugin installed: \(p.name) v\(p.pluginVersion ?? "?") categories=\(p.pluginCategories ?? []) site=\(p.pluginSite ?? "")")
            } catch { out("plugin install FAILED: \(error.localizedDescription)") }
        }
        if args.contains("--list-qbittorrent") {
            for q in engine.qBittorrentPlugins() { out("  qBittorrent plugin \(q.module) v\(q.version) installed=\(q.installed ?? "-")") }
        }
        if let modules = arg("--import-qbittorrent") {
            let errors = await engine.importFromQBittorrent(modules.split(separator: ",").map(String.init))
            out("import: \(errors.isEmpty ? "ok" : "\(errors)")")
            for p in engine.plugins { out("  \(p.name) [\(p.url)] v\(p.pluginVersion ?? "?") cats=\(p.pluginCategories ?? [])") }
        }
        // --only <id-prefix>: search just those sources (e.g. "plugin:").
        let savedEnabled = Dictionary(uniqueKeysWithValues: engine.providers.map { ($0.id, $0.enabled) })
        if let only = arg("--only") { for p in engine.providers { engine.setEnabled(p.id, p.id.hasPrefix(only)) } }
        defer { for (id, on) in savedEnabled { engine.setEnabled(id, on) } }

        out("route: \(SearchNetwork.currentRoute.map { "\($0)" } ?? "blocked")")
        let tab = engine.newTab()
        if let c = arg("--category").flatMap(SearchCategory.init(rawValue:)) { tab.category = c }
        let t0 = Date()
        tab.run(query)
        while tab.isSearching { try? await Task.sleep(for: .milliseconds(200)) }
        out("search '\(query)' → searched '\(tab.lastQuery)' (\(tab.category.rawValue)): \(tab.results.count) merged results in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
        for p in engine.providers where tab.states[p.id] != nil { out("  \(p.name): \(tab.states[p.id].map { "\($0)" } ?? "-")") }
        while tab.isCheckingDHT || tab.ai == .ranking { try? await Task.sleep(for: .milliseconds(500)) }
        out("ai: \(tab.ai)")
        let withDHT = tab.results.filter { $0.dhtPeers > 0 }.count
        let hashed = tab.results.filter { $0.infoHash != nil }.count
        out("dht: \(withDHT) of \(hashed) hashed results have live peers (\(model.server.dhtNodes) DHT nodes)")
        for r in tab.visibleResults(filter: "", library: []).prefix(8) {
            out(String(format: "  %6.1f  dht=%-4d seeds=%-4d %@  [%@]  %@", r.relevance, r.dhtPeers, r.seeders,
                       r.webSeeded ? "web" : "   ", r.sources.joined(separator: ","), r.name))
        }
        if let top = tab.results.first(where: { $0.magnet == nil && $0.torrentURL != nil }) {
            let m = await tab.magnet(for: top)
            out("magnet from .torrent (\(top.plugin.map { "plugin \($0)" } ?? "http")): \(m?.prefix(70) ?? "FAILED")")
        }
        engine.closeTab(tab.id)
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
