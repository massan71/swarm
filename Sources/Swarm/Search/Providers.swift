import Foundation
import Security

/// A configured search source. Persisted in UserDefaults; API keys live in the keychain.
struct ProviderConfig: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case internetArchive, academicTorrents, fossTorrents, torznab, plugin }
    var id = UUID().uuidString
    var kind: Kind
    var name: String
    var url = ""
    var enabled = true
    // qBittorrent plugins: module name in `url`; these are nil for other kinds.
    var pluginVersion: String?
    /// Where updates come from: an https URL, "qbittorrent" (the local qBittorrent install), or "file".
    var pluginSource: String?
    var pluginCategories: [String]?
    var pluginSite: String?

    static let builtIn: [ProviderConfig] = [
        ProviderConfig(id: "internet-archive", kind: .internetArchive, name: "Internet Archive"),
        ProviderConfig(id: "academic-torrents", kind: .academicTorrents, name: "Academic Torrents"),
        ProviderConfig(id: "foss-torrents", kind: .fossTorrents, name: "FOSS Torrents"),
    ]

    var isBuiltIn: Bool { kind != .torznab && kind != .plugin }

    var summary: String {
        switch kind {
        case .internetArchive: "Films, music, software, books and more from archive.org; web-seeded."
        case .academicTorrents: "Research datasets and course material. Catalogue cached locally."
        case .fossTorrents: "Free and open-source software and Linux distributions. Catalogue cached locally."
        case .torznab: url
        case .plugin: "qBittorrent plugin \(pluginVersion ?? "") · \(pluginSite ?? url)"
        }
    }

    var apiKey: String {
        get { SearchKeychain.get(id) ?? "" }
        nonmutating set { SearchKeychain.set(newValue, account: id) }
    }

    func makeProvider() -> any SearchProvider {
        switch kind {
        case .internetArchive: InternetArchiveProvider(name: name)
        case .academicTorrents: CatalogProvider(name: name, cacheName: "academictorrents", feed: URL(string: "https://academictorrents.com/database.xml")!, defaultCategory: .other)
        case .fossTorrents: CatalogProvider(name: name, cacheName: "fosstorrents", feed: URL(string: "https://fosstorrents.com/feed/torrents.xml")!, defaultCategory: .software)
        case .torznab: TorznabProvider(name: name, endpoint: url, apiKey: apiKey)
        case .plugin: PluginProvider(name: name, module: url, categories: pluginCategories ?? [])
        }
    }
}

protocol SearchProvider: Sendable {
    var name: String { get }
    func search(_ query: String, category: SearchCategory) async throws -> [SearchResult]
}

enum SearchError: LocalizedError {
    case badURL, http(Int), server(String)
    var errorDescription: String? {
        switch self {
        case .badURL: "The source address is not valid."
        case .http(let code): "The source answered HTTP \(code)."
        case .server(let msg): msg
        }
    }
}

private func fetch(_ url: URL) async throws -> Data { try await SearchNetwork.data(from: url) }

// MARK: - Internet Archive

/// archive.org's public search API. Every item has a .torrent with HTTP web seeds,
/// so downloads start immediately even when no peers are online.
struct InternetArchiveProvider: SearchProvider {
    let name: String

    private static let mediaTypes: [SearchCategory: String] = [
        .movies: "movies AND NOT subject:(television OR anime)",
        .tv: "movies AND subject:(television OR \"tv series\" OR \"tv show\")",
        .anime: "movies AND subject:anime",
        .music: "(audio OR etree)", .software: "software",
        .games: "software AND subject:(game OR games OR \"video game\")",
        .books: "texts", .pictures: "image",
    ]

    func search(_ query: String, category: SearchCategory) async throws -> [SearchResult] {
        var q = "(\(query))"
        if let mt = Self.mediaTypes[category] { q += " AND mediatype:\(mt)" }
        q += " AND NOT collection:(stream_only OR inlibrary OR printdisabled)"
        var comps = URLComponents(string: "https://archive.org/advancedsearch.php")!
        comps.queryItems = [URLQueryItem(name: "q", value: q)]
            + ["identifier", "title", "item_size", "downloads", "publicdate", "mediatype", "btih"].map { URLQueryItem(name: "fl[]", value: $0) }
            + [URLQueryItem(name: "rows", value: "100"), URLQueryItem(name: "output", value: "json")]
        guard let url = comps.url else { throw SearchError.badURL }

        let json = try JSONSerialization.jsonObject(with: try await fetch(url)) as? [String: Any]
        let docs = (json?["response"] as? [String: Any])?["docs"] as? [[String: Any]] ?? []
        let iso = ISO8601DateFormatter()
        return docs.compactMap { d in
            // Items without a btih have no torrent (too large, restricted or not generated yet).
            guard let ident = d["identifier"] as? String, d["btih"] is String else { return nil }
            let title = (d["title"] as? String) ?? ((d["title"] as? [String])?.first) ?? ident
            var r = SearchResult(id: "ia:\(ident)", name: title)
            r.size = (d["item_size"] as? NSNumber)?.int64Value ?? -1
            r.downloads = (d["downloads"] as? NSNumber)?.intValue ?? -1
            r.published = (d["publicdate"] as? String).flatMap(iso.date(from:))
            r.torrentURL = "https://archive.org/download/\(ident)/\(ident)_archive.torrent"
            if let btih = (d["btih"] as? String)?.lowercased(), btih.count == 40 {
                r.infoHash = btih
                r.id = btih
                r.magnet = Magnet.make(hash: btih, name: ident,
                                       trackers: ["http://bt1.archive.org:6969/announce", "http://bt2.archive.org:6969/announce"],
                                       webSeeds: ["https://archive.org/download/"])
            }
            r.pageURL = URL(string: "https://archive.org/details/\(ident)")
            r.webSeeded = true
            r.sources = [name]
            switch d["mediatype"] as? String {
            case "movies": r.category = category == .tv || category == .anime ? category : .movies
            case "audio", "etree": r.category = .music
            case "software": r.category = category == .games ? .games : .software
            case "texts": r.category = .books
            case "image": r.category = .pictures
            default: r.category = .other
            }
            return r
        }
    }
}

