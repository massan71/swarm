import Foundation
import SwiftUI
import TorrentKit

struct Torrent: Identifiable, Hashable {
    let id: String
    var name: String
    var size: Int64            // wanted bytes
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
    var downloaded: Int64      // all-time
    var uploaded: Int64        // all-time
    var sessionDownloaded: Int64
    var sessionUploaded: Int64
    var amountLeft: Int64
    var wasted: Int64
    var tracker: String
    var availability: Double
    var sequential: Bool
    var forceStart: Bool
    var connections: Int
    var connectionsLimit: Int
    var piecesHave: Int
    var queuePosition: Int
    var activeSeconds: Int64
    var seedingSeconds: Int64
    var errorMessage: String

    init(_ s: TKTorrentStatus, meta: TorrentMeta?) {
        id = s.infoHash
        name = s.name
        size = s.wantedSize
        totalSize = s.totalSize
        progress = s.progress
        dlspeed = s.downloadRate
        upspeed = s.uploadRate
        numSeeds = Int(s.numSeeds)
        numComplete = Int(s.numComplete)
        numLeechs = Int(s.numPeers)
        numIncomplete = Int(s.numIncomplete)
        ratio = s.ratio
        eta = s.eta
        state = s.state
        category = meta?.category ?? ""
        tags = meta?.tags ?? []
        addedOn = s.addedTime
        completionOn = s.completedTime
        savePath = s.savePath
        contentPath = s.contentPath
        downloaded = s.allTimeDownload
        uploaded = s.allTimeUpload
        sessionDownloaded = s.sessionDownload
        sessionUploaded = s.sessionUpload
        amountLeft = max(0, s.wantedSize - s.wantedDone)
        wasted = s.wasted
        tracker = s.currentTracker
        availability = s.availability
        sequential = s.sequential
        forceStart = s.forced
        connections = Int(s.numConnections)
        connectionsLimit = Int(s.connectionsLimit)
        piecesHave = Int(s.piecesHave)
        queuePosition = Int(s.queuePosition)
        activeSeconds = s.activeSeconds
        seedingSeconds = s.seedingSeconds
        errorMessage = s.errorMessage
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
    case search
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
}

/// Swarm-side metadata libtorrent doesn't track.
struct TorrentMeta: Codable, Hashable {
    var category = ""
    var tags: [String] = []
}

struct TorrentFile: Identifiable, Hashable {
    let id: Int
    var name: String
    var size: Int64
    var progress: Double
    var priority: Int
    var availability: Double

    init(_ f: TKFile) {
        id = Int(f.index)
        name = f.path
        size = f.size
        progress = f.progress
        priority = Int(f.priority)
        availability = 0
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

    init(_ t: TKTracker) {
        url = t.url
        status = Int(t.status)
        tier = String(t.tier)
        seeds = Int(t.seeds)
        peers = Int(t.leeches)
        leeches = Int(t.leeches)
        downloaded = Int(t.downloaded)
        message = t.message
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

    init(_ p: TKPeer) {
        id = "\(p.address):\(p.port)"
        ip = p.address
        port = Int(p.port)
        client = p.client
        country = ""
        progress = p.progress
        dlSpeed = p.downloadRate
        upSpeed = p.uploadRate
        downloaded = p.downloaded
        uploaded = p.uploaded
        connection = p.connection
        flags = p.flags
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
