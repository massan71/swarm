import SwiftUI
import TorrentKit

struct InspectorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.selection.count == 1, let id = model.selection.first, let t = model.torrents[id] {
            TorrentDetailView(torrent: t)
                .id(id)
        } else {
            ContentUnavailableView(
                model.selection.isEmpty ? "No Selection" : "\(model.selection.count) Torrents Selected",
                systemImage: "info.circle",
                description: Text(model.selection.isEmpty ? "Select a torrent to see its details." : "Select a single torrent to see its details.")
            )
        }
    }
}

private enum DetailTab: String, CaseIterable, Identifiable {
    case general = "General", files = "Files", trackers = "Trackers", peers = "Peers"
    var id: String { rawValue }
}

struct TorrentDetailView: View {
    @Environment(AppModel.self) private var model
    let torrent: Torrent

    @State private var tab: DetailTab = .general
    @State private var info: TKTorrentInfo?
    @State private var files: [TorrentFile] = []
    @State private var trackers: [Tracker] = []
    @State private var peers: [Peer] = []

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(torrent.name).font(.headline).lineLimit(3).textSelection(.enabled)
                ProgressView(value: min(max(torrent.progress, 0), 1))
                    .tint(torrent.isComplete ? .green : .accentColor)
                HStack {
                    Label(torrent.statusText, systemImage: torrent.statusSymbol).foregroundStyle(torrent.statusColor)
                    Spacer()
                    Text("\(Fmt.bytes(torrent.size - torrent.amountLeft)) of \(Fmt.bytes(torrent.size))")
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .monospacedDigit()
            }
            .padding(12)

