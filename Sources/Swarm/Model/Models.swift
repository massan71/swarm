import Foundation
import SwiftUI

struct Torrent: Identifiable, Hashable {
    let id: String
    var name: String
    var size: Int64
    var totalSize: Int64
    var progress: Double
    var dlspeed: Int64
    var upspeed: Int64
    var numSeeds: Int
    var numComplete: Int
    var numLeechs: Int
    var numIncomplete: Int
    var ratio: Double
    var eta: Int64
    var state: String
    var category: String
    var tags: [String]
    var addedOn: Int64
    var completionOn: Int64
    var savePath: String
    var contentPath: String
    var downloaded: Int64
    var uploaded: Int64
    var amountLeft: Int64
    var tracker: String
    var magnetURI: String
    var priority: Int
    var availability: Double
    var sequential: Bool
    var forceStart: Bool

    init(hash: String, raw r: [String: Any]) {
        id = hash
        name = jString(r["name"])
        size = jInt64(r["size"])
        totalSize = jInt64(r["total_size"])
        progress = jDouble(r["progress"])
        dlspeed = jInt64(r["dlspeed"])
        upspeed = jInt64(r["upspeed"])
        numSeeds = jInt(r["num_seeds"])
        numComplete = jInt(r["num_complete"])
        numLeechs = jInt(r["num_leechs"])
        numIncomplete = jInt(r["num_incomplete"])
        ratio = jDouble(r["ratio"])
        eta = jInt64(r["eta"])
        state = jString(r["state"])
        category = jString(r["category"])
        tags = jString(r["tags"]).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        addedOn = jInt64(r["added_on"])
        completionOn = jInt64(r["completion_on"])
        savePath = jString(r["save_path"])
        contentPath = jString(r["content_path"])
        downloaded = jInt64(r["downloaded"])
        uploaded = jInt64(r["uploaded"])
        amountLeft = jInt64(r["amount_left"])
        tracker = jString(r["tracker"])
        magnetURI = jString(r["magnet_uri"])
        priority = jInt(r["priority"])
        availability = jDouble(r["availability"])
        sequential = jBool(r["seq_dl"])
        forceStart = jBool(r["force_start"])
    }

    // MARK: State classification (mirrors qBittorrent's TorrentFilter semantics)

    var isStopped: Bool { state.hasPrefix("paused") || state.hasPrefix("stopped") }
    var isErrored: Bool { state == "error" || state == "missingFiles" }
    var isChecking: Bool { state.hasPrefix("checking") }
    var isComplete: Bool { progress >= 1 }
    var isSeeding: Bool { ["uploading", "stalledUP", "forcedUP", "queuedUP"].contains(state) }
    var isDownloading: Bool {
        ["downloading", "metaDL", "forcedMetaDL", "stalledDL", "forcedDL", "queuedDL", "allocating"].contains(state)
    }
    var isActive: Bool { dlspeed > 0 || upspeed > 0 }

    var statusText: String {
        switch state {
        case "error": return "Error"
        case "missingFiles": return "Missing Files"
        case "uploading", "forcedUP": return forceStart ? "[F] Seeding" : "Seeding"
        case "stalledUP": return "Seeding"
        case "queuedUP": return "Queued"
        case "pausedUP", "stoppedUP": return "Completed"
        case "checkingUP", "checkingDL", "checkingResumeData": return "Checking"
        case "allocating": return "Allocating"
        case "downloading", "forcedDL": return forceStart ? "[F] Downloading" : "Downloading"
        case "metaDL", "forcedMetaDL": return "Fetching Metadata"
        case "stalledDL": return "Stalled"
        case "queuedDL": return "Queued"
        case "pausedDL", "stoppedDL": return "Stopped"
        case "moving": return "Moving"
        default: return state.isEmpty ? "Unknown" : state
        }
    }

    var statusSymbol: String {
        if isErrored { return "exclamationmark.triangle.fill" }
        if isChecking { return "arrow.triangle.2.circlepath" }
        if isStopped { return isComplete ? "checkmark.circle.fill" : "pause.circle.fill" }
        if state.hasPrefix("queued") { return "clock.fill" }
        if isSeeding { return "arrow.up.circle.fill" }
        if state == "stalledDL" { return "arrow.down.circle" }
        return "arrow.down.circle.fill"
    }

    var statusColor: Color {
        if isErrored { return .red }
        if isChecking || state.hasPrefix("queued") { return .orange }
        if isStopped { return isComplete ? .green : .secondary }
        if isSeeding { return .green }
        if state == "stalledDL" { return .secondary }
        return .blue
    }
}

