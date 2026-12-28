import SwiftUI
import UniformTypeIdentifiers
import WebFindCore

struct SeedsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var newSeed = ""
    @State private var showImporter = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        TextField("example.com or https://example.com/page", text: $newSeed)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .submitLabel(.done)
                            .onSubmit(addSeed)
                        Button("Add", action: addSeed)
                            .disabled(newSeed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Button {
                        showImporter = true
                    } label: {
                        Label("Import seeds from a .txt file", systemImage: "doc.badge.plus")
                    }
                    if let message {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Add seeds")
                } footer: {
                    Text("Type a domain or a full link. A .txt import needs one seed per line from the Files app. A crawl starts at each seed's homepage and also tries its sitemap.xml.")
                }

                Section {
                    if model.seeds.isEmpty {
                        Text("No seeds. Add one above or restore the starter list.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.seeds) { seed in
                            SeedRow(seed: seed)
                        }
                        .onDelete { offsets in
                            let toRemove = offsets.map { model.seeds[$0] }
                            toRemove.forEach { model.removeSeed($0) }
                        }
                    }
                } header: {
                    HStack {
                        Text("Seeds")
                        Spacer()
                        Text("\(model.seeds.count)")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Button("Restore the 50 starter seeds") {
                        let before = model.seeds.count
                        model.restoreStarterSeeds()
                        let added = model.seeds.count - before
                        message = added == 0 ? "All starter seeds are already in the list." : "Added \(added) starter seeds."
                    }
                } footer: {
                    Text("Swipe left on a seed to remove it. Changes apply to the next crawl.")
                }
            }
            .navigationTitle("Seeds")
            .toolbar {
                EditButton()
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.plainText, .text]) { result in
                handleImport(result)
            }
        }
    }

    private func addSeed() {
        let value = newSeed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        if let seed = SeedParser.normalize(value) {
            if model.seeds.contains(where: { $0.url == seed.url }) {
                message = "\(seed.displayName) is already in the list."
            } else {
                model.addSeed(value)
                message = "Added \(seed.displayName)."
                newSeed = ""
            }
        } else {
            message = "That is not a valid domain or link. Try example.com."
        }
    }

    private func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            let added = model.importSeeds(from: url)
            if added > 0 {
                message = "Added \(added) \(added == 1 ? "seed" : "seeds") from \(url.lastPathComponent)."
            } else {
                message = "No new seeds found in \(url.lastPathComponent)."
            }
        case .failure(let error):
            message = "Import failed: \(error.localizedDescription)"
        }
    }
}

private struct SeedRow: View {
    let seed: Seed

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: seed.isStarter ? "star.fill" : "globe")
                .font(.caption)
                .foregroundStyle(seed.isStarter ? Color.yellow : Color.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(seed.displayName)
                    .font(.subheadline)
                Text(seed.url)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
