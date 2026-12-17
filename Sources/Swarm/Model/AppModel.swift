import AppKit
import Foundation
import SwiftUI
import UserNotifications

@Observable @MainActor
final class AppModel {
    static let shared = AppModel()

    enum ConnectionMode: String, CaseIterable, Identifiable {
        case local, remote
        var id: String { rawValue }
        var title: String { self == .local ? "Built-in engine" : "Remote qBittorrent server" }
    }

    enum Phase: Equatable {
        case connecting(String)
        case connected
        case engineMissing
        case failed(String)
    }

    // Connection
    var phase: Phase = .connecting("Starting…")
    let engine = EngineManager()
    private(set) var client: QBClient?
    private(set) var serverVersion = ""

    var mode: ConnectionMode {
        get { access(keyPath: \.mode); return ConnectionMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .local }
        set { withMutation(keyPath: \.mode) { UserDefaults.standard.set(newValue.rawValue, forKey: "mode") } }
    }
    var remoteURL: String {
        get { access(keyPath: \.remoteURL); return UserDefaults.standard.string(forKey: "remoteURL") ?? "http://localhost:8080" }
        set { withMutation(keyPath: \.remoteURL) { UserDefaults.standard.set(newValue, forKey: "remoteURL") } }
    }
    var remoteUser: String {
        get { access(keyPath: \.remoteUser); return UserDefaults.standard.string(forKey: "remoteUser") ?? "admin" }
        set { withMutation(keyPath: \.remoteUser) { UserDefaults.standard.set(newValue, forKey: "remoteUser") } }
    }

    // Data
    private(set) var torrents: [String: Torrent] = [:]
    private(set) var server = ServerState()
    private(set) var categories: [String] = []
    private(set) var tags: [String] = []
    private(set) var defaultSavePath = ""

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

    @ObservationIgnored private var raw: [String: [String: Any]] = [:]
    @ObservationIgnored private var rawServer: [String: Any] = [:]
    @ObservationIgnored private var rid = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var queuedOpens: [URL] = []
    @ObservationIgnored private var hasFullSnapshot = false

    // MARK: - Connection

