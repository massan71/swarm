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

    /// Text match first, then swarm health, availability and popularity.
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
        return s
    }
}

@Observable @MainActor
final class SearchEngine {
    enum SourceState: Equatable {
        case searching
        case done(Int)
        case failed(String)
    }

    // Configuration
    private(set) var providers: [ProviderConfig]
    private(set) var history: [String]

    // Query
    var query = ""
    var category: SearchCategory = .all
    private(set) var lastQuery = ""

    // Results
    private(set) var results: [SearchResult] = []
    private(set) var states: [String: SourceState] = [:]
    private(set) var isSearching = false
    private(set) var isCheckingDHT = false

    // Filters & sorting
    var minSwarm = 0
    var hideAdded = false
    var hideDead = false
    static let relevanceOrder = [KeyPathComparator(\SearchResult.relevance, order: .reverse)]
    var sortOrder = SearchEngine.relevanceOrder
    var selection: Set<String> = []

    @ObservationIgnored private var dhtTask: Task<Void, Never>?
    /// A swarm check was skipped because the DHT wasn't ready; run it once it is.
    private(set) var dhtCheckPending = false

    func dhtBecameAvailable() {
        if dhtCheckPending && !isCheckingDHT { checkSwarmsOnDHT() }
    }

    init() {
        var saved = (UserDefaults.standard.data(forKey: "searchProviders"))
            .flatMap { try? JSONDecoder().decode([ProviderConfig].self, from: $0) } ?? []
        for p in ProviderConfig.builtIn where !saved.contains(where: { $0.id == p.id }) { saved.append(p) }
        providers = saved
        history = UserDefaults.standard.stringArray(forKey: "searchHistory") ?? []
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
        providers[i].apiKey = ""
        providers.remove(at: i)
        saveProviders()
    }

    var enabledProviders: [ProviderConfig] { providers.filter(\.enabled) }

    // MARK: Searching

    func run(_ text: String? = nil) {
        if let text { query = text }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        cancel()
        lastQuery = q
        history.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        history.insert(q, at: 0)
        history = Array(history.prefix(15))
        UserDefaults.standard.set(history, forKey: "searchHistory")

        results = []
        selection = []
        sortOrder = Self.relevanceOrder
        let sources = enabledProviders
        states = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, SourceState.searching) })
        isSearching = true
        let cat = category

        let generation = UUID()
        self.generation = generation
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

    @ObservationIgnored private var sourceTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var pending = 0

    @ObservationIgnored private var generation = UUID()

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
    }

    func cancel() {
        generation = UUID()
        sourceTasks.forEach { $0.cancel() }
        sourceTasks = []
        dhtTask?.cancel()
        isSearching = false
        isCheckingDHT = false
        for (id, s) in states where s == .searching { states[id] = .failed("Cancelled") }
    }

    func clear() {
        cancel()
        dhtCheckPending = false
        results = []
        states = [:]
        lastQuery = ""
        query = ""
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: "searchHistory")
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
        let tokens = SearchRanking.tokens(lastQuery)
        let phrase = lastQuery.lowercased()
        results = byID.values.map { r in
            var r = r
            r.relevance = SearchRanking.score(r, tokens: tokens, phrase: phrase)
            return r
        }
    }

    // MARK: DHT health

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
                let tokens = SearchRanking.tokens(lastQuery)
                let phrase = lastQuery.lowercased()
                results = results.map { r in
                    guard let h = r.infoHash, let n = counts[h]?.intValue, n != r.dhtPeers else { return r }
                    var r = r
                    r.dhtPeers = n
                    r.relevance = SearchRanking.score(r, tokens: tokens, phrase: phrase)
                    return r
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
        }
    }

    // MARK: Derived

    func visibleResults(filter: String, library: Set<String>) -> [SearchResult] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        return results.filter { r in
            if !f.isEmpty, !r.name.localizedCaseInsensitiveContains(f) { return false }
            if hideAdded, let h = r.infoHash, library.contains(h) { return false }
            if hideDead, r.health == .dead { return false }
            if minSwarm > 0, !r.webSeeded, r.swarm < minSwarm { return false }
            return true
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
        guard let s = r.torrentURL, let url = URL(string: s),
              let data = try? await SearchNetwork.data(from: url),
              let hash = TKSession.infoHash(ofTorrentData: data) else { return nil }
        let link = Magnet.make(hash: hash, name: r.name)
        if let i = results.firstIndex(where: { $0.id == r.id }) {
            var resolved = results[i]
            resolved.magnet = link
            resolved.infoHash = hash
            if resolved.size < 0 { resolved.size = TKSession.totalSize(ofTorrentData: data) }
            let tokens = SearchRanking.tokens(lastQuery), phrase = lastQuery.lowercased()
            if let j = results.firstIndex(where: { $0.id != r.id && $0.infoHash == hash }) {
                // Another source already has this torrent: fold this one into it.
                var other = results[j]
                other.merge(resolved)
                other.relevance = SearchRanking.score(other, tokens: tokens, phrase: phrase)
                results[j] = other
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
        let links = items.compactMap(\.addLink)
        guard !links.isEmpty else { return }
        let model = AppModel.shared
        model.add(links: links, files: [], request: .init(savePath: model.defaultSavePath))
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
