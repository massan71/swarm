import AppKit
import Foundation
import TorrentKit

enum SearchRanking {
    static func tokens(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func matchesAll(_ tokens: [String], in name: String) -> Bool {
        let hay = name.lowercased()
        return tokens.allSatisfy { hay.contains($0) }
    }

    /// Text match first, then swarm health, availability and popularity; Ollama's judgement on top when present.
    static func score(_ r: SearchResult, tokens: [String], phrase: String) -> Double {
        let name = r.name.lowercased()
        let nameTokens = Set(self.tokens(r.name))
        var s = 0.0
        if !tokens.isEmpty {
            let exact = tokens.filter(nameTokens.contains).count
            let partial = tokens.filter { name.contains($0) }.count
            s += 40 * Double(exact) / Double(tokens.count) + 15 * Double(partial) / Double(tokens.count)
        }
        if !phrase.isEmpty, name.contains(phrase) { s += 20 }
        if let first = tokens.first, name.hasPrefix(first) { s += 5 }
        s -= min(10, Double(max(0, nameTokens.count - tokens.count)) * 0.4)   // prefer tight titles
        s += 10 * log10(Double(max(0, r.swarm)) + 1)
        if r.webSeeded { s += 3 }
        if r.downloads > 0 { s += 2 * log10(Double(r.downloads)) }
        // Hand-curated catalogues: every entry is an official release or dataset.
        if r.sources.contains(where: SearchResult.curatedSources.contains) { s += 12 }
        if r.sources.count > 1 { s += 4 }
        if let ai = r.aiScore { s += Double(ai - 5) * 5 }
        if r.aiWarning != nil { s -= 30 }
        return s
    }
}

/// Result filters, like qBittorrent's: ranges for size, peers and leechers, plus quick toggles.
struct SearchFilters: Codable, Equatable {
    var minPeers: Int?
    var maxPeers: Int?
    var minLeechers: Int?
    var maxLeechers: Int?
    var minSize: Int64?
    var maxSize: Int64?
    var hideDead = false
    var hideAdded = false

    var activeCount: Int {
        [minPeers != nil || maxPeers != nil, minLeechers != nil || maxLeechers != nil,
         minSize != nil || maxSize != nil, hideDead, hideAdded].filter { $0 }.count
    }

    func accepts(_ r: SearchResult, library: Set<String>) -> Bool {
        if hideAdded, let h = r.infoHash, library.contains(h) { return false }
        if hideDead, r.health == .dead { return false }
        if !r.webSeeded {
            if let m = minPeers, r.swarm < m { return false }
            if let m = maxPeers, r.swarm > m { return false }
        }
        if let m = minLeechers, r.leechers < m { return false }
        if let m = maxLeechers, r.leechers > m { return false }
        if minSize != nil || maxSize != nil {
            guard r.size >= 0 else { return false }
            if let m = minSize, r.size < m { return false }
            if let m = maxSize, r.size > m { return false }
        }
        return true
    }
}

// MARK: - Engine (shared configuration and tabs)

@Observable @MainActor
final class SearchEngine {
    // Configuration
    private(set) var providers: [ProviderConfig]
    private(set) var history: [String]
    let assistant = SearchAssistant()

    // Tabs
    private(set) var tabs: [SearchTab] = []
    private(set) var selectedTabID: UUID

    var current: SearchTab { tabs.first { $0.id == selectedTabID } ?? tabs[0] }

    init() {
        var saved = (UserDefaults.standard.data(forKey: "searchProviders"))
            .flatMap { try? JSONDecoder().decode([ProviderConfig].self, from: $0) } ?? []
        for p in ProviderConfig.builtIn where !saved.contains(where: { $0.id == p.id }) { saved.append(p) }
        providers = saved
        history = UserDefaults.standard.stringArray(forKey: "searchHistory") ?? []
        selectedTabID = UUID()
        tabs = loadTabs()
        if tabs.isEmpty { tabs = [SearchTab(engine: self)] }
        selectedTabID = UserDefaults.standard.string(forKey: "searchSelectedTab").flatMap(UUID.init)
            .flatMap { id in tabs.contains { $0.id == id } ? id : nil } ?? tabs[0].id
    }

