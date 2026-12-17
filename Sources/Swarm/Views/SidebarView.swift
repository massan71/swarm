import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var newCategory = ""
    @State private var showNewCategory = false

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebar) {
            Section {
                Label("Search", systemImage: "magnifyingglass")
                    .badge(model.searchEngine.tabs.count > 1 ? model.searchEngine.tabs.count : 0)
                    .tag(SidebarItem.search)
            }
            Section("Status") {
                ForEach(StatusFilter.allCases) { f in
                    Label(f.title, systemImage: f.symbol)
                        .badge(model.count(for: .status(f)))
                        .tag(SidebarItem.status(f))
                }
            }
            Section {
                Label("Uncategorized", systemImage: "folder")
                    .badge(model.count(for: .category("")))
                    .tag(SidebarItem.category(""))
                ForEach(model.categories, id: \.self) { c in
                    Label(c, systemImage: "folder.fill")
                        .badge(model.count(for: .category(c)))
                        .tag(SidebarItem.category(c))
                        .dropDestination(for: String.self) { hashes, _ in
                            model.setCategory(Set(hashes), c)
                            return true
                        }
                }
            } header: {
                HStack {
                    Text("Categories")
                    Spacer()
                    Button { showNewCategory = true } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help("New category")
                }
            }
            if !model.tags.isEmpty {
                Section("Tags") {
                    ForEach(model.tags, id: \.self) { t in
                        Label(t, systemImage: "tag")
                            .badge(model.count(for: .tag(t)))
                            .tag(SidebarItem.tag(t))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .alert("New Category", isPresented: $showNewCategory) {
            TextField("Name", text: $newCategory)
            Button("Create") { model.createCategory(newCategory); newCategory = "" }
            Button("Cancel", role: .cancel) { newCategory = "" }
        }
    }
}
