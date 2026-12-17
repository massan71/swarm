import Foundation

enum QBError: LocalizedError {
    case badResponse
    case http(Int, String)
    case loginFailed
    case bannedIP

    var errorDescription: String? {
        switch self {
        case .badResponse: "The server sent an unexpected response."
        case .http(let code, let body): "HTTP \(code)\(body.isEmpty ? "" : ": \(body)")"
        case .loginFailed: "Login failed: wrong username or password."
        case .bannedIP: "This client's IP is temporarily banned after too many failed logins."
        }
    }
}

/// Thin async client for qBittorrent's Web API v2.
/// https://github.com/qbittorrent/qBittorrent/wiki/WebUI-API-(qBittorrent-5.0)
final class QBClient: @unchecked Sendable {
    struct Config: Equatable {
        var baseURL: URL
        var username: String
        var password: String
    }

    let config: Config
    private let session: URLSession
    /// qBittorrent 5 renamed pause/resume to stop/start; detect on first 404.
    private var legacyStartStop = false

    init(config: Config) {
        self.config = config
        let c = URLSessionConfiguration.ephemeral  // private, per-client cookie jar for the SID
        c.timeoutIntervalForRequest = 20
        c.httpCookieAcceptPolicy = .always
        session = URLSession(configuration: c)
    }

    // MARK: - Transport

    private var origin: String {
        var comps = URLComponents()
        comps.scheme = config.baseURL.scheme
        comps.host = config.baseURL.host
        comps.port = config.baseURL.port
        return comps.string ?? config.baseURL.absoluteString
    }

