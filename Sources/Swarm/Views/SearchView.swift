import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let engine = model.searchEngine
        @Bindable var engine2 = engine
        VStack(spacing: 0) {
            header(engine2: $engine2)
            Divider()
            if engine.lastQuery.isEmpty {
                StartPanel()
            } else {
                ResultsTable()
            }
        }
        .onAppear { fieldFocused = true }
    }

    @ViewBuilder
    private func header(engine2: Bindable<SearchEngine>) -> some View {
        let engine = model.searchEngine
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search torrents", text: engine2.query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($fieldFocused)
                        .onSubmit { engine.run() }
                    if !engine.query.isEmpty {
                        Button { engine.clear() } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(.background))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))

                if engine.isSearching {
                    Button("Stop") { engine.cancel() }
                } else {
                    Button("Search") { engine.run() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(engine.query.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                SourcesMenu()
            }

            HStack(spacing: 12) {
                Picker("", selection: engine2.category) {
                    ForEach(SearchCategory.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .onChange(of: engine.category) { if !engine.lastQuery.isEmpty { engine.run() } }

                Spacer()
                Picker("Min. peers", selection: engine2.minSwarm) {
                    Text("Any swarm").tag(0)
                    Text("≥ 1 peer").tag(1)
                    Text("≥ 10 peers").tag(10)
                    Text("≥ 100 peers").tag(100)
                }
                .fixedSize()
                Toggle("Hide dead", isOn: engine2.hideDead)
                Toggle("Hide added", isOn: engine2.hideAdded)
            }
            .controlSize(.small)

            if !engine.states.isEmpty { SourceStatusRow() }
        }
        .padding(12)
    }
}

/// One chip per source: spinner while searching, count when done, warning on failure.
private struct SourceStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let engine = model.searchEngine
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(engine.providers.filter { engine.states[$0.id] != nil }) { p in
                    HStack(spacing: 4) {
                        switch engine.states[p.id] {
                        case .searching: ProgressView().controlSize(.mini)
                        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        case nil: EmptyView()
                        }
                        Text(p.name)
                        if case .done(let n) = engine.states[p.id] { Text("\(n)").foregroundStyle(.secondary) }
                    }
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.quaternary))
                    .help({ if case .failed(let m) = engine.states[p.id] { return m } else { return p.summary } }())
                }
                if engine.dhtCheckPending {
                    Label("Waiting for the DHT to check swarms…", systemImage: "antenna.radiowaves.left.and.right.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                }
                if engine.isCheckingDHT {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Checking swarms on DHT…")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
                }
                if model.privacy.torForSearch {
                    Label(model.tor.statusText, systemImage: "network.badge.shield.half.filled")
                        .font(.caption)
                        .foregroundStyle(model.tor.isReady ? .purple : .secondary)
                        .padding(.leading, 6)
                }
            }
        }
    }
}

private struct SourcesMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let engine = model.searchEngine
        Menu {
            ForEach(engine.providers) { p in
                Toggle(p.name, isOn: Binding(get: { p.enabled }, set: { engine.setEnabled(p.id, $0) }))
            }
            Divider()
            SettingsLink { Text("Manage Sources…") }
        } label: {
            Label("Sources (\(engine.enabledProviders.count))", systemImage: "line.3.horizontal.decrease.circle")
        }
        .fixedSize()
    }
}

