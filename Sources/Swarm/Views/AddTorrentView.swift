import SwiftUI
import UniformTypeIdentifiers

struct AddTorrentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var links: String
    @State private var files: [URL] = []
    @State private var savePath = ""
    @State private var category = ""
    @State private var startNow = true
    @State private var sequential = false
    @State private var firstLast = false
    @State private var importing = false
    @State private var choosingFolder = false

    init(prefill: String) {
        let looksLikeLink = prefill.hasPrefix("magnet:") || prefill.hasPrefix("http")
        _links = State(initialValue: looksLikeLink ? prefill : "")
    }

    private static let torrentType = UTType(filenameExtension: "torrent") ?? .data

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Torrents").font(.title2.bold())

            VStack(alignment: .leading, spacing: 6) {
                Text("Magnet links or URLs, one per line").font(.subheadline).foregroundStyle(.secondary)
                TextEditor(text: $links)
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 90)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.background))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            }

            HStack {
                Button("Choose .torrent Files…") { importing = true }
                if !files.isEmpty {
                    Text(files.count == 1 ? files[0].lastPathComponent : "\(files.count) files")
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button { files.removeAll() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                }
            }

            Form {
                LabeledContent("Save to") {
                    HStack {
                        TextField("", text: $savePath, prompt: Text(model.defaultSavePath))
                            .textFieldStyle(.roundedBorder)
                        if model.mode == .local {
                            Button("Choose…") { choosingFolder = true }
                        }
                    }
                }
                Picker("Category", selection: $category) {
                    Text("None").tag("")
                    ForEach(model.categories, id: \.self) { Text($0).tag($0) }
                }
                Toggle("Start downloading immediately", isOn: $startNow)
                Toggle("Download in sequential order", isOn: $sequential)
                Toggle("Download first and last pieces first", isOn: $firstLast)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(parsedLinks.isEmpty && files.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .fileImporter(isPresented: $importing, allowedContentTypes: [Self.torrentType], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { files.append(contentsOf: urls) }
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { savePath = url.path }
        }
    }

    private var parsedLinks: [String] {
        links.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func submit() {
        let payload: [(name: String, data: Data)] = files.compactMap { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (url.lastPathComponent, data)
        }
        var opts = QBClient.AddOptions()
        opts.savePath = savePath.isEmpty ? model.defaultSavePath : savePath
        opts.category = category
        opts.startStopped = !startNow
        opts.sequential = sequential
        opts.firstLastPiecePriority = firstLast
        model.add(urls: parsedLinks, files: payload, options: opts)
        dismiss()
    }
}
