import AppKit
import Foundation
import SwiftUI
import TorrentKit
import UserNotifications

@Observable @MainActor
final class AppModel {
    static let shared = AppModel()

    enum Phase: Equatable {
        case starting
        case running
        case failed(String)
    }

    /// ~/Library/Application Support/Swarm, or $SWARM_DATA_DIR (used by headless tests to stay off real data).
    nonisolated static var stateDirectory: URL {
        if let dir = ProcessInfo.processInfo.environment["SWARM_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "Swarm", directoryHint: .isDirectory)
    }

    // Engine
    var phase: Phase = .starting
    private(set) var session: TKSession?
    private(set) var prefs = EnginePreferences.load()
    private var library = LibraryStore.load()

    // Data
    private(set) var torrents: [String: Torrent] = [:]
    private(set) var server = ServerState()
    var categories: [String] { library.categories }
    var tags: [String] { library.tags }
    var defaultSavePath: String { prefs.savePath }

    // Search & privacy
    let searchEngine = SearchEngine()
    let tor = TorManager()
    private(set) var privacy = PrivacySettings.load()
    @ObservationIgnored private var appliedInterface: String?
    @ObservationIgnored private var interfaceUp = true

    // UI state
    var sidebar: SidebarItem? = .status(.all)
    var search = ""
    var selection: Set<String> = []
    var sortOrder = [KeyPathComparator(\Torrent.addedOn, order: .reverse)]
    var showInspector = true
    var showAddSheet = false
    var addSheetPrefill = ""
    var pendingRemoval: Set<String>? = nil
    var lastError: String?

    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var queuedOpens: [URL] = []
    @ObservationIgnored private var hasSnapshot = false

    // MARK: - Engine lifecycle

    func start() {
        guard session == nil else { return }
        do {
            try FileManager.default.createDirectory(at: Self.stateDirectory, withIntermediateDirectories: true)
            let s = try TKSession(stateDirectory: Self.stateDirectory.appending(path: "Engine").path, settings: engineSettings())
            appliedInterface = privacy.resolvedInterface
            applySearchRoute()
            if privacy.torForSearch { tor.start() }
            s.errorHandler = { message in
                Task { @MainActor in AppModel.shared.lastError = message }
            }
            session = s
            phase = .running
            requestNotificationPermission()
            startPolling()
            let queued = queuedOpens
            queuedOpens.removeAll()
            queued.forEach(open)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Saves resume data and stops the engine. Called on quit.
    func shutdown() {
        pollTask?.cancel()
        tor.stop()
        library.save()
        searchEngine.saveTabs()
        session?.shutdown()
        session = nil
    }

    func updatePreferences(_ change: (inout EnginePreferences) -> Void) {
        var p = prefs
        change(&p)
        guard p != prefs else { return }
        prefs = p
        p.save()
        session?.apply(engineSettings())
        server.altSpeedEnabled = p.altSpeedEnabled
    }

    /// Engine preferences plus the privacy layer (proxy, interface binding, anonymous mode).
    private func engineSettings() -> TKSettings {
        let s = prefs.sessionSettings
        let pv = privacy
        s.proxyType = pv.proxyType.rawValue
        s.proxyHost = pv.proxyHost
        s.proxyPort = pv.proxyPort
        s.proxyUsername = pv.proxyUsername
        s.proxyPassword = pv.proxyType == .none ? "" : pv.proxyPassword
        s.anonymousMode = pv.anonymousMode
        s.networkInterface = pv.resolvedInterface
        return s
    }

    func updatePrivacy(_ change: (inout PrivacySettings) -> Void) {
        var p = privacy
        change(&p)
        guard p != privacy else { return }
        let torChanged = p.torForSearch != privacy.torForSearch
        privacy = p
        p.save()
        applySearchRoute()
        if torChanged { p.torForSearch ? tor.start() : tor.stop() }
        appliedInterface = p.resolvedInterface
        session?.apply(engineSettings())
    }

    /// Re-applies settings after a password change (stored in the keychain, not in `privacy`).
    func reapplyPrivacy() {
        applySearchRoute()
        session?.apply(engineSettings())
    }

    /// Search follows the peer settings: Tor if chosen, else the VPN proxy, and nothing at all while
    /// the kill switch is holding transfers (so a dropped VPN can't expose searches either).
    private func applySearchRoute() {
        let pv = privacy
        SearchNetwork.setTorRequired(pv.torForSearch)
        if pv.proxyType != .none && pv.proxyForSearch && !pv.proxyHost.isEmpty {
            SearchNetwork.setProxy(SearchProxy(kind: pv.proxyType == .http ? .http : .socks5, host: pv.proxyHost,
                                               port: pv.proxyPort, username: pv.proxyUsername, password: pv.proxyPassword))
        } else {
            SearchNetwork.setProxy(nil)
        }
        let iface = pv.resolvedInterface
        let down = !iface.isEmpty && !NetworkInterface.exists(iface)
        SearchNetwork.setBlocked(down ? "The VPN is down, so search is paused along with transfers. Reconnect the VPN, or turn on Tor for search." : nil)
    }

    /// Follow the VPN as it comes and goes: rebind the engine (automatic mode) and pause or resume search.
    private func checkVPNInterface() {
        guard !privacy.bindInterface.isEmpty else { return }
        let now = privacy.resolvedInterface
        let up = NetworkInterface.exists(now)
        if now != appliedInterface || up != interfaceUp {
            let rebind = now != appliedInterface
            appliedInterface = now
            interfaceUp = up
            applySearchRoute()
            if rebind { session?.apply(engineSettings()) }
        }
    }

    /// Short description of how peer traffic is protected, for the status bar.
    var peerPrivacyStatus: (text: String, ok: Bool)? {
        let pv = privacy
        if pv.bindInterface == NetworkInterface.automaticVPN {
            if let t = NetworkInterface.activeVPNTunnel() { return ("VPN: \(t.name)", true) }
            return ("VPN down: transfers paused", false)
        }
        if !pv.bindInterface.isEmpty {
            return NetworkInterface.exists(pv.bindInterface) ? ("Bound to \(pv.bindInterface)", true) : ("\(pv.bindInterface) down: transfers paused", false)
        }
        if pv.proxyType != .none {
            let preset = VPNPreset.find(pv.vpnPreset)
            let name = preset?.name ?? pv.proxyType.title
            if preset?.needsLogin == true && pv.proxyUsername.isEmpty {
                return ("\(name): enter login. Transfers blocked", false)
            }
            if server.connectionStatus == "disconnected" {
                return ("Proxy: \(name), not connecting", false)
            }
            return ("Proxy: \(name)", true)
        }
        return nil
    }

    // MARK: - Polling

    private func startPolling() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                self?.checkVPNInterface()
                if let self, self.server.dhtNodes >= 20 { self.searchEngine.dhtBecameAvailable() }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Runs a blocking engine call off the main thread.
    nonisolated func engine<T>(_ work: @escaping @Sendable (TKSession) -> T) async -> T? {
        guard let s = await session else { return nil }
        return await Task.detached(priority: .userInitiated) { work(s) }.value
    }

    func refresh() async {
        guard let (list, stats) = await engine({ ($0.torrents(), $0.stats()) }) else { return }
        var next: [String: Torrent] = [:]
        var finished: [Torrent] = []
        for st in list {
            let t = Torrent(st, meta: library.meta[st.infoHash])
            if hasSnapshot, let old = torrents[t.id], old.progress < 1, t.progress >= 1 { finished.append(t) }
            next[t.id] = t
        }
        torrents = next
        selection.formIntersection(next.keys)
        hasSnapshot = true

        var s = ServerState()
        s.dlSpeed = next.values.reduce(0) { $0 + $1.dlspeed }
        s.upSpeed = next.values.reduce(0) { $0 + $1.upspeed }
        s.dlSession = stats.sessionDownloaded
        s.upSession = stats.sessionUploaded
        s.dlLimit = Int64(prefs.effectiveDownloadLimit) * 1024
        s.upLimit = Int64(prefs.effectiveUploadLimit) * 1024
        s.dhtNodes = Int(stats.dhtNodes)
        s.connectionStatus = stats.hasIncomingConnections ? "connected" : (stats.dhtNodes > 0 || s.dlSpeed > 0 ? "firewalled" : "disconnected")
        s.altSpeedEnabled = prefs.altSpeedEnabled
        let values = try? URL(fileURLWithPath: prefs.savePath).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        s.freeSpace = values?.volumeAvailableCapacityForImportantUsage ?? -1
        server = s

        enforceRatioLimit()
        for t in finished { notifyFinished(t) }
        updateDockBadge()
    }

    private func enforceRatioLimit() {
        guard prefs.stopAtRatio else { return }
        let done = torrents.values.filter { $0.isComplete && !$0.isStopped && $0.ratio >= prefs.maxRatio }.map(\.id)
        if !done.isEmpty { stop(Set(done)) }
    }

    // MARK: - Derived

    var visibleTorrents: [Torrent] {
        var list = Array(torrents.values)
        switch sidebar {
        case .status(let f): list = list.filter(f.matches)
        case .category(let c): list = list.filter { $0.category == c }
        case .tag(let tag): list = list.filter { $0.tags.contains(tag) }
        case .search: break
        case nil: break
        }
        let q = search.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(q) } }
        return list.sorted(using: sortOrder)
    }

    func count(for item: SidebarItem) -> Int {
        switch item {
        case .status(let f): torrents.values.filter(f.matches).count
        case .category(let c): torrents.values.filter { $0.category == c }.count
        case .tag(let t): torrents.values.filter { $0.tags.contains(t) }.count
        case .search: 0
        }
    }

    // MARK: - Actions

    private func act(_ work: @escaping @Sendable (TKSession) -> Void) {
        Task {
            await engine(work)
            await refresh()
        }
    }

    func start(_ ids: Set<String>) { let h = Array(ids); act { $0.startTorrents(h) } }
    func stop(_ ids: Set<String>) { let h = Array(ids); act { $0.stopTorrents(h) } }
    func startAll() { start(Set(torrents.keys)) }
    func stopAll() { stop(Set(torrents.keys)) }
    func forceStart(_ ids: Set<String>) { let h = Array(ids); act { $0.forceStartTorrents(h) } }
    func recheck(_ ids: Set<String>) { let h = Array(ids); act { $0.recheckTorrents(h) } }
    func reannounce(_ ids: Set<String>) { let h = Array(ids); act { $0.reannounceTorrents(h) } }
    func queue(_ ids: Set<String>, _ action: TKQueueAction) { let h = Array(ids); act { $0.queueTorrents(h, action: action) } }

    func toggleSequential(_ ids: Set<String>) {
        let enable = !ids.allSatisfy { torrents[$0]?.sequential == true }
        let h = Array(ids)
        act { $0.setSequential(enable, forTorrents: h) }
    }

    func remove(_ ids: Set<String>, deleteFiles: Bool) {
        selection.subtract(ids)
        for id in ids { library.meta[id] = nil }
        library.save()
        searchEngine.saveTabs()
        let h = Array(ids)
        act { $0.removeTorrents(h, deleteFiles: deleteFiles) }
    }

    func setFilePriority(_ hash: String, files: [Int], priority: Int) async {
        let idx = files.map { NSNumber(value: $0) }
        await engine { $0.setPriority(Int32(priority), forFiles: idx, inTorrent: hash) }
    }

    func toggleAltSpeed() { updatePreferences { $0.altSpeedEnabled.toggle() } }

    func setCategory(_ ids: Set<String>, _ cat: String) {
        for id in ids { library.meta[id, default: TorrentMeta()].category = cat }
        library.save()
        searchEngine.saveTabs()
        rebuildMeta()
    }

    func createCategory(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !library.categories.contains(n) else { return }
        library.categories.append(n)
        library.categories.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        library.save()
        searchEngine.saveTabs()
    }

    private func rebuildMeta() {
        for (id, t) in torrents {
            var u = t
            u.category = library.meta[id]?.category ?? ""
            u.tags = library.meta[id]?.tags ?? []
            torrents[id] = u
        }
    }

    func copyMagnets(_ ids: Set<String>) {
        let hashes = Array(ids)
        Task {
            let links = await engine { s in hashes.compactMap { s.info(forTorrent: $0)?.magnetURI } } ?? []
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
        }
    }

    var canRevealFiles: Bool { true }

    func reveal(_ ids: Set<String>) {
        let ts = ids.compactMap { torrents[$0] }
        let existing = ts.map { URL(fileURLWithPath: $0.contentPath) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existing.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(existing)
        } else if let first = ts.first {
            NSWorkspace.shared.open(URL(fileURLWithPath: first.savePath))
        }
    }

    // MARK: - Adding

    /// Entry point for Finder opens, drag & drop and magnet: links.
    func open(_ url: URL) {
        guard session != nil else {
            queuedOpens.append(url)
            return
        }
        let opts = AddRequest(savePath: prefs.savePath)
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url) else { return }
            add(links: [], files: [data], request: opts)
        } else {
            add(links: [url.absoluteString], files: [], request: opts)
        }
        NSApp.activate()
    }

    struct AddRequest: Sendable {
        var savePath: String
        var category = ""
        var stopped = false
        var sequential = false
    }

    func add(links rawLinks: [String], files rawFiles: [Data], request: AddRequest) {
        Task {
            // http(s) links point at .torrent files: fetch them first.
            var links: [String] = [], files = rawFiles, fetchErrors: [String] = []
            for link in rawLinks {
                guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                    links.append(link)
                    continue
                }
                do {
                    files.append(try await SearchNetwork.data(from: url))
                } catch {
                    fetchErrors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            let (linkList, fileList) = (links, files)
            let result: (added: [String], errors: [String]) = await engine { s in
                let o = TKAddOptions()
                o.savePath = request.savePath
                o.stopped = request.stopped
                o.sequential = request.sequential
                var added: [String] = [], errors: [String] = []
                for link in linkList {
                    do { added.append(try s.addMagnet(link, options: o)) } catch { errors.append(error.localizedDescription) }
                }
                for data in fileList {
                    do { added.append(try s.addTorrentData(data, options: o)) } catch { errors.append(error.localizedDescription) }
                }
                return (added, errors)
            } ?? ([], [])
            if !request.category.isEmpty {
                for h in result.added { library.meta[h, default: TorrentMeta()].category = request.category }
                library.save()
            }
            let errors = fetchErrors + result.errors
            if !errors.isEmpty { lastError = errors.joined(separator: "\n") }
            await refresh()
        }
    }

    // MARK: - System integration

    private var canUseNotifications: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    private func requestNotificationPermission() {
        guard canUseNotifications, UserDefaults.standard.object(forKey: "notifyOnComplete") as? Bool ?? true else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notifyFinished(_ t: Torrent) {
        guard canUseNotifications, UserDefaults.standard.object(forKey: "notifyOnComplete") as? Bool ?? true else { return }
        let content = UNMutableNotificationContent()
        content.title = "Download complete"
        content.body = t.name
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: t.id, content: content, trigger: nil))
    }

    private func updateDockBadge() {
        let n = torrents.values.filter { $0.isDownloading && !$0.state.hasPrefix("queued") }.count
        let label = n > 0 ? String(n) : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }
}