// MARK: - Cached catalogues (Academic Torrents, FOSS Torrents)

/// Sources that publish their whole catalogue as one RSS feed. The feed is cached for a day and
/// searched locally, so these results are instant and work offline.
struct CatalogProvider: SearchProvider {
    let name: String
    let cacheName: String
    let feed: URL
    let defaultCategory: SearchCategory

    private static let cache = CatalogCache()

    func search(_ query: String, category: SearchCategory) async throws -> [SearchResult] {
        let items = try await Self.cache.items(cacheName: cacheName, feed: feed, source: name, defaultCategory: defaultCategory)
        let tokens = SearchRanking.tokens(query)
        return items.filter { r in
            (category == .all || r.category == category) && SearchRanking.matchesAll(tokens, in: r.name)
        }
    }
}

actor CatalogCache {
    private var loaded: [String: (date: Date, items: [SearchResult])] = [:]

    func items(cacheName: String, feed: URL, source: String, defaultCategory: SearchCategory) async throws -> [SearchResult] {
        if let hit = loaded[cacheName], Date().timeIntervalSince(hit.date) < 86_400 { return hit.items }
        let dir = AppModel.stateDirectory.appending(path: "SearchCache", directoryHint: .isDirectory)
        let file = dir.appending(path: "\(cacheName).xml")
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        let age = (attrs?[.modificationDate] as? Date).map { Date().timeIntervalSince($0) } ?? .infinity

        var data: Data
        if age < 86_400, let cached = try? Data(contentsOf: file) {
            data = cached
        } else {
            do {
                data = try await fetch(feed)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            } catch {
                guard let stale = try? Data(contentsOf: file) else { throw error }
                data = stale  // offline: fall back to the old catalogue
            }
        }
        let items = try RSSCatalogParser(source: source, defaultCategory: defaultCategory).parse(data)
        loaded[cacheName] = (Date(), items)
        return items
    }
}

/// Generic RSS parser for catalogue feeds (title, link, infohash, size, category, pubDate).
final class RSSCatalogParser: NSObject, XMLParserDelegate {
    private let source: String
    private let defaultCategory: SearchCategory
    private var results: [SearchResult] = []
    private var current: [String: String]?
    private var text = ""

    init(source: String, defaultCategory: SearchCategory) {
        self.source = source
        self.defaultCategory = defaultCategory
    }

    func parse(_ data: Data) throws -> [SearchResult] {
        let p = XMLParser(data: data)
        p.delegate = self
        guard p.parse() else { throw SearchError.server("Unreadable catalogue: \(p.parserError?.localizedDescription ?? "invalid XML")") }
        return results
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if name == "item" { current = [:] }
        if name == "enclosure", let url = attributes["url"] { current?["enclosure"] = url }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard current != nil else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == "item" {
            if let r = makeResult() { results.append(r) }
            current = nil
        } else if !value.isEmpty {
            current?[name] = value
        }
    }

    private static let rfc822: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f
    }()

    private func makeResult() -> SearchResult? {
        guard let c = current, let title = c["title"] else { return nil }
        let hash = c["infohash"]?.lowercased()
        let link = c["enclosure"] ?? c["link"]
        var r = SearchResult(id: hash ?? "\(source):\(link ?? title)", name: title)
        r.infoHash = hash
        if let hash { r.magnet = Magnet.make(hash: hash, name: title) }
        if let link, link.hasSuffix(".torrent") {
            r.torrentURL = link
        } else if let hash, source.contains("Academic") {
            r.torrentURL = "https://academictorrents.com/download/\(hash).torrent"
        }
        r.pageURL = (c["guid"] ?? c["link"]).flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil }
        r.size = Int64(c["size"] ?? "") ?? -1
        r.published = c["pubDate"].flatMap(Self.rfc822.date(from:))
        r.sources = [source]
        switch c["category"]?.lowercased() ?? "" {
        case let s where s.contains("video") || s.contains("course"): r.category = .movies
        case let s where s.contains("audio") || s.contains("music"): r.category = .music
        case let s where s.contains("paper") || s.contains("book"): r.category = .books
        case let s where s.contains("image"): r.category = .pictures
        case let s where s.contains("software"): r.category = .software
        default: r.category = defaultCategory
        }
        return r
    }
}

