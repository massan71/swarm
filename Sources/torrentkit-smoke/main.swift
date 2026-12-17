// Headless smoke test for the embedded engine:
//   swift run torrentkit-smoke <torrent-url-or-magnet> <save-dir> [seconds]
// Adds the torrent, reports progress, then removes it and its data.
import Foundation
import TorrentKit

let args = CommandLine.arguments

// `torrentkit-smoke --persist`: add a stopped magnet, restart the engine, check it was restored.
if args.count == 2, args[1] == "--persist" {
    let dir = FileManager.default.temporaryDirectory.appending(path: "torrentkit-persist-\(getpid())").path
    let magnet = "magnet:?xt=urn:btih:dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c&dn=Big+Buck+Bunny"
    let o = TKAddOptions()
    o.stopped = true
    o.savePath = FileManager.default.temporaryDirectory.path
    var s = try TKSession(stateDirectory: dir, settings: TKSettings())
    let h = try s.addMagnet(magnet, options: o)
    sleep(1)
    s.shutdown()
    s = try TKSession(stateDirectory: dir, settings: TKSettings())
    sleep(2)
    let restored = s.torrents().first { $0.infoHash == h }
    print("restored: \(restored.map { "\($0.name) [\($0.state)]" } ?? "MISSING")")
    s.removeTorrents([h], deleteFiles: false)
    s.shutdown()
    try? FileManager.default.removeItem(atPath: dir)
    exit(restored?.state == "stoppedDL" ? 0 : 1)
}

guard args.count >= 3 else {
    print("usage: torrentkit-smoke <torrent-url-or-magnet> <save-dir> [seconds]")
    exit(2)
}
let source = args[1], saveDir = args[2]
let seconds = args.count > 3 ? Int(args[3]) ?? 30 : 30
let state = FileManager.default.temporaryDirectory.appending(path: "torrentkit-smoke-\(getpid())").path

let settings = TKSettings()
settings.listenPort = Int.random(in: 40000...60000)
let session = try TKSession(stateDirectory: state, settings: settings)
session.errorHandler = { print("engine error:", $0) }

let opts = TKAddOptions()
opts.savePath = saveDir
let hash: String
if source.hasPrefix("magnet:") {
    hash = try session.addMagnet(source, options: opts)
} else {
    let data = try Data(contentsOf: URL(string: source)!)
    hash = try session.addTorrentData(data, options: opts)
}
print("added \(hash)")

var best: Int64 = 0
for i in 1...seconds {
    sleep(1)
    guard let t = session.torrents().first(where: { $0.infoHash == hash }) else { continue }
    best = max(best, t.wantedDone)
    if i % 5 == 0 || i == seconds {
        let s = session.stats()
        print(String(format: "%3ds  %@  %5.1f%%  ↓ %6.0f KiB/s  peers %d/%d  dht %d",
                     i, t.state, t.progress * 100, Double(t.downloadRate) / 1024, t.numSeeds, t.numPeers, s.dhtNodes))
    }
}
if let t = session.torrents().first(where: { $0.infoHash == hash }) {
    print("name: \(t.name)  size: \(t.totalSize)  files: \(session.files(forTorrent: hash).count)  trackers: \(session.trackers(forTorrent: hash).count)  peers: \(session.peers(forTorrent: hash).count)")
}
print("downloaded \(best) bytes")
session.removeTorrents([hash], deleteFiles: true)
sleep(2)
session.shutdown()
try? FileManager.default.removeItem(atPath: state)
exit(best > 0 ? 0 : 1)