    private func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var u = config.baseURL.appending(path: "api/v2/" + path)
        if !query.isEmpty {
            u.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) })
        }
        return u
    }

    static func formEncode(_ params: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let s = params.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)"
        }.joined(separator: "&")
        return Data(s.utf8)
    }

    private func send(_ request: URLRequest, allowRelogin: Bool = true) async throws -> Data {
        var req = request
        req.setValue(config.baseURL.absoluteString, forHTTPHeaderField: "Referer")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw QBError.badResponse }
        if http.statusCode == 403 || http.statusCode == 401, allowRelogin {
            try await login()
            return try await send(request, allowRelogin: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw QBError.http(http.statusCode, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        }
        return data
    }

    @discardableResult
    func get(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        try await send(URLRequest(url: url(path, query)))
    }

    @discardableResult
    func post(_ path: String, _ form: [String: String] = [:]) async throws -> Data {
        var req = URLRequest(url: url(path))
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formEncode(form)
        return try await send(req)
    }

    private func json(_ data: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    // MARK: - Auth & app

    func login() async throws {
        var req = URLRequest(url: url("auth/login"))
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue(config.baseURL.absoluteString, forHTTPHeaderField: "Referer")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.httpBody = Self.formEncode(["username": config.username, "password": config.password])
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw QBError.badResponse }
        if http.statusCode == 403 { throw QBError.bannedIP }
        // qBittorrent ≤ 5.1 answers 200 "Ok."/"Fails."; newer versions answer an empty 2xx or 401.
        let body = String(data: data, encoding: .utf8) ?? ""
        guard (200..<300).contains(http.statusCode), !body.hasPrefix("Fails") else { throw QBError.loginFailed }
    }

    func appVersion() async throws -> String {
        String(data: try await get("app/version"), encoding: .utf8) ?? ""
    }

    func preferences() async throws -> [String: Any] {
        (try json(try await get("app/preferences")) as? [String: Any]) ?? [:]
    }

    func setPreferences(_ prefs: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: prefs)
        try await post("app/setPreferences", ["json": String(decoding: data, as: UTF8.self)])
    }

    func defaultSavePath() async throws -> String {
        String(data: try await get("app/defaultSavePath"), encoding: .utf8) ?? ""
    }

    // MARK: - Sync

    func mainData(rid: Int) async throws -> [String: Any] {
        (try json(try await get("sync/maindata", ["rid": String(rid)])) as? [String: Any]) ?? [:]
    }

    func properties(_ hash: String) async throws -> [String: Any] {
        (try json(try await get("torrents/properties", ["hash": hash])) as? [String: Any]) ?? [:]
    }

    func files(_ hash: String) async throws -> [TorrentFile] {
        let arr = (try json(try await get("torrents/files", ["hash": hash])) as? [[String: Any]]) ?? []
        return arr.enumerated().map { TorrentFile(raw: $1, fallbackIndex: $0) }
    }

    func trackers(_ hash: String) async throws -> [Tracker] {
        let arr = (try json(try await get("torrents/trackers", ["hash": hash])) as? [[String: Any]]) ?? []
        return arr.map(Tracker.init(raw:))
    }

    func peers(_ hash: String) async throws -> [Peer] {
        let obj = (try json(try await get("sync/torrentPeers", ["hash": hash, "rid": "0"])) as? [String: Any]) ?? [:]
        let peers = (obj["peers"] as? [String: [String: Any]]) ?? [:]
        return peers.map { Peer(key: $0.key, raw: $0.value) }
    }

    // MARK: - Torrent actions

    private func joined(_ hashes: [String]) -> String { hashes.isEmpty ? "all" : hashes.joined(separator: "|") }

    func start(_ hashes: [String]) async throws { try await startStop(hashes, modern: "start", legacy: "resume") }
    func stop(_ hashes: [String]) async throws { try await startStop(hashes, modern: "stop", legacy: "pause") }

    private func startStop(_ hashes: [String], modern: String, legacy: String) async throws {
        let form = ["hashes": joined(hashes)]
        if legacyStartStop { try await post("torrents/\(legacy)", form); return }
        do {
            try await post("torrents/\(modern)", form)
        } catch QBError.http(404, _) {
            legacyStartStop = true
            try await post("torrents/\(legacy)", form)
        }
    }

    func delete(_ hashes: [String], deleteFiles: Bool) async throws {
        try await post("torrents/delete", ["hashes": joined(hashes), "deleteFiles": deleteFiles ? "true" : "false"])
    }

    func recheck(_ hashes: [String]) async throws { try await post("torrents/recheck", ["hashes": joined(hashes)]) }
    func reannounce(_ hashes: [String]) async throws { try await post("torrents/reannounce", ["hashes": joined(hashes)]) }

    func setForceStart(_ hashes: [String], _ value: Bool) async throws {
        try await post("torrents/setForceStart", ["hashes": joined(hashes), "value": value ? "true" : "false"])
    }

    func toggleSequential(_ hashes: [String]) async throws {
        try await post("torrents/toggleSequentialDownload", ["hashes": joined(hashes)])
    }

    func setCategory(_ hashes: [String], _ category: String) async throws {
        try await post("torrents/setCategory", ["hashes": joined(hashes), "category": category])
    }

    func createCategory(_ name: String, savePath: String = "") async throws {
        try await post("torrents/createCategory", ["category": name, "savePath": savePath])
    }

    func queue(_ hashes: [String], _ action: String) async throws {
        // action: topPrio, bottomPrio, increasePrio, decreasePrio
        try await post("torrents/\(action)", ["hashes": joined(hashes)])
    }

    func setFilePriority(_ hash: String, ids: [Int], priority: Int) async throws {
        try await post("torrents/filePrio", ["hash": hash, "id": ids.map(String.init).joined(separator: "|"), "priority": String(priority)])
    }

    func setLocation(_ hashes: [String], _ location: String) async throws {
        try await post("torrents/setLocation", ["hashes": joined(hashes), "location": location])
    }

    func rename(_ hash: String, _ name: String) async throws {
        try await post("torrents/rename", ["hash": hash, "name": name])
    }

    struct AddOptions {
        var savePath = ""
        var category = ""
        var startStopped = false
        var sequential = false
        var firstLastPiecePriority = false
    }

    func add(urls: [String], files: [(name: String, data: Data)], options: AddOptions) async throws {
        let boundary = "SwarmBoundary-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        if !urls.isEmpty { field("urls", urls.joined(separator: "\n")) }
        if !options.savePath.isEmpty { field("savepath", options.savePath) }
        if !options.category.isEmpty { field("category", options.category) }
        // "stopped" is qBittorrent 5, "paused" is 4.x. Sending both is harmless.
        field("stopped", options.startStopped ? "true" : "false")
        field("paused", options.startStopped ? "true" : "false")
        if options.sequential { field("sequentialDownload", "true") }
        if options.firstLastPiecePriority { field("firstLastPiecePrio", "true") }
        for f in files {
            let safeName = f.name.replacingOccurrences(of: "\"", with: "_")
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"torrents\"; filename=\"\(safeName)\"\r\nContent-Type: application/x-bittorrent\r\n\r\n".utf8))
            body.append(f.data)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: url("torrents/add"))
        req.httpMethod = "POST"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        let data = try await send(req)
        let text = String(data: data, encoding: .utf8) ?? ""
        if text.hasPrefix("Fails") { throw QBError.http(415, "The torrent could not be added (invalid file or link).") }
    }

    // MARK: - Transfer

    func toggleAltSpeed() async throws { try await post("transfer/toggleSpeedLimitsMode") }
    func setGlobalDownloadLimit(_ bytesPerSec: Int64) async throws { try await post("transfer/setDownloadLimit", ["limit": String(bytesPerSec)]) }
    func setGlobalUploadLimit(_ bytesPerSec: Int64) async throws { try await post("transfer/setUploadLimit", ["limit": String(bytesPerSec)]) }
}
