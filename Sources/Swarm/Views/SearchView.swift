import SwiftUI

struct SearchView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let engine = model.searchEngine
        let tab = engine.current
        VStack(spacing: 0) {
            SearchTabStrip(focus: { fieldFocused = true })
            Divider()
            SearchHeader(tab: tab, fieldFocused: $fieldFocused)
            Divider()
            if tab.lastQuery.isEmpty {
                StartPanel(tab: tab)
            } else {
                ResultsTable(tab: tab)
            }
        }
        .id(tab.id)
        .onAppear { fieldFocused = true }
    }
}

/// One tab per search, like qBittorrent; tabs and their results are kept across launches.
private struct SearchTabStrip: View {
    @Environment(AppModel.self) private var model
    var focus: () -> Void

    var body: some View {
        let engine = model.searchEngine
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(engine.tabs) { tab in
                        TabButton(tab: tab, selected: tab.id == engine.selectedTabID, closable: engine.tabs.count > 1)
                    }
                }
                .padding(.horizontal, 6)
            }
            Button {
                engine.newTab()
                focus()
            } label: { Image(systemName: "plus") }
                .buttonStyle(.borderless)
                .keyboardShortcut("t", modifiers: .command)
                .help("New search tab (⌘T)")
                .padding(.horizontal, 10)
            // Hidden shortcuts for switching tabs.
            Group {
                Button("") { engine.selectTab(offset: 1) }.keyboardShortcut("]", modifiers: [.command, .shift])
                Button("") { engine.selectTab(offset: -1) }.keyboardShortcut("[", modifiers: [.command, .shift])
            }
            .frame(width: 0, height: 0)
            .opacity(0)
        }
        .frame(height: 30)
        .background(.bar)
    }
}

private struct TabButton: View {
    @Environment(AppModel.self) private var model
    let tab: SearchTab
    let selected: Bool
    let closable: Bool
    @State private var hovering = false

    var body: some View {
        let engine = model.searchEngine
        HStack(spacing: 5) {
            if tab.isSearching || tab.ai == .planning || tab.ai == .ranking {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: tab.category == .all ? "magnifyingglass" : tab.category.symbol)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(tab.title).lineLimit(1).frame(maxWidth: 160, alignment: .leading)
            if !tab.results.isEmpty {
                Text("\(tab.results.count)").font(.caption2).foregroundStyle(.secondary)
            }
            if closable {
                Button { engine.closeTab(tab.id) } label: { Image(systemName: "xmark").font(.caption2.bold()) }
                    .buttonStyle(.borderless)
                    .opacity(hovering || selected ? 1 : 0)
                    .help("Close tab")
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? AnyShapeStyle(.selection.opacity(0.35)) : (hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(Color.clear))))
        .contentShape(Rectangle())
        .onTapGesture { engine.select(tab.id) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close Tab") { engine.closeTab(tab.id) }.disabled(!closable)
            Button("Close Other Tabs") { engine.closeOtherTabs(tab.id) }.disabled(engine.tabs.count < 2)
            if !tab.lastQuery.isEmpty {
                Divider()
                Button("Search Again") { tab.run(tab.askedQuery.isEmpty ? tab.lastQuery : tab.askedQuery) }
            }
        }
    }
}

private struct SearchHeader: View {
    @Environment(AppModel.self) private var model
    @Bindable var tab: SearchTab
    var fieldFocused: FocusState<Bool>.Binding
    @State private var showFilters = false

