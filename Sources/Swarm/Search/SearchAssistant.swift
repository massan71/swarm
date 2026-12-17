import Foundation

/// Optional AI help for search, through Ollama: a local install (no key) or Ollama Cloud (API key).
///  • Understands plain-language requests ("the new ubuntu lts for my raspberry pi") and turns them
///    into search terms and a category.
///  • Re-ranks the top results by how well they match what was asked, and flags likely fakes
///    (a film that's an .exe, a size far too small for what it claims to be).
/// Requests to Ollama Cloud follow the search route (Tor, VPN proxy); a local Ollama is reached directly.
@Observable @MainActor
final class SearchAssistant {
    struct Settings: Codable, Equatable {
        var enabled = false
        var endpoint = SearchAssistant.cloudEndpoint
        var model = "gpt-oss:20b"
        var rewriteQueries = true
        var rerankResults = true
    }

    nonisolated static let cloudEndpoint = "https://ollama.com"
    nonisolated static let localEndpoint = "http://localhost:11434"
    private struct ChatReply: Decodable { struct Msg: Decodable { let content: String }; let message: Msg }
    private static let settingsKey = "searchAssistant"
    private static let keychainAccount = "ollama-api-key"

    private(set) var settings: Settings
    private(set) var models: [String] = []

    init() {
        settings = UserDefaults.standard.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    func update(_ change: (inout Settings) -> Void) {
        var s = settings
        change(&s)
        guard s != settings else { return }
        settings = s
        if let data = try? JSONEncoder().encode(s) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
    }

    var apiKey: String {
        get { SearchKeychain.get(Self.keychainAccount) ?? "" }
        set { SearchKeychain.set(newValue, account: Self.keychainAccount) }
    }

    var isCloud: Bool { !(URL(string: settings.endpoint).map(SearchNetwork.isLocal) ?? false) }
    var isUsable: Bool { settings.enabled && !settings.model.isEmpty && (!isCloud || !apiKey.isEmpty) }
    var rewrites: Bool { isUsable && settings.rewriteQueries }
    var reranks: Bool { isUsable && settings.rerankResults }

    // MARK: Ollama API

    private func request(_ path: String, body: [String: Any]?, timeout: TimeInterval) throws -> URLRequest {
        guard let base = URL(string: settings.endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))) else {
            throw SearchError.badURL
        }
        var r = URLRequest(url: base.appending(path: path))
        r.timeoutInterval = timeout
        let key = apiKey
        if !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return r
    }

    /// Models the endpoint offers (`/api/tags`). Also serves as the connection test.
    @discardableResult
    func refreshModels() async throws -> [String] {
        let data = try await SearchNetwork.data(for: try request("api/tags", body: nil, timeout: 20))
        struct Tags: Decodable { struct M: Decodable { let name: String }; let models: [M] }
        models = try JSONDecoder().decode(Tags.self, from: data).models.map(\.name).sorted()
        return models
    }

    /// One structured chat call: the reply is JSON matching `schema`.
    private func ask<T: Decodable>(_ system: String, _ user: String, schema: [String: Any], timeout: TimeInterval) async throws -> T {
        let body: [String: Any] = [
            "model": settings.model,
            "stream": false,
            "format": schema,
            "options": ["temperature": 0],
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        ]
        let data = try await SearchNetwork.data(for: try request("api/chat", body: body, timeout: timeout))
        let content = try JSONDecoder().decode(ChatReply.self, from: data).message.content
        guard let json = content.data(using: .utf8) else { throw SearchError.server("Empty reply from the model.") }
        do { return try JSONDecoder().decode(T.self, from: json) }
        catch { throw SearchError.server("The model's reply wasn't in the expected format.") }
    }

    // MARK: Query understanding

    struct Plan: Decodable, Equatable {
        var query: String
        var category: String
    }

    func plan(_ text: String) async throws -> (query: String, category: SearchCategory?) {
        let cats = SearchCategory.allCases.map(\.rawValue)
        let system = """
        You turn a request into keywords for a torrent search engine that matches words in torrent names.
        Return the fewest distinctive words that would appear in the torrent's name: title, version, year, \
        edition, resolution, platform. Drop filler words ("I want", "download", "torrent", "please", "the latest").
        If the request names something without a version, keep it general rather than guessing a number.
        If the request is already a good keyword search, return it unchanged.
        category is one of: \(cats.joined(separator: ", ")). Use "all" unless the request clearly asks for one kind.
        """
        let schema: [String: Any] = [
            "type": "object",
            "properties": ["query": ["type": "string"], "category": ["type": "string", "enum": cats]],
            "required": ["query", "category"],
        ]
        let p: Plan = try await ask(system, text, schema: schema, timeout: 30)
        let q = p.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let cat = SearchCategory(rawValue: p.category).flatMap { $0 == .all ? nil : $0 }
        return (q.isEmpty ? text : q, cat)
    }

    // MARK: Re-ranking

    struct Judgement: Decodable {
        var i: Int
        var score: Int
        var warning: String?
    }
    private struct Judgements: Decodable { var results: [Judgement] }

    /// Scores 0–10 for how well each result matches the request, plus a short warning for likely fakes.
    func judge(request: String, results: [SearchResult]) async throws -> [String: Judgement] {
        let lines = results.enumerated().map { i, r in
            let size = r.size >= 0 ? Fmt.bytes(r.size) : "unknown size"
            return "\(i). \(r.name) | \(size) | \(r.category.title) | from \(r.sources.joined(separator: ", "))"
        }
        let system = """
        You rate torrent search results for a user. For each numbered result give:
        - score: 0-10, how well it matches what the user asked for (10 = exactly the requested item and \
        version; lower for other versions, partial packs, unrelated items).
        - warning: only if the result looks fake or harmful (e.g. a video or music release that is an .exe, \
        .scr or .zip with a password, or a size that is implausible for what it claims to be); a few words, \
        otherwise an empty string.
        Rate every result. Never invent results.
        """
        let user = "Request: \(request)\n\nResults:\n" + lines.joined(separator: "\n")
        let schema: [String: Any] = [
            "type": "object",
            "properties": ["results": ["type": "array", "items": [
                "type": "object",
                "properties": ["i": ["type": "integer"], "score": ["type": "integer"], "warning": ["type": "string"]],
                "required": ["i", "score"],
            ]]],
            "required": ["results"],
        ]
        let j: Judgements = try await ask(system, user, schema: schema, timeout: 90)
        var out: [String: Judgement] = [:]
        for var item in j.results where results.indices.contains(item.i) {
            item.score = min(10, max(0, item.score))
            if item.warning?.trimmingCharacters(in: .whitespaces).isEmpty == true { item.warning = nil }
            out[results[item.i].id] = item
        }
        return out
    }
}