    func connect() async {
        disconnect()
        let config: QBClient.Config
        switch mode {
        case .local:
            phase = .connecting("Starting the torrent engine…")
            guard let c = await engine.start() else {
                switch engine.status {
                case .notInstalled: phase = .engineMissing
                case .failed(let msg): phase = .failed(msg)
                default: phase = .failed("The torrent engine could not be started.")
                }
                return
            }
            config = c
        case .remote:
            guard let url = URL(string: remoteURL.hasSuffix("/") ? remoteURL : remoteURL + "/"), url.scheme != nil else {
                phase = .failed("“\(remoteURL)” is not a valid server address.")
                return
            }
            phase = .connecting("Connecting to \(url.host ?? remoteURL)…")
            config = .init(baseURL: url, username: remoteUser, password: Keychain.get(account: remoteUser) ?? "")
        }

        let client = QBClient(config: config)
        do {
            try await client.login()
            serverVersion = try await client.appVersion()
            self.client = client
            if mode == .local { await configureLocalEngineOnce(client) }
            defaultSavePath = (try? await client.defaultSavePath()) ?? ""
            phase = .connected
            requestNotificationPermission()
            startPolling()
            let queued = queuedOpens
            queuedOpens.removeAll()
            for url in queued { open(url) }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        client = nil
        raw.removeAll()
        rawServer.removeAll()
        torrents.removeAll()
        rid = 0
        hasFullSnapshot = false
    }

    func shutdown() {
        disconnect()
        engine.stop(wait: true)
    }

    private func configureLocalEngineOnce(_ client: QBClient) async {
        let key = "didConfigureEngine"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path
        try? await client.setPreferences([
            "save_path": downloads,
            "upnp": true,
            "web_ui_upnp": false,
        ])
        UserDefaults.standard.set(true, forKey: key)
    }

    func reloadDefaultSavePath() {
        guard let client else { return }
        Task { defaultSavePath = (try? await client.defaultSavePath()) ?? defaultSavePath }
    }

    // MARK: - Polling (incremental /sync/maindata)

    private func startPolling() {
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    func refresh() async {
        guard let client else { return }
        do {
            let data = try await client.mainData(rid: rid)
            guard !Task.isCancelled, client === self.client else { return }
            apply(data)
        } catch is CancellationError {
        } catch {
            if (error as? URLError)?.code == .cancelled { return }
            if mode == .local, case .failed(let msg) = engine.status {
                phase = .failed(msg)
                pollTask?.cancel()
            } else {
                lastError = error.localizedDescription
            }
        }
    }

    private func apply(_ d: [String: Any]) {
        rid = jInt(d["rid"])
        let full = jBool(d["full_update"])
        if full {
            raw.removeAll()
            rawServer.removeAll()
            categories.removeAll()
            tags.removeAll()
        }

        var finished: [Torrent] = []
        var changed: [String: Torrent] = full ? [:] : torrents
        if let ts = d["torrents"] as? [String: [String: Any]] {
            for (hash, delta) in ts {
                raw[hash, default: [:]].merge(delta) { _, new in new }
                let t = Torrent(hash: hash, raw: raw[hash]!)
                if hasFullSnapshot, let old = torrents[hash], old.progress < 1, t.progress >= 1 { finished.append(t) }
                changed[hash] = t
            }
        }
        if let removed = d["torrents_removed"] as? [String] {
            for h in removed { raw[h] = nil; changed[h] = nil }
            selection.subtract(removed)
        }
        if full || d["torrents"] != nil || d["torrents_removed"] != nil { torrents = changed }

        if let cats = d["categories"] as? [String: Any] {
            categories = Array(Set(categories).union(cats.keys)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        if let removed = d["categories_removed"] as? [String] { categories.removeAll { removed.contains($0) } }
        if let t = d["tags"] as? [String] { tags = Array(Set(tags).union(t)).sorted() }
        if let removed = d["tags_removed"] as? [String] { tags.removeAll { removed.contains($0) } }

        if let s = d["server_state"] as? [String: Any] {
            rawServer.merge(s) { _, new in new }
            server = ServerState(raw: rawServer)
        }
        hasFullSnapshot = true

        for t in finished { notifyFinished(t) }
        updateDockBadge()
    }

    // MARK: - Derived

    var visibleTorrents: [Torrent] {
        var list = Array(torrents.values)
        switch sidebar {
        case .status(let f): list = list.filter(f.matches)
        case .category(let c): list = list.filter { $0.category == c }
        case .tag(let tag): list = list.filter { $0.tags.contains(tag) }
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
        }
    }

    var selectedTorrents: [Torrent] { selection.compactMap { torrents[$0] } }

    // MARK: - Actions

    func perform(_ label: String, _ op: @escaping (QBClient) async throws -> Void) {
        guard let client else { return }
        Task {
            do {
                try await op(client)
                await refresh()
            } catch {
                lastError = "\(label): \(error.localizedDescription)"
            }
        }
    }

    func start(_ ids: Set<String>) { perform("Start") { try await $0.start(Array(ids)) } }
    func stop(_ ids: Set<String>) { perform("Stop") { try await $0.stop(Array(ids)) } }
    func startAll() { perform("Start all") { try await $0.start([]) } }
    func stopAll() { perform("Stop all") { try await $0.stop([]) } }
    func remove(_ ids: Set<String>, deleteFiles: Bool) {
        selection.subtract(ids)
        perform("Remove") { try await $0.delete(Array(ids), deleteFiles: deleteFiles) }
    }
    func recheck(_ ids: Set<String>) { perform("Recheck") { try await $0.recheck(Array(ids)) } }
    func reannounce(_ ids: Set<String>) { perform("Reannounce") { try await $0.reannounce(Array(ids)) } }
    func forceStart(_ ids: Set<String>) { perform("Force start") { try await $0.setForceStart(Array(ids), true) } }
    func toggleSequential(_ ids: Set<String>) { perform("Sequential") { try await $0.toggleSequential(Array(ids)) } }
    func setCategory(_ ids: Set<String>, _ cat: String) { perform("Category") { try await $0.setCategory(Array(ids), cat) } }
    func queue(_ ids: Set<String>, _ action: String) { perform("Queue") { try await $0.queue(Array(ids), action) } }
    func toggleAltSpeed() { perform("Speed limits") { try await $0.toggleAltSpeed() } }

    func createCategory(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        perform("Create category") { try await $0.createCategory(n) }
    }

    func copyMagnets(_ ids: Set<String>) {
        let links = ids.compactMap { torrents[$0]?.magnetURI }.filter { !$0.isEmpty }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
    }

    var canRevealFiles: Bool {
        if mode == .local { return true }
        guard let host = URL(string: remoteURL)?.host else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    func reveal(_ ids: Set<String>) {
        guard canRevealFiles else { return }
        let urls = ids.compactMap { torrents[$0] }.map { t -> URL in
            let path = t.contentPath.isEmpty ? (t.savePath as NSString).appendingPathComponent(t.name) : t.contentPath
            return URL(fileURLWithPath: path)
        }
        let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        if existing.isEmpty, let first = ids.first.flatMap({ torrents[$0] }) {
            NSWorkspace.shared.open(URL(fileURLWithPath: first.savePath))
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(existing)
        }
    }

    // MARK: - Adding

    /// Entry point for Finder opens, drag & drop and magnet: links.
    func open(_ url: URL) {
        guard client != nil, phase == .connected else {
            queuedOpens.append(url)
            return
        }
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url) else { return }
            add(urls: [], files: [(url.lastPathComponent, data)], options: .init(savePath: defaultSavePath))
        } else {
            add(urls: [url.absoluteString], files: [], options: .init(savePath: defaultSavePath))
        }
        NSApp.activate()
    }

    func add(urls: [String], files: [(name: String, data: Data)], options: QBClient.AddOptions) {
        perform("Add torrent") { try await $0.add(urls: urls, files: files, options: options) }
    }

    // MARK: - System integration

    private var canUseNotifications: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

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
        let n = torrents.values.filter { $0.isDownloading && $0.state != "queuedDL" }.count
        let label = n > 0 ? String(n) : nil
        if NSApp.dockTile.badgeLabel != label { NSApp.dockTile.badgeLabel = label }
    }
}