    // MARK: Tabs

    @discardableResult
    func newTab(query: String = "") -> SearchTab {
        let tab = SearchTab(engine: self)
        tab.query = query
        tabs.append(tab)
        select(tab.id)
        return tab
    }

    func select(_ id: UUID) {
        selectedTabID = id
        UserDefaults.standard.set(id.uuidString, forKey: "searchSelectedTab")
    }

    func closeTab(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[i].cancel()
        tabs.remove(at: i)
        if tabs.isEmpty { tabs = [SearchTab(engine: self)] }
        if selectedTabID == id || !tabs.contains(where: { $0.id == selectedTabID }) {
            select(tabs[min(i, tabs.count - 1)].id)
        }
        saveTabs()
    }

    func closeOtherTabs(_ id: UUID) {
        for t in tabs where t.id != id { t.cancel() }
        tabs.removeAll { $0.id != id }
        select(id)
        saveTabs()
    }

    func selectTab(offset: Int) {
        guard let i = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
        select(tabs[(i + offset + tabs.count) % tabs.count].id)
    }

    func dhtBecameAvailable() {
        for t in tabs { t.dhtBecameAvailable() }
    }

    // MARK: Persistence (Application Support/Swarm/SearchTabs.json)

    private static var tabsFile: URL { AppModel.stateDirectory.appending(path: "SearchTabs.json") }

    @ObservationIgnored private var saveTask: Task<Void, Never>?