private struct StartPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let engine = model.searchEngine
        VStack(spacing: 18) {
            Image(systemName: "sparkle.magnifyingglass").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Search \(engine.enabledProviders.count) sources at once").font(.title2.bold())
            Text("Results stream in as each source answers, duplicates are merged by info-hash, and every swarm is checked live on the DHT.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            if !engine.history.isEmpty {
                VStack(spacing: 8) {
                    HStack {
                        Text("Recent").font(.headline)
                        Spacer()
                        Button("Clear") { engine.clearHistory() }.buttonStyle(.borderless).font(.caption)
                    }
                    FlowLayout(spacing: 6) {
                        ForEach(engine.history, id: \.self) { q in
                            Button(q) { engine.run(q) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
                .frame(maxWidth: 520)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ResultsTable: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let engine = model.searchEngine
        @Bindable var engine2 = engine
        let library = Set(model.torrents.keys)
        let rows = engine.visibleResults(filter: model.search, library: library)

        Table(rows, selection: $engine2.selection, sortOrder: $engine2.sortOrder) {
            TableColumn("Name", value: \SearchResult.name) { r in
                HStack(spacing: 6) {
                    HealthDot(health: r.health)
                    Image(systemName: r.category.symbol).foregroundStyle(.secondary).frame(width: 16)
                    Text(r.name).lineLimit(1).truncationMode(.middle).help(r.name)
                    if let h = r.infoHash, library.contains(h) {
                        Text("In library").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.green.opacity(0.2)))
                    }
                    if r.webSeeded {
                        Image(systemName: "globe").foregroundStyle(.blue).help("Web-seeded: downloads over HTTP even with no peers")
                    }
                }
            }
            .width(min: 260, ideal: 460)

            TableColumn("Size", value: \SearchResult.sizeKey) { r in Text(r.size >= 0 ? Fmt.bytes(r.size) : "—") }
                .width(min: 60, ideal: 80)
            TableColumn("Seeds", value: \SearchResult.seedKey) { r in Text(r.seeders >= 0 ? "\(r.seeders)" : "—") }
                .width(min: 44, ideal: 56)
            TableColumn("Leechers", value: \SearchResult.leechKey) { r in Text(r.leechers >= 0 ? "\(r.leechers)" : "—") }
                .width(min: 44, ideal: 60)
            TableColumn("DHT Peers", value: \SearchResult.dhtKey) { r in
                Text(r.dhtPeers >= 0 ? "\(r.dhtPeers)" : (r.infoHash == nil ? "—" : (engine.isCheckingDHT || engine.dhtCheckPending ? "…" : "?")))
                    .foregroundStyle(r.dhtPeers > 0 ? .primary : .secondary)
                    .help("Peers found by a live DHT lookup")
            }
            .width(min: 50, ideal: 70)
            TableColumn("Date", value: \SearchResult.dateKey) { r in
                Text(r.published.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "—")
            }
            .width(min: 70, ideal: 95)
            TableColumn("Source", value: \SearchResult.sourceKey) { r in
                Text(r.sources.joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1)
            }
            .width(min: 80, ideal: 130)
        }
        .monospacedDigit()
        .contextMenu(forSelectionType: String.self) { ids in
            let items = rows.filter { ids.contains($0.id) }
            Button("Download") { engine.download(items) }
            Button("Download With Options…") {
                if let link = items.first?.addLink {
                    model.addSheetPrefill = link
                    model.showAddSheet = true
                }
            }
            .disabled(items.count != 1)
            Divider()
            Button("Copy Magnet Link") { engine.copyMagnets(items) }
            Button("Open Source Page") { engine.openPages(items) }
                .disabled(items.allSatisfy { $0.pageURL == nil })
        } primaryAction: { ids in
            engine.download(rows.filter { ids.contains($0.id) })
        }
        .overlay {
            if rows.isEmpty && !engine.isSearching {
                ContentUnavailableView.search(text: engine.lastQuery)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Text("\(rows.count) results · \(engine.stateSummary)")
                Spacer()
                if engine.sortOrder != SearchEngine.relevanceOrder {
                    Button("Sort by Relevance") { engine.sortOrder = SearchEngine.relevanceOrder }
                        .buttonStyle(.borderless)
                }
                Button("Download Selected") { engine.download(rows.filter { engine.selection.contains($0.id) }) }
                    .disabled(engine.selection.isEmpty)
            }
            .font(.caption)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }
}

private struct HealthDot: View {
    let health: SearchResult.Health
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .help(text)
    }
    private var color: Color {
        switch health {
        case .excellent: .green
        case .good: .mint
        case .poor: .orange
        case .dead: .red
        case .unknown: .gray.opacity(0.5)
        case .webSeed: .blue
        }
    }
    private var text: String {
        switch health {
        case .excellent: "Healthy swarm (50+ peers)"
        case .good: "Good swarm"
        case .poor: "Few peers"
        case .dead: "No peers found"
        case .unknown: "Swarm size unknown"
        case .webSeed: "Web-seeded"
        }
    }
}

/// Wrapping row layout for the history chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 500
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
        return CGSize(width: width, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}