    var body: some View {
        let engine = model.searchEngine
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: engine.assistant.rewrites ? "sparkle.magnifyingglass" : "magnifyingglass").foregroundStyle(.secondary)
                    TextField(engine.assistant.rewrites ? "Search torrents, or describe what you want" : "Search torrents", text: $tab.query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused(fieldFocused)
                        .onSubmit { tab.run() }
                    if !tab.query.isEmpty {
                        Button { tab.clear() } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(.background))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))

                if tab.isSearching {
                    Button("Stop") { tab.cancel() }
                } else {
                    Button("Search") { tab.run() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(tab.query.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                SourcesMenu()
            }

            HStack(spacing: 12) {
                Picker("Category", selection: Binding(get: { tab.category }, set: { c in
                    tab.category = c
                    if !tab.lastQuery.isEmpty { tab.run(tab.askedQuery.isEmpty ? tab.lastQuery : tab.askedQuery) }
                })) {
                    ForEach(SearchCategory.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .fixedSize()

                Spacer()
                Toggle("Hide dead", isOn: $tab.filters.hideDead)
                Toggle("Hide added", isOn: $tab.filters.hideAdded)
                Button {
                    showFilters.toggle()
                } label: {
                    let n = tab.filters.activeCount - (tab.filters.hideDead ? 1 : 0) - (tab.filters.hideAdded ? 1 : 0)
                    Label(n > 0 ? "Filters (\(n))" : "Filters", systemImage: n > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .popover(isPresented: $showFilters, arrowEdge: .bottom) { FiltersPopover(filters: $tab.filters) }
            }
            .controlSize(.small)

            AssistantNote(tab: tab)
            if !tab.states.isEmpty { SourceStatusRow(tab: tab) }
        }
        .padding(12)
    }
}

/// What Ollama did with this search, and a way back to the exact words.
private struct AssistantNote: View {
    @Environment(AppModel.self) private var model
    let tab: SearchTab

    var body: some View {
        let model_ = model.searchEngine.assistant.settings.model
        HStack(spacing: 6) {
            if let saved = tab.savedAt {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                Text("Saved results from \(saved.formatted(date: .abbreviated, time: .shortened))")
                Button("Search Again") { tab.run(tab.askedQuery.isEmpty ? tab.lastQuery : tab.askedQuery) }.buttonStyle(.link)
            }
            switch tab.ai {
            case .planning:
                ProgressView().controlSize(.mini)
                Text("Understanding your request with \(model_)…")
            case .ranking:
                ProgressView().controlSize(.mini)
                Text("Ranking results with \(model_)…")
            case .ranked:
                Image(systemName: "sparkles").foregroundStyle(.purple)
                Text("Ranked by \(model_)")
            case .failed(let m):
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text(m).lineLimit(1).help(m)
            case .idle:
                EmptyView()
            }
            if !tab.askedQuery.isEmpty && tab.ai != .planning {
                if tab.ai != .idle { Text("·").foregroundStyle(.tertiary) }
                Image(systemName: "sparkle.magnifyingglass").foregroundStyle(.purple)
                Text("Searched for “\(tab.lastQuery)”\(tab.category == .all ? "" : " in \(tab.category.title)")")
                Button("Search “\(tab.askedQuery)” exactly") {
                    tab.category = .all
                    tab.run(tab.askedQuery, exact: true)
                }
                .buttonStyle(.link)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// Range filters like qBittorrent's: peers (seeds or live DHT peers), leechers and size.
private struct FiltersPopover: View {
    @Binding var filters: SearchFilters
    @State private var sizeUnit: Int64 = 1 << 30

    var body: some View {
        Form {
            Section("Peers (seeds or DHT)") {
                RangeFields(min: $filters.minPeers, max: $filters.maxPeers)
            }
            Section("Leechers") {
                RangeFields(min: $filters.minLeechers, max: $filters.maxLeechers)
            }
            Section("Size") {
                HStack {
                    RangeFields(min: sizeBinding(\.minSize), max: sizeBinding(\.maxSize))
                    Picker("", selection: $sizeUnit) {
                        Text("MB").tag(Int64(1 << 20))
                        Text("GB").tag(Int64(1 << 30))
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            Toggle("Hide results with no peers", isOn: $filters.hideDead)
            Toggle("Hide torrents already in Swarm", isOn: $filters.hideAdded)
            HStack {
                Spacer()
                Button("Reset Filters") { filters = SearchFilters() }.disabled(filters == SearchFilters())
            }
        }
        .formStyle(.grouped)
        .frame(width: 330)
        .onAppear {
            if let v = filters.minSize ?? filters.maxSize, v % (1 << 30) != 0 { sizeUnit = 1 << 20 }
        }
    }

    /// Sizes are edited as whole MB or GB.
    private func sizeBinding(_ kp: WritableKeyPath<SearchFilters, Int64?>) -> Binding<Int?> {
        Binding(get: { filters[keyPath: kp].map { Int($0 / sizeUnit) } },
                set: { filters[keyPath: kp] = $0.map { Int64($0) * sizeUnit } })
    }
}

private struct RangeFields: View {
    @Binding var min: Int?
    @Binding var max: Int?

    var body: some View {
        HStack {
            TextField("Min", value: $min, format: .number).frame(width: 70)
            Text("to").foregroundStyle(.secondary)
            TextField("Max", value: $max, format: .number).frame(width: 70)
        }
        .textFieldStyle(.roundedBorder)
    }
}

/// One chip per source: spinner while searching, count when done, warning on failure.
private struct SourceStatusRow: View {
    @Environment(AppModel.self) private var model
    let tab: SearchTab

    var body: some View {
        let engine = model.searchEngine
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(engine.providers.filter { tab.states[$0.id] != nil }) { p in
                    HStack(spacing: 4) {
                        switch tab.states[p.id] {
                        case .searching: ProgressView().controlSize(.mini)
                        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        case nil: EmptyView()
                        }
                        if p.kind == .plugin { Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary) }
                        Text(p.name)
                        if case .done(let n) = tab.states[p.id] { Text("\(n)").foregroundStyle(.secondary) }
                    }
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(.quaternary))
                    .help({ if case .failed(let m) = tab.states[p.id] { return m } else { return p.summary } }())
                }
                if tab.dhtCheckPending {
                    Label("Waiting for the DHT to check swarms…", systemImage: "antenna.radiowaves.left.and.right.slash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                }
                if tab.isCheckingDHT {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Checking swarms on DHT…")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 6)
                }
                SearchRouteBadge()
            }
        }
    }
}

/// Which way search traffic leaves the Mac right now.
struct SearchRouteBadge: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.privacy.torForSearch {
                Label(model.tor.statusText, systemImage: "network.badge.shield.half.filled")
                    .foregroundStyle(model.tor.isReady ? .purple : .secondary)
            } else {
                switch SearchNetwork.currentRoute {
                case .proxy(let p)?:
                    Label("Via \(VPNPreset.find(model.privacy.vpnPreset)?.name ?? p.host) proxy", systemImage: "lock.shield")
                        .foregroundStyle(.green)
                case nil:
                    Label("Search paused: VPN down", systemImage: "lock.slash").foregroundStyle(.red)
                default:
                    EmptyView()
                }
            }
        }
        .font(.caption)
        .padding(.leading, 6)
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
    let tab: SearchTab

    var body: some View {
        let engine = model.searchEngine
        VStack(spacing: 18) {
            Image(systemName: "sparkle.magnifyingglass").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Search \(engine.enabledProviders.count) sources at once").font(.title2.bold())
            Text(engine.assistant.rewrites
                 ? "Type keywords or describe what you want; Ollama turns it into a search. Duplicates are merged by info-hash, and every swarm is checked live on the DHT."
                 : "Results stream in as each source answers, duplicates are merged by info-hash, and every swarm is checked live on the DHT.")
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
                            Button(q) { tab.run(q) }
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
    @Bindable var tab: SearchTab

    var body: some View {
        let engine = tab
        let library = Set(model.torrents.keys)
        let rows = engine.visibleResults(filter: model.search, library: library)

        Table(rows, selection: $tab.selection, sortOrder: $tab.sortOrder) {
            TableColumn("Name", value: \SearchResult.name) { r in
                HStack(spacing: 6) {
                    HealthDot(health: r.health)
                    Image(systemName: r.category.symbol).foregroundStyle(.secondary).frame(width: 16)
                    Text(r.name).lineLimit(1).truncationMode(.middle).help(r.name)
                    if let w = r.aiWarning {
                        Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
                            .help("Ollama: \(w)")
                    } else if let s = r.aiScore, s >= 8 {
                        Image(systemName: "sparkles").foregroundStyle(.purple)
                            .help("Ollama: strong match (\(s)/10)")
                    }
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
            if let w = items.first?.aiWarning, items.count == 1 {
                Divider()
                Text("Ollama warning: \(w)")
            }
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
                if engine.sortOrder != SearchTab.relevanceOrder {
                    Button("Sort by Relevance") { engine.sortOrder = SearchTab.relevanceOrder }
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