    /// Debounced; tabs are also saved on quit.
    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.saveTabs()
        }
    }

    func saveTabs() {
        let snaps = tabs.map(\.snapshot)
        guard let data = try? JSONEncoder().encode(snaps) else { return }
        try? FileManager.default.createDirectory(at: Self.tabsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.tabsFile, options: .atomic)
    }

    private func loadTabs() -> [SearchTab] {
        guard let data = try? Data(contentsOf: Self.tabsFile),
              let snaps = try? JSONDecoder().decode([SearchTab.Snapshot].self, from: data) else { return [] }
        return snaps.map { SearchTab(engine: self, snapshot: $0) }
    }

    // MARK: History

    func remember(_ q: String) {
        history.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        history.insert(q, at: 0)
        history = Array(history.prefix(15))
        UserDefaults.standard.set(history, forKey: "searchHistory")
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: "searchHistory")
    }

    // MARK: Providers

    private func saveProviders() {
        if let data = try? JSONEncoder().encode(providers) { UserDefaults.standard.set(data, forKey: "searchProviders") }
    }

    func setEnabled(_ id: String, _ on: Bool) {
        guard let i = providers.firstIndex(where: { $0.id == id }) else { return }
        providers[i].enabled = on
        saveProviders()
    }

    func addTorznab(name: String, url: String, apiKey: String) {
        let p = ProviderConfig(kind: .torznab, name: name.isEmpty ? (URL(string: url)?.host ?? "Torznab") : name, url: url)
        p.apiKey = apiKey
        providers.append(p)
        saveProviders()
    }

    func removeProvider(_ id: String) {
        guard let i = providers.firstIndex(where: { $0.id == id }), !providers[i].isBuiltIn else { return }
        let p = providers[i]
        if p.kind == .plugin {
            let base = PluginRunner.enginesDirectory.appending(path: p.url)
            for ext in ["py", "ico", "png", "json"] { try? FileManager.default.removeItem(at: base.appendingPathExtension(ext)) }
        } else {
            p.apiKey = ""
        }
        providers.remove(at: i)
        saveProviders()
    }

    var enabledProviders: [ProviderConfig] { providers.filter(\.enabled) }
    var plugins: [ProviderConfig] { providers.filter { $0.kind == .plugin } }

    // MARK: qBittorrent plugins

    /// qBittorrent's own plugin folder on this Mac, if it's installed.
    static var qBittorrentEngines: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "qBittorrent/nova3/engines", directoryHint: .isDirectory)
    }

    struct QBPlugin: Identifiable, Hashable { var id: String { module }; let module: String; let version: String; let installed: String? }

    /// Plugins in qBittorrent's folder, with the version installed in Swarm (if any).
    func qBittorrentPlugins() -> [QBPlugin] {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: Self.qBittorrentEngines.path) else { return [] }
        return files.filter { $0.hasSuffix(".py") && !$0.hasPrefix("_") }.sorted().compactMap { f in
            guard let src = try? String(contentsOf: Self.qBittorrentEngines.appending(path: f), encoding: .utf8) else { return nil }
            let module = String(f.dropLast(3))
            return QBPlugin(module: module, version: PluginRunner.version(of: src),
                            installed: plugins.first { $0.url == module }?.pluginVersion)
        }
    }

    /// Installs (or replaces) a plugin from its source text. Checks that it loads before keeping it.
    @discardableResult
    func installPlugin(module rawModule: String, source: String, origin: String, extras: [String: Data] = [:]) async throws -> ProviderConfig {
        let module = rawModule.hasSuffix(".py") ? String(rawModule.dropLast(3)) : rawModule
        guard module.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else {
            throw PluginError.invalid("“\(rawModule)” isn't a valid plugin file name.")
        }
        guard source.contains("def search") else { throw PluginError.invalid("This file isn't a qBittorrent search plugin.") }
        try PluginRunner.prepare()
        let file = PluginRunner.enginesDirectory.appending(path: "\(module).py")
        let previous = try? Data(contentsOf: file)
        try Data(source.utf8).write(to: file, options: .atomic)
        let info: PluginRunner.Info
        do {
            info = try await PluginRunner.info(module: module)
        } catch {
            if let previous { try? previous.write(to: file) } else { try? FileManager.default.removeItem(at: file) }
            throw error
        }
        for (name, data) in extras {
            let dst = PluginRunner.enginesDirectory.appending(path: name)
            // Keep the user's own plugin config (e.g. jackett.json with an API key) when updating.
            if name.hasSuffix(".json"), FileManager.default.fileExists(atPath: dst.path) { continue }
            try? data.write(to: dst, options: .atomic)
        }
        var p = providers.first { $0.kind == .plugin && $0.url == module }
            ?? ProviderConfig(id: "plugin:\(module)", kind: .plugin, name: info.name, url: module)
        p.name = info.name
        p.pluginVersion = PluginRunner.version(of: source)
        p.pluginSource = origin
        p.pluginCategories = info.categories
        p.pluginSite = info.url
        if let i = providers.firstIndex(where: { $0.id == p.id }) { providers[i] = p } else { providers.append(p) }
        saveProviders()
        return p
    }

    @discardableResult
    func installPlugin(from url: URL) async throws -> ProviderConfig {
        if url.isFileURL {
            let src = try String(contentsOf: url, encoding: .utf8)
            return try await installPlugin(module: url.deletingPathExtension().lastPathComponent, source: src, origin: "file")
        }
        let data = try await SearchNetwork.data(from: url)
        guard let src = String(data: data, encoding: .utf8) else { throw PluginError.invalid("The download isn't a Python file.") }
        return try await installPlugin(module: url.deletingPathExtension().lastPathComponent, source: src, origin: url.absoluteString)
    }

    /// Copies plugins (with their icons and config) from the local qBittorrent install.
    func importFromQBittorrent(_ modules: [String]) async -> [String: String] {
        var errors: [String: String] = [:]
        let dir = Self.qBittorrentEngines
        for m in modules {
            do {
                let src = try String(contentsOf: dir.appending(path: "\(m).py"), encoding: .utf8)
                var extras: [String: Data] = [:]
                for ext in ["ico", "png", "json"] {
                    if let d = try? Data(contentsOf: dir.appending(path: "\(m).\(ext)")) { extras["\(m).\(ext)"] = d }
                }
                try await installPlugin(module: m, source: src, origin: "qbittorrent", extras: extras)
            } catch {
                errors[m] = error.localizedDescription
            }
        }
        return errors
    }

    /// Checks each plugin's origin for a newer version and installs it.
    func updatePlugins() async -> (updated: [String], failed: [String: String]) {
        var updated: [String] = [], failed: [String: String] = [:]
        for p in plugins {
            do {
                switch p.pluginSource {
                case "qbittorrent":
                    let src = try String(contentsOf: Self.qBittorrentEngines.appending(path: "\(p.url).py"), encoding: .utf8)
                    if PluginRunner.isNewer(PluginRunner.version(of: src), than: p.pluginVersion ?? "0") {
                        let errs = await importFromQBittorrent([p.url])
                        if let e = errs[p.url] { failed[p.name] = e } else { updated.append(p.name) }
                    }
                case let s? where s.hasPrefix("http"):
                    guard let url = URL(string: s) else { continue }
                    let src = String(decoding: try await SearchNetwork.data(from: url), as: UTF8.self)
                    if PluginRunner.isNewer(PluginRunner.version(of: src), than: p.pluginVersion ?? "0") {
                        try await installPlugin(module: p.url, source: src, origin: s)
                        updated.append(p.name)
                    }
                default: continue
                }
            } catch {
                failed[p.name] = error.localizedDescription
            }
        }
        return (updated, failed)
    }

    // MARK: Shared by tabs

    enum TorrentSource { case data(Data), magnet(String) }

    /// The .torrent behind a non-magnet result: through its plugin when it came from one.
    func torrentSource(for r: SearchResult) async throws -> TorrentSource {
        if let m = r.magnet { return .magnet(m) }
        guard let link = r.torrentURL else { throw SearchError.badURL }
        if let module = r.plugin {
            switch try await PluginRunner.download(module: module, link: link) {
            case .file(let d): return .data(d)
            case .magnet(let m): return .magnet(m)
            }
        }
        guard let url = URL(string: link) else { throw SearchError.badURL }
        return .data(try await SearchNetwork.data(from: url))
    }
}

