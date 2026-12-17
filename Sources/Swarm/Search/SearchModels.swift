import Foundation

/// The same categories as qBittorrent's search (nova3), plus "Other" for datasets and the like.
enum SearchCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case all, movies, tv, anime, music, games, software, books, pictures, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .tv: "TV"
        case .anime: "Anime"
        case .music: "Music"
        case .games: "Games"
        case .software: "Software"
        case .books: "Books"
        case .pictures: "Pictures"
        case .other: "Other"
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .movies: "film"
        case .tv: "tv"
        case .anime: "sparkles.tv"
        case .music: "music.note"
        case .games: "gamecontroller"
        case .software: "app.badge"
        case .books: "book"
        case .pictures: "photo"
        case .other: "doc"
        }
    }

    /// Torznab/Newznab category IDs (https://torznab.github.io/spec-1.3-draft/torznab/).
    var torznabIDs: String? {
        switch self {
        case .all: nil
        case .movies: "2000"
        case .tv: "5000"
        case .anime: "5070"
        case .music: "3000"
        case .games: "1000,4050"
        case .software: "4000"
        case .books: "7000"
        case .pictures, .other: "8000"
        }
    }

    init(torznabID id: Int) {
        switch id {
        case 5070: self = .anime
        case 4050, 1000..<2000: self = .games
        case 2000..<3000: self = .movies
        case 5000..<6000: self = .tv
        case 3000..<4000: self = .music
        case 4000..<5000: self = .software
        case 7000..<8000: self = .books
        default: self = .other
        }
    }

    /// nova3's category name; qBittorrent plugins skip categories they don't support.
    var novaName: String { self == .other ? "all" : rawValue }

    /// Saved tabs from before the categories were split decode as the closest new one.
    init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "video": self = .movies
        case "audio": self = .music
        case "images": self = .pictures
        default: self = SearchCategory(rawValue: raw) ?? .all
        }
    }
}

struct SearchResult: Identifiable, Hashable, Sendable, Codable {
    /// Info-hash when known (lets results from different sources merge), else source + link.
    var id: String
    var name: String
    var size: Int64 = -1
    var seeders: Int = -1
    var leechers: Int = -1
    var published: Date?
    var infoHash: String?
    var magnet: String?
    var torrentURL: String?
    var pageURL: URL?
    var category: SearchCategory = .other
    var sources: [String] = []
    /// Served by HTTP web seeds (e.g. Internet Archive), so it downloads even with no peers.
    var webSeeded = false
    var downloads: Int = -1
    var relevance: Double = 0
    /// Unique peers found by a live DHT lookup, -1 until answered.
    var dhtPeers: Int = -1
    /// qBittorrent plugin that produced a non-magnet link: the .torrent is fetched with that
    /// plugin's own downloader (nova2dl), since many sites need cookies or a scraped page.
    var plugin: String?
    /// Ollama's judgement: 0–10 match score, and a warning for likely fakes.
    var aiScore: Int?
    var aiWarning: String?

    /// Web-seeded torrents add best from their .torrent (it lists the HTTP seeds); others from the magnet.
    var addLink: String? { webSeeded ? (torrentURL ?? magnet) : (magnet ?? torrentURL) }

    // Sortable keys for Table
    var sizeKey: Int64 { size }
    var seedKey: Int { webSeeded ? max(seeders, 0) + 1_000_000 : seeders }
    var dhtKey: Int { dhtPeers }
    /// Best estimate of swarm size: indexer seeders or live DHT peers.
    var swarm: Int { max(seeders, dhtPeers) }
    var leechKey: Int { leechers }
    var dateKey: Double { published?.timeIntervalSince1970 ?? 0 }
    var sourceKey: String { sources.joined(separator: ", ") }

    enum Health { case excellent, good, poor, dead, unknown, webSeed }
    var health: Health {
        if webSeeded { return .webSeed }
        switch swarm {
        case ..<0: return .unknown
        case 0: return .dead
        case 1..<5: return .poor
        case 5..<50: return .good
        default: return .excellent
        }
    }

    /// Combine the same torrent found by several sources.
    /// Hand-curated catalogues whose titles are the official release names.
    static let curatedSources: Set<String> = ["FOSS Torrents", "Academic Torrents"]

    mutating func merge(_ other: SearchResult) {
        if Self.curatedSources.isDisjoint(with: sources), !Self.curatedSources.isDisjoint(with: other.sources) {
            name = other.name
        }
        sources = Array(Set(sources + other.sources)).sorted()
        seeders = max(seeders, other.seeders)
        leechers = max(leechers, other.leechers)
        if size < 0 { size = other.size }
        if published == nil { published = other.published }
        if magnet == nil { magnet = other.magnet }
        if infoHash == nil { infoHash = other.infoHash }
        if torrentURL == nil { torrentURL = other.torrentURL; plugin = other.plugin }
        if pageURL == nil { pageURL = other.pageURL }
        if category == .other { category = other.category }
        webSeeded = webSeeded || other.webSeeded
        downloads = max(downloads, other.downloads)
        if aiScore == nil { aiScore = other.aiScore; aiWarning = other.aiWarning }
    }
}

enum Magnet {
    /// Extracts a lowercase hex v1 info-hash from a magnet link (hex or base32 form).
    static func infoHash(_ magnet: String) -> String? {
        guard let comps = URLComponents(string: magnet) else { return nil }
        for item in comps.queryItems ?? [] where item.name == "xt" {
            guard let v = item.value, v.lowercased().hasPrefix("urn:btih:") else { continue }
            let h = String(v.dropFirst(9))
            if h.count == 40, h.allSatisfy(\.isHexDigit) { return h.lowercased() }
            if h.count == 32, let bytes = base32(h) { return bytes.map { String(format: "%02x", $0) }.joined() }
        }
        return nil
    }

    static func make(hash: String, name: String, trackers: [String] = [], webSeeds: [String] = []) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
        var link = "magnet:?xt=urn:btih:\(hash)&dn=\(enc(name))"
        for t in trackers { link += "&tr=\(enc(t))" }
        for w in webSeeds { link += "&ws=\(enc(w))" }
        return link
    }

    private static func base32(_ s: String) -> [UInt8]? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var buffer = 0, bits = 0
        var out: [UInt8] = []
        for c in s.uppercased() {
            guard let v = alphabet.firstIndex(of: c) else { return nil }
            buffer = (buffer << 5) | v
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> bits) & 0xff))
            }
        }
        return out.count == 20 ? out : nil
    }
}