enum StatusFilter: String, CaseIterable, Identifiable, Hashable {
    case all, downloading, seeding, completed, stopped, active, inactive, errored
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .downloading: "Downloading"
        case .seeding: "Seeding"
        case .completed: "Completed"
        case .stopped: "Stopped"
        case .active: "Active"
        case .inactive: "Inactive"
        case .errored: "Errored"
        }
    }

    var symbol: String {
        switch self {
        case .all: "tray.full"
        case .downloading: "arrow.down.circle"
        case .seeding: "arrow.up.circle"
        case .completed: "checkmark.circle"
        case .stopped: "pause.circle"
        case .active: "bolt.circle"
        case .inactive: "moon.circle"
        case .errored: "exclamationmark.triangle"
        }
    }

    func matches(_ t: Torrent) -> Bool {
        switch self {
        case .all: true
        case .downloading: t.isDownloading || (t.isStopped && !t.isComplete)
        case .seeding: t.isSeeding
        case .completed: t.isComplete
        case .stopped: t.isStopped
        case .active: t.isActive
        case .inactive: !t.isActive
        case .errored: t.isErrored
        }
    }
}

enum SidebarItem: Hashable {
    case status(StatusFilter)
    case category(String)   // "" = uncategorized
    case tag(String)
}

struct ServerState {
    var dlSpeed: Int64 = 0
    var upSpeed: Int64 = 0
    var dlSession: Int64 = 0
    var upSession: Int64 = 0
    var dlLimit: Int64 = 0
    var upLimit: Int64 = 0
    var freeSpace: Int64 = -1
    var connectionStatus = "disconnected"
    var dhtNodes = 0
    var altSpeedEnabled = false

    init() {}
    init(raw r: [String: Any]) {
        dlSpeed = jInt64(r["dl_info_speed"])
        upSpeed = jInt64(r["up_info_speed"])
        dlSession = jInt64(r["dl_info_data"])
        upSession = jInt64(r["up_info_data"])
        dlLimit = jInt64(r["dl_rate_limit"])
        upLimit = jInt64(r["up_rate_limit"])
        freeSpace = r["free_space_on_disk"] == nil ? -1 : jInt64(r["free_space_on_disk"])
        connectionStatus = jString(r["connection_status"])
        dhtNodes = jInt(r["dht_nodes"])
        altSpeedEnabled = jBool(r["use_alt_speed_limits"])
    }
}

struct TorrentFile: Identifiable, Hashable {
    let id: Int
    var name: String
    var size: Int64
    var progress: Double
    var priority: Int
    var availability: Double

    init(raw r: [String: Any], fallbackIndex: Int) {
        id = r["index"] == nil ? fallbackIndex : jInt(r["index"])
        name = jString(r["name"])
        size = jInt64(r["size"])
        progress = jDouble(r["progress"])
        priority = jInt(r["priority"])
        availability = jDouble(r["availability"])
    }

    static let priorities: [(Int, String)] = [(0, "Don't Download"), (1, "Normal"), (6, "High"), (7, "Maximum")]
    var priorityName: String { Self.priorities.first { $0.0 == priority }?.1 ?? "Mixed" }
}

struct Tracker: Identifiable, Hashable {
    var id: String { url }
    var url: String
    var status: Int
    var tier: String
    var seeds: Int
    var peers: Int
    var leeches: Int
    var downloaded: Int
    var message: String

    init(raw r: [String: Any]) {
        url = jString(r["url"])
        status = jInt(r["status"])
        tier = jString(r["tier"])
        seeds = jInt(r["num_seeds"])
        peers = jInt(r["num_peers"])
        leeches = jInt(r["num_leeches"])
        downloaded = jInt(r["num_downloaded"])
        message = jString(r["msg"])
    }

    var statusText: String {
        switch status {
        case 0: "Disabled"
        case 1: "Not Contacted"
        case 2: "Working"
        case 3: "Updating"
        case 4: "Not Working"
        default: "—"
        }
    }
    var statusColor: Color {
        switch status {
        case 2: .green
        case 3: .orange
        case 4: .red
        default: .secondary
        }
    }
}

struct Peer: Identifiable, Hashable {
    let id: String
    var ip: String
    var port: Int
    var client: String
    var country: String
    var progress: Double
    var dlSpeed: Int64
    var upSpeed: Int64
    var downloaded: Int64
    var uploaded: Int64
    var connection: String
    var flags: String

    init(key: String, raw r: [String: Any]) {
        id = key
        ip = jString(r["ip"])
        port = jInt(r["port"])
        client = jString(r["client"])
        country = jString(r["country_code"])
        progress = jDouble(r["progress"])
        dlSpeed = jInt64(r["dl_speed"])
        upSpeed = jInt64(r["up_speed"])
        downloaded = jInt64(r["downloaded"])
        uploaded = jInt64(r["uploaded"])
        connection = jString(r["connection"])
        flags = jString(r["flags"])
    }

    var flagEmoji: String {
        let base: UInt32 = 127397
        var s = ""
        for v in country.uppercased().unicodeScalars {
            if let u = UnicodeScalar(base + v.value) { s.unicodeScalars.append(u) }
        }
        return s
    }
}