// MARK: - One search

@Observable @MainActor
final class SearchTab: Identifiable {
    enum SourceState: Equatable, Codable {
        case searching
        case done(Int)
        case failed(String)
    }

    enum AIState: Equatable {
        case idle, planning, ranking, ranked
        case failed(String)
    }

    let id: UUID
    @ObservationIgnored private weak var engine: SearchEngine?

    // Query
    var query = ""
    var category: SearchCategory = .all
    /// The words actually searched (Ollama may have rewritten the request).
    private(set) var lastQuery = ""
    /// What the user typed, when Ollama rewrote it or picked the category.
    private(set) var askedQuery = ""
    /// Set for results restored from a previous session.
    private(set) var savedAt: Date?

    // Results
    private(set) var results: [SearchResult] = []
    private(set) var states: [String: SourceState] = [:]
    private(set) var isSearching = false
    private(set) var isCheckingDHT = false
    private(set) var dhtCheckPending = false
    private(set) var ai: AIState = .idle

    // Filters & sorting
    var filters = SearchFilters() { didSet { if filters != oldValue { engine?.scheduleSave() } } }
    static let relevanceOrder = [KeyPathComparator(\SearchResult.relevance, order: .reverse)]
    var sortOrder = SearchTab.relevanceOrder
    var selection: Set<String> = []

    @ObservationIgnored private var sourceTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var planTask: Task<Void, Never>?
    @ObservationIgnored private var aiTask: Task<Void, Never>?
    @ObservationIgnored private var dhtTask: Task<Void, Never>?
    @ObservationIgnored private var pending = 0
    @ObservationIgnored private var generation = UUID()

    init(engine: SearchEngine) {
        id = UUID()
        self.engine = engine
    }

    var title: String {
        if !askedQuery.isEmpty { return askedQuery }
        if !lastQuery.isEmpty { return lastQuery }
        return query.isEmpty ? "New Search" : query
    }

