import SwiftUI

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
    @State private var props: [String: Any] = [:]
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
                case .general: GeneralTab(torrent: torrent, props: props)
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
        guard let client = model.client else { return }
        let h = torrent.id
        switch tab {
        case .general: if let p = try? await client.properties(h) { props = p }
        case .files: if let f = try? await client.files(h) { files = f }
        case .trackers: if let t = try? await client.trackers(h) { trackers = t }
        case .peers: if let p = try? await client.peers(h) { peers = p.sorted { $0.dlSpeed + $0.upSpeed > $1.dlSpeed + $1.upSpeed } }
        }
    }
}

private struct GeneralTab: View {
    let torrent: Torrent
    let props: [String: Any]

    var body: some View {
        Form {
            Section("Transfer") {
                row("Downloaded", "\(Fmt.bytes(jInt64(props["total_downloaded"]))) (session \(Fmt.bytes(torrent.downloaded)))")
                row("Uploaded", Fmt.bytes(jInt64(props["total_uploaded"])))
                row("Ratio", Fmt.ratio(torrent.ratio))
                row("Download Speed", "\(Fmt.speedAlways(torrent.dlspeed)) (avg \(Fmt.speedAlways(jInt64(props["dl_speed_avg"]))))")
                row("Upload Speed", "\(Fmt.speedAlways(torrent.upspeed)) (avg \(Fmt.speedAlways(jInt64(props["up_speed_avg"]))))")
                row("ETA", torrent.isComplete ? "—" : Fmt.eta(torrent.eta))
                row("Connections", "\(jInt(props["nb_connections"])) (limit \(jInt(props["nb_connections_limit"])))")
                row("Seeds", "\(torrent.numSeeds) of \(torrent.numComplete)")
                row("Peers", "\(torrent.numLeechs) of \(torrent.numIncomplete)")
                row("Availability", torrent.availability < 0 ? "—" : String(format: "%.2f", torrent.availability))
                row("Wasted", Fmt.bytes(jInt64(props["total_wasted"])))
                row("Time Active", Fmt.duration(jInt64(props["time_elapsed"])))
                row("Seeding Time", Fmt.duration(jInt64(props["seeding_time"])))
            }
            Section("Information") {
                row("Total Size", Fmt.bytes(torrent.totalSize))
                row("Pieces", "\(jInt(props["pieces_have"])) / \(jInt(props["pieces_num"])) × \(Fmt.bytes(jInt64(props["piece_size"])))")
                row("Save Path", torrent.savePath)
                row("Added", Fmt.date(torrent.addedOn))
                row("Completed", Fmt.date(torrent.completionOn))
                row("Created", Fmt.date(jInt64(props["creation_date"])))
                row("Created By", jString(props["created_by"]))
                row("Hash", torrent.id)
                if !jString(props["comment"]).isEmpty { row("Comment", jString(props["comment"])) }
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
        model.perform("File priority") { try await $0.setFilePriority(hash, ids: Array(target), priority: priority) }
        Task {
            try? await Task.sleep(for: .milliseconds(300))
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
