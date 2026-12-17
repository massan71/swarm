import SwiftUI

struct TorrentTableView: View {
    @Environment(AppModel.self) private var model
    @SceneStorage("torrentColumns") private var columnCustomization: TableColumnCustomization<Torrent>

    var body: some View {
        @Bindable var model = model
        Table(model.visibleTorrents, selection: $model.selection, sortOrder: $model.sortOrder, columnCustomization: $columnCustomization) {
            Group {
                TableColumn("Name", value: \Torrent.name) { t in
                    HStack(spacing: 6) {
                        Image(systemName: t.statusSymbol).foregroundStyle(t.statusColor)
                        Text(t.name).lineLimit(1).truncationMode(.middle)
                    }
                    .draggable(t.id)
                    .help(t.name)
                }
                .width(min: 200, ideal: 340)
                .customizationID("name")
                .disabledCustomizationBehavior(.visibility)

                TableColumn("Size", value: \Torrent.size) { t in Text(Fmt.bytes(t.size)) }
                    .width(min: 60, ideal: 80)
                    .customizationID("size")

                TableColumn("Progress", value: \Torrent.progress) { t in
                    HStack(spacing: 6) {
                        ProgressView(value: min(max(t.progress, 0), 1))
                            .progressViewStyle(.linear)
                            .tint(t.isComplete ? .green : (t.isStopped ? .gray : .accentColor))
                        Text(Fmt.percent(t.progress)).frame(width: 46, alignment: .trailing)
                    }
                }
                .width(min: 110, ideal: 150)
                .customizationID("progress")

                TableColumn("Status", value: \Torrent.state) { t in
                    Text(t.statusText).foregroundStyle(t.isErrored ? .red : .secondary)
                }
                .width(min: 70, ideal: 100)
                .customizationID("status")

                TableColumn("Down", value: \Torrent.dlspeed) { t in Text(Fmt.speed(t.dlspeed)) }
                    .width(min: 60, ideal: 80)
                    .customizationID("down")

                TableColumn("Up", value: \Torrent.upspeed) { t in Text(Fmt.speed(t.upspeed)) }
                    .width(min: 60, ideal: 80)
                    .customizationID("up")
            }
            Group {
                TableColumn("ETA", value: \Torrent.eta) { t in Text(t.isComplete || t.isStopped ? "" : Fmt.eta(t.eta)) }
                    .width(min: 50, ideal: 70)
                    .customizationID("eta")

                TableColumn("Seeds", value: \Torrent.numSeeds) { t in Text("\(t.numSeeds) (\(t.numComplete))") }
                    .width(min: 50, ideal: 70)
                    .customizationID("seeds")

                TableColumn("Peers", value: \Torrent.numLeechs) { t in Text("\(t.numLeechs) (\(t.numIncomplete))") }
                    .width(min: 50, ideal: 70)
                    .customizationID("peers")

                TableColumn("Ratio", value: \Torrent.ratio) { t in Text(Fmt.ratio(t.ratio)) }
                    .width(min: 40, ideal: 55)
                    .customizationID("ratio")

                TableColumn("Category", value: \Torrent.category) { t in Text(t.category) }
                    .width(min: 60, ideal: 90)
                    .customizationID("category")
                    .defaultVisibility(.hidden)

                TableColumn("Added", value: \Torrent.addedOn) { t in Text(Fmt.date(t.addedOn)) }
                    .width(min: 90, ideal: 140)
                    .customizationID("added")
            }
        }
        .monospacedDigit()
        .contextMenu(forSelectionType: String.self) { ids in
            TorrentContextMenu(ids: ids)
        } primaryAction: { ids in
            model.reveal(ids)
        }
        .onDeleteCommand { if !model.selection.isEmpty { model.pendingRemoval = model.selection } }
    }
}

struct TorrentContextMenu: View {
    @Environment(AppModel.self) private var model
    let ids: Set<String>

    var body: some View {
        if !ids.isEmpty {
            Button("Start") { model.start(ids) }
            Button("Stop") { model.stop(ids) }
            Button("Force Start") { model.forceStart(ids) }
            Divider()
            Button("Remove…") { model.pendingRemoval = ids }
            Divider()
            Menu("Category") {
                Button("None") { model.setCategory(ids, "") }
                if !model.categories.isEmpty { Divider() }
                ForEach(model.categories, id: \.self) { c in
                    Button(c) { model.setCategory(ids, c) }
                }
            }
            Menu("Queue") {
                Button("Move to Top") { model.queue(ids, "topPrio") }
                Button("Move Up") { model.queue(ids, "increasePrio") }
                Button("Move Down") { model.queue(ids, "decreasePrio") }
                Button("Move to Bottom") { model.queue(ids, "bottomPrio") }
            }
            Button("Download in Sequential Order") { model.toggleSequential(ids) }
            Divider()
            Button("Force Recheck") { model.recheck(ids) }
            Button("Force Reannounce") { model.reannounce(ids) }
            Divider()
            Button("Show in Finder") { model.reveal(ids) }.disabled(!model.canRevealFiles)
            Button("Copy Magnet Link") { model.copyMagnets(ids) }
        }
    }
}