    // MARK: Persistence

    struct Snapshot: Codable {
        var id: UUID
        var query: String
        var category: SearchCategory
        var lastQuery: String
        var askedQuery: String
        var results: [SearchResult]
        var states: [String: SourceState]
        var filters: SearchFilters
        var savedAt: Date
    }

    var snapshot: Snapshot {
        let top = results.sorted { $0.relevance > $1.relevance }.prefix(500)
        let doneStates = states.mapValues { s in s == .searching ? SourceState.failed("Interrupted") : s }
        return Snapshot(id: id, query: query, category: category, lastQuery: lastQuery, askedQuery: askedQuery,
                        results: Array(top), states: doneStates, filters: filters, savedAt: savedAt ?? Date())
    }

    init(engine: SearchEngine, snapshot s: Snapshot) {
        id = s.id
        self.engine = engine
        query = s.query
        category = s.category
        lastQuery = s.lastQuery
        askedQuery = s.askedQuery
        results = s.results
        states = s.states
        filters = s.filters
        savedAt = s.lastQuery.isEmpty ? nil : s.savedAt
    }

    // MARK: Searching

    /// Searches `text` (or the field). With Ollama on, the request is first turned into search terms
    /// and a category; `exact` searches the words as typed.
    func run(_ text: String? = nil, exact: Bool = false) {
        guard let engine else { return }
        if let text { query = text }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        cancel()
        engine.remember(q)
        results = []
        selection = []
        states = [:]
        savedAt = nil
        askedQuery = ""
        lastQuery = q
        sortOrder = Self.relevanceOrder
        ai = .idle
        let generation = UUID()
        self.generation = generation

        guard !exact, engine.assistant.rewrites else { start(q, generation: generation); return }
        ai = .planning
        isSearching = true
        let chosen = category
        planTask = Task { [weak self] in
            let plan: (query: String, category: SearchCategory?)?
            var failure: String?
            do { plan = try await engine.assistant.plan(q) } catch { plan = nil; failure = error.localizedDescription }
            guard let self, self.generation == generation, !Task.isCancelled else { return }
            self.ai = .idle
            var words = q
            if let plan {
                if plan.query.caseInsensitiveCompare(q) != .orderedSame { words = plan.query; self.askedQuery = q }
                if chosen == .all, let c = plan.category { self.category = c; self.askedQuery = q }
            } else {
                self.ai = .failed("Ollama didn't answer (\(failure ?? "no reply")), so your words were searched as typed.")
            }
            self.start(words, generation: generation)
        }
    }