// MARK: - Torznab (Jackett, Prowlarr, …)

/// Any Torznab endpoint, e.g. Jackett's
/// `http://localhost:9117/api/v2.0/indexers/all/results/torznab` or a Prowlarr indexer's `…/api`.
struct TorznabProvider: SearchProvider {
    let name: String
    let endpoint: String
    let apiKey: String

    private func apiURL(_ items: [URLQueryItem]) throws -> URL {
        var base = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.hasSuffix("/") { base.removeLast() }
        if !base.hasSuffix("/api") { base += "/api" }
        guard var comps = URLComponents(string: base), comps.scheme != nil else { throw SearchError.badURL }
        comps.queryItems = (comps.queryItems ?? []) + items + (apiKey.isEmpty ? [] : [URLQueryItem(name: "apikey", value: apiKey)])
        guard let url = comps.url else { throw SearchError.badURL }
        return url
    }

    /// Checks the endpoint and key (`t=caps`).
    func test() async throws {
        let data = try await fetch(try apiURL([URLQueryItem(name: "t", value: "caps")]))
        let parser = TorznabParser(source: name)
        try parser.parse(data)
    }

    func search(_ query: String, category: SearchCategory) async throws -> [SearchResult] {
        var items = [URLQueryItem(name: "t", value: "search"), URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "100")]
        if let cat = category.torznabIDs { items.append(URLQueryItem(name: "cat", value: cat)) }
        let parser = TorznabParser(source: name)
        return try parser.parse(try await fetch(try apiURL(items)))
    }
}

/// Parses Torznab RSS (items with `torznab:attr` extensions).
final class TorznabParser: NSObject, XMLParserDelegate {
    private let source: String
    private var results: [SearchResult] = []
    private var current: [String: String]?
    private var attrs: [String: String] = [:]
    private var text = ""
    private var errorMessage: String?

    init(source: String) { self.source = source }

    func parse(_ data: Data) throws -> [SearchResult] {
        let p = XMLParser(data: data)
        p.delegate = self
        if !p.parse(), errorMessage == nil {
            throw SearchError.server("Unreadable response: \(p.parserError?.localizedDescription ?? "invalid XML")")
        }
        if let errorMessage { throw SearchError.server(errorMessage) }
        return results
    }

    private static let rfc822: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f
    }()

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        text = ""
        switch name {
        case "error":
            errorMessage = a["description"] ?? "The indexer returned an error (code \(a["code"] ?? "?"))."
        case "item":
            current = [:]
            attrs = [:]
        case "enclosure" where current != nil:
            if let url = a["url"] { current?["enclosure"] = url }
            if let len = a["length"] { current?["enclosureLength"] = len }
        case "torznab:attr", "newznab:attr":
            if current != nil, let n = a["name"], let v = a["value"] { attrs[n] = v }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard current != nil else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "title", "link", "guid", "comments", "pubDate", "size":
            if !value.isEmpty { current?[name] = value }
        case "item":
            if let r = makeResult() { results.append(r) }
            current = nil
        default: break
        }
    }

    private func makeResult() -> SearchResult? {
        guard let c = current, let title = c["title"] else { return nil }
        var magnet = attrs["magneturl"]
        let link = c["link"] ?? c["enclosure"]
        if magnet == nil, let l = link, l.hasPrefix("magnet:") { magnet = l }
        let hash = attrs["infohash"]?.lowercased() ?? magnet.flatMap(Magnet.infoHash)

        var r = SearchResult(id: hash ?? "\(source):\(link ?? c["guid"] ?? title)", name: title)
        r.infoHash = hash
        r.magnet = magnet ?? hash.map { Magnet.make(hash: $0, name: title) }
        if let l = link, !l.hasPrefix("magnet:") { r.torrentURL = l }
        r.size = Int64(attrs["size"] ?? c["size"] ?? c["enclosureLength"] ?? "") ?? -1
        r.seeders = Int(attrs["seeders"] ?? "") ?? -1
        if let peers = Int(attrs["peers"] ?? ""), r.seeders >= 0 { r.leechers = max(0, peers - r.seeders) }
        if let l = Int(attrs["leechers"] ?? "") { r.leechers = l }
        r.downloads = Int(attrs["grabs"] ?? "") ?? -1
        r.published = c["pubDate"].flatMap(Self.rfc822.date(from:))
        r.pageURL = (c["comments"] ?? c["guid"]).flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil }
        r.sources = [source]
        if let cat = Int(attrs["category"] ?? "") { r.category = SearchCategory(torznabID: cat) }
        return r
    }
}

// MARK: - Keychain

enum SearchKeychain {
    private static let service = "Swarm Search Source"

    static func set(_ value: String, account: String) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(q as CFDictionary)
        guard !value.isEmpty else { return }
        var add = q
        add[kSecValueData] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                                  kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