            Picker("", selection: $tab) {
                ForEach(DetailTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider()

            Group {
                switch tab {
                case .general: GeneralTab(torrent: torrent, info: info)
                case .files: FilesTab(hash: torrent.id, files: files) { await load() }
                case .trackers: TrackersTab(trackers: trackers)
                case .peers: PeersTab(peers: peers)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .task(id: tab) {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func load() async {
        let h = torrent.id
        switch tab {
        case .general:
            if info == nil || info?.numPieces == 0 { info = await model.engine { $0.info(forTorrent: h) } ?? nil }
        case .files:
            files = await model.engine { $0.files(forTorrent: h).map(TorrentFile.init) } ?? []
        case .trackers:
            trackers = await model.engine { $0.trackers(forTorrent: h).map(Tracker.init) } ?? []
        case .peers:
            let p = await model.engine { $0.peers(forTorrent: h).map(Peer.init) } ?? []
            peers = p.sorted { $0.dlSpeed + $0.upSpeed > $1.dlSpeed + $1.upSpeed }
        }
    }
}

private struct GeneralTab: View {
    let torrent: Torrent
    let info: TKTorrentInfo?

    var body: some View {
        Form {
            Section("Transfer") {
                row("Downloaded", "\(Fmt.bytes(torrent.downloaded)) (session \(Fmt.bytes(torrent.sessionDownloaded)))")
                row("Uploaded", "\(Fmt.bytes(torrent.uploaded)) (session \(Fmt.bytes(torrent.sessionUploaded)))")
                row("Ratio", Fmt.ratio(torrent.ratio))
                row("Download Speed", Fmt.speedAlways(torrent.dlspeed))
                row("Upload Speed", Fmt.speedAlways(torrent.upspeed))
                row("ETA", torrent.isComplete ? "—" : Fmt.eta(torrent.eta))
                row("Connections", torrent.connectionsLimit > 0 ? "\(torrent.connections) (limit \(torrent.connectionsLimit))" : "\(torrent.connections)")
                row("Seeds", "\(torrent.numSeeds) of \(torrent.numComplete)")
                row("Peers", "\(torrent.numLeechs) of \(torrent.numIncomplete)")
                row("Availability", torrent.availability < 0 ? "—" : String(format: "%.2f", torrent.availability))
                row("Wasted", Fmt.bytes(torrent.wasted))
                row("Time Active", Fmt.duration(torrent.activeSeconds))
                row("Seeding Time", Fmt.duration(torrent.seedingSeconds))
                if !torrent.errorMessage.isEmpty { row("Error", torrent.errorMessage) }
            }
            Section("Information") {
                row("Total Size", Fmt.bytes(torrent.totalSize))
                if let info, info.numPieces > 0 {
                    row("Pieces", "\(torrent.piecesHave) / \(info.numPieces) × \(Fmt.bytes(info.pieceSize))")
                    row("Created", Fmt.date(info.creationDate))
                    row("Created By", info.creator)
                    if !info.comment.isEmpty { row("Comment", info.comment) }
                }
                row("Save Path", torrent.savePath)
                row("Added", Fmt.date(torrent.addedOn))
                row("Completed", Fmt.date(torrent.completionOn))
                row("Hash", torrent.id)
                if !torrent.tracker.isEmpty { row("Tracker", torrent.tracker) }
            }
        }
        .formStyle(.grouped)
        .monospacedDigit()
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value.isEmpty ? "—" : value)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
                .lineLimit(3)
                .truncationMode(.middle)
        }
        .font(.callout)
    }
}

private struct FilesTab: View {
    @Environment(AppModel.self) private var model
    let hash: String
    let files: [TorrentFile]
    let reload: () async -> Void
    @State private var selection: Set<Int> = []

    var body: some View {
        Table(files, selection: $selection) {
            TableColumn("Name") { f in
                Text((f.name as NSString).lastPathComponent)
                    .foregroundStyle(f.priority == 0 ? .secondary : .primary)
                    .help(f.name)
            }
            .width(min: 120, ideal: 180)
            TableColumn("Size") { f in Text(Fmt.bytes(f.size)) }.width(min: 50, ideal: 70)
            TableColumn("Done") { f in Text(Fmt.percent(f.progress)) }.width(min: 40, ideal: 50)
            TableColumn("Priority") { f in Text(f.priorityName).foregroundStyle(.secondary) }.width(min: 60, ideal: 80)
        }
        .monospacedDigit()
        .contextMenu(forSelectionType: Int.self) { ids in
            ForEach(TorrentFile.priorities, id: \.0) { prio, name in
                Button(name) { setPriority(prio, ids) }
            }
        }
    }

    private func setPriority(_ priority: Int, _ ids: Set<Int>) {
        let target = ids.isEmpty ? selection : ids
        guard !target.isEmpty else { return }
        Task {
            await model.setFilePriority(hash, files: Array(target), priority: priority)
            await reload()
        }
    }
}

private struct TrackersTab: View {
    let trackers: [Tracker]

    var body: some View {
        List(trackers) { t in
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Circle().fill(t.statusColor).frame(width: 7, height: 7)
                    Text(t.url).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    Text(t.statusText)
                    if t.seeds >= 0 { Text("Seeds \(t.seeds)") }
                    if t.peers >= 0 { Text("Peers \(t.peers)") }
                    if t.downloaded >= 0 { Text("Done \(t.downloaded)") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !t.message.isEmpty {
                    Text(t.message).font(.caption).foregroundStyle(t.status == 4 ? .red : .secondary).lineLimit(2)
                }
            }
            .padding(.vertical, 2)
        }
        .monospacedDigit()
    }
}

private struct PeersTab: View {
    let peers: [Peer]

    var body: some View {
        if peers.isEmpty {
            ContentUnavailableView("No Peers", systemImage: "person.2.slash")
        } else {
            Table(peers) {
                TableColumn("Peer") { p in
                    Text("\(p.flagEmoji) \(p.ip)").help("\(p.ip):\(p.port) · \(p.connection) · \(p.flags)")
                }
                .width(min: 100, ideal: 140)
                TableColumn("Client") { p in Text(p.client).lineLimit(1) }.width(min: 70, ideal: 110)
                TableColumn("%") { p in Text(Fmt.percent(p.progress)) }.width(min: 40, ideal: 50)
                TableColumn("Down") { p in Text(Fmt.speed(p.dlSpeed)) }.width(min: 50, ideal: 70)
                TableColumn("Up") { p in Text(Fmt.speed(p.upSpeed)) }.width(min: 50, ideal: 70)
            }
            .monospacedDigit()
        }
    }
}