    private func start(_ q: String, generation: UUID) {
        guard let engine else { return }
        lastQuery = q
        let sources = engine.enabledProviders
        states = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, SourceState.searching) })
        isSearching = true
        let cat = category
        pending = sources.count
        sourceTasks = sources.map { cfg in
            let provider = cfg.makeProvider()
            return Task { [weak self] in
                let outcome: Result<[SearchResult], any Error>
                do { outcome = .success(try await provider.search(q, category: cat)) }
                catch { outcome = .failure(error) }
                self?.receive(cfg.id, outcome, generation: generation)
            }
        }
        if sources.isEmpty { finishSearch(generation: generation) }
    }

    private func receive(_ id: String, _ outcome: Result<[SearchResult], any Error>, generation: UUID) {
        guard generation == self.generation else { return }
        switch outcome {
        case .success(let items):
            merge(items)
            states[id] = .done(items.count)
        case .failure(let error):
            states[id] = .failed(error.localizedDescription)
        }
        pending -= 1
        if pending == 0 { finishSearch(generation: generation) }
    }

    private func finishSearch(generation: UUID) {
        guard generation == self.generation else { return }
        isSearching = false
        checkSwarmsOnDHT()
        rankWithAI()
        engine?.scheduleSave()
    }

    func cancel() {
        generation = UUID()
        sourceTasks.forEach { $0.cancel() }
        sourceTasks = []
        planTask?.cancel()
        aiTask?.cancel()
        dhtTask?.cancel()
        isSearching = false
        isCheckingDHT = false
        if ai == .planning || ai == .ranking { ai = .idle }
        for (id, s) in states where s == .searching { states[id] = .failed("Cancelled") }
    }

    func clear() {
        cancel()
        dhtCheckPending = false
        results = []
        states = [:]
        lastQuery = ""
        askedQuery = ""
        query = ""
        savedAt = nil
        ai = .idle
        engine?.scheduleSave()
    }

    private func rescore(_ r: SearchResult) -> SearchResult {
        var r = r
        r.relevance = SearchRanking.score(r, tokens: SearchRanking.tokens(lastQuery), phrase: lastQuery.lowercased())
        return r
    }

    private func merge(_ items: [SearchResult]) {
        var byID = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for item in items {
            if var existing = byID[item.id] {
                existing.merge(item)
                byID[item.id] = existing
            } else {
                byID[item.id] = item
            }
        }
        results = byID.values.map(rescore)
    }

    // MARK: Ollama re-ranking

    private func rankWithAI() {
        guard let engine, engine.assistant.reranks, !results.isEmpty else { return }
        let request = askedQuery.isEmpty ? lastQuery : askedQuery
        let top = Array(results.sorted { $0.relevance > $1.relevance }.prefix(40))
        let generation = self.generation
        ai = .ranking
        aiTask = Task { [weak self] in
            do {
                let verdicts = try await engine.assistant.judge(request: request, results: top)
                guard let self, self.generation == generation else { return }
                self.results = self.results.map { r in
                    guard let v = verdicts[r.id] else { return r }
                    var r = r
                    r.aiScore = v.score
                    r.aiWarning = v.warning
                    return self.rescore(r)
                }
                self.ai = .ranked
                self.engine?.scheduleSave()
            } catch {
                guard let self, self.generation == generation else { return }
                self.ai = .failed("Ollama couldn't rank the results: \(error.localizedDescription)")
            }
        }
    }

    // MARK: DHT health

    func dhtBecameAvailable() {
        if dhtCheckPending && !isCheckingDHT { checkSwarmsOnDHT() }
    }

    /// Asks the DHT how big each result's swarm really is (BEP 5 get_peers through the
    /// embedded engine) and folds the answers into the results as they arrive.
    func checkSwarmsOnDHT() {
        dhtTask?.cancel()
        guard AppModel.shared.session != nil else { return }
        isCheckingDHT = true
        dhtTask = Task {
            // Results known only by a .torrent link: read the info-hash from the file (top 20, in parallel).
            let unhashed = Array(results.sorted { $0.relevance > $1.relevance }
                .filter { $0.infoHash == nil && $0.torrentURL != nil }.prefix(20))
            await withDiscardingTaskGroup { group in
                for r in unhashed {
                    group.addTask { @MainActor [weak self] in _ = await self?.magnet(for: r) }
                }
            }
            guard !Task.isCancelled else { return }
            let hashes = Array(results.sorted { $0.relevance > $1.relevance }.compactMap(\.infoHash).prefix(150))
            // No DHT (offline, or a proxy/VPN that isn't connected): swarm sizes stay unknown, not "dead".
            guard !hashes.isEmpty, AppModel.shared.server.dhtNodes >= 20 else {
                dhtCheckPending = !hashes.isEmpty
                isCheckingDHT = false
                return
            }
            dhtCheckPending = false
            var anyAnswer = false
            await AppModel.shared.engine { $0.lookupDHTPeers(forInfoHashes: hashes) }
            for round in 0..<20 {
                try? await Task.sleep(for: .milliseconds(round < 5 ? 1000 : 2000))
                guard !Task.isCancelled else { return }
                let counts = await AppModel.shared.engine { $0.dhtPeerCounts(forInfoHashes: hashes) } ?? [:]
                guard !counts.isEmpty else { continue }
                anyAnswer = true
                results = results.map { r in
                    guard let h = r.infoHash, let n = counts[h]?.intValue, n != r.dhtPeers else { return r }
                    var r = r
                    r.dhtPeers = n
                    return rescore(r)
                }
            }
            // Anything the DHT never answered for has no live swarm right now
            // (only meaningful if the DHT answered for something at all).
            if anyAnswer { results = results.map { r in
                guard r.infoHash != nil, r.dhtPeers < 0 else { return r }
                var r = r
                r.dhtPeers = 0
                return r
            } }
            isCheckingDHT = false
            engine?.scheduleSave()
        }
    }

    // MARK: Derived

    func visibleResults(filter: String, library: Set<String>) -> [SearchResult] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        return results.filter { r in
            if !f.isEmpty, !r.name.localizedCaseInsensitiveContains(f) { return false }
            return filters.accepts(r, library: library)
        }
        .sorted(using: sortOrder)
    }

    var stateSummary: String {
        let done = states.values.filter { if case .done = $0 { true } else { false } }.count
        let failed = states.values.filter { if case .failed = $0 { true } else { false } }.count
        var parts = ["\(done) of \(states.count) sources answered"]
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: ", ")
    }

    // MARK: Actions

    /// A magnet for any result; for .torrent-only results the file is fetched to read its info-hash.
    func magnet(for r: SearchResult) async -> String? {
        if let m = r.magnet { return m }
        guard let engine, let source = try? await engine.torrentSource(for: r) else { return nil }
        let hash: String, link: String
        var size: Int64?
        switch source {
        case .magnet(let m):
            guard let h = Magnet.infoHash(m) else { return m }
            hash = h; link = m
        case .data(let data):
            guard let h = TKSession.infoHash(ofTorrentData: data) else { return nil }
            hash = h; link = Magnet.make(hash: h, name: r.name)
            size = TKSession.totalSize(ofTorrentData: data)
        }
        if let i = results.firstIndex(where: { $0.id == r.id }) {
            var resolved = results[i]
            resolved.magnet = link
            resolved.infoHash = hash
            if resolved.size < 0, let size { resolved.size = size }
            if let j = results.firstIndex(where: { $0.id != r.id && $0.infoHash == hash }) {
                // Another source already has this torrent: fold this one into it.
                var other = results[j]
                other.merge(resolved)
                results[j] = rescore(other)
                results.remove(at: i)
                if selection.remove(r.id) != nil { selection.insert(other.id) }
            } else {
                resolved.id = hash
                results[i] = resolved
                if selection.remove(r.id) != nil { selection.insert(hash) }
            }
        }
        return link
    }

    func download(_ items: [SearchResult]) {
        guard let engine, !items.isEmpty else { return }
        let model = AppModel.shared
        let viaPlugin = items.filter { $0.plugin != nil && $0.magnet == nil }
        let links = items.filter { !($0.plugin != nil && $0.magnet == nil) }.compactMap(\.addLink)
        if !links.isEmpty { model.add(links: links, files: [], request: .init(savePath: model.defaultSavePath)) }
        guard !viaPlugin.isEmpty else { return }
        Task {
            var files: [Data] = [], magnets: [String] = []
            for r in viaPlugin {
                do {
                    switch try await engine.torrentSource(for: r) {
                    case .data(let d): files.append(d)
                    case .magnet(let m): magnets.append(m)
                    }
                } catch {
                    model.lastError = "\(r.name): \(error.localizedDescription)"
                }
            }
            if !files.isEmpty || !magnets.isEmpty {
                model.add(links: magnets, files: files, request: .init(savePath: model.defaultSavePath))
            }
        }
    }

    func copyMagnets(_ items: [SearchResult]) {
        Task {
            var links: [String] = []
            for r in items { if let m = await magnet(for: r) { links.append(m) } }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
        }
    }

    func openPages(_ items: [SearchResult]) {
        for url in items.compactMap(\.pageURL) { NSWorkspace.shared.open(url) }
    }
}
