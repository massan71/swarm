import Foundation
import TorrentKit

/// Engine preferences, persisted in UserDefaults as JSON.
struct EnginePreferences: Codable, Equatable {
    var savePath = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path
    var listenPort = Int.random(in: 20000...60000)
    var downloadLimit = 0           // KiB/s, 0 = unlimited
    var uploadLimit = 0
    var altDownloadLimit = 1024
    var altUploadLimit = 256
    var altSpeedEnabled = false
    var dht = true
    var lsd = true
    var upnp = true
    var encryption = 0              // TKEncryption
    var queueing = true
    var maxActiveDownloads = 3
    var maxActiveUploads = 3
    var maxActiveTorrents = 5
    var stopAtRatio = false
    var maxRatio = 2.0

    private static let key = "enginePreferences"

    static func load() -> EnginePreferences {
        if let data = UserDefaults.standard.data(forKey: key),
           let prefs = try? JSONDecoder().decode(EnginePreferences.self, from: data) {
            return prefs
        }
        let fresh = EnginePreferences()
        fresh.save()   // pin the random listen port
        return fresh
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    var effectiveDownloadLimit: Int { altSpeedEnabled ? altDownloadLimit : downloadLimit }
    var effectiveUploadLimit: Int { altSpeedEnabled ? altUploadLimit : uploadLimit }

    var sessionSettings: TKSettings {
        let s = TKSettings()
        s.listenPort = listenPort
        s.downloadLimit = max(0, effectiveDownloadLimit) * 1024
        s.uploadLimit = max(0, effectiveUploadLimit) * 1024
        s.dht = dht
        s.lsd = lsd
        s.upnp = upnp
        s.encryption = TKEncryption(rawValue: encryption) ?? .prefer
        s.queueing = queueing
        s.maxActiveDownloads = maxActiveDownloads
        s.maxActiveUploads = maxActiveUploads
        s.maxActiveTorrents = maxActiveTorrents
        return s
    }
}

/// Categories, tags and per-torrent metadata, stored next to the engine state.
struct LibraryStore: Codable {
    var categories: [String] = []
    var meta: [String: TorrentMeta] = [:]

    static var url: URL { AppModel.stateDirectory.appending(path: "library.json") }

    static func load() -> LibraryStore {
        guard let data = try? Data(contentsOf: url),
              let lib = try? JSONDecoder().decode(LibraryStore.self, from: data) else { return LibraryStore() }
        return lib
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: Self.url, options: .atomic) }
    }

    var tags: [String] { Array(Set(meta.values.flatMap(\.tags))).sorted() }
}
