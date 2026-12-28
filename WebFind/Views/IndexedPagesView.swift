import SwiftUI
import WebFindCore

/// Lists the sites in the local index, with the page count of each site.
struct IndexedSitesView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        List {
            if model.indexedSites.isEmpty {
                Section {
                    Text("No pages in the index yet. Start a crawl on the Crawl tab, then come back here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(model.indexedSites) { site in
                        NavigationLink {
                            IndexedSitePagesView(site: site.site)
                        } label: {
                            SiteIndexRow(site: site)
                        }
                    }
                } header: {
                    Text("\(model.indexedSites.count) \(model.indexedSites.count == 1 ? "site" : "sites")")
                } footer: {
                    Text("Tap a site to see its pages. There you can open a page, delete one page, delete all pages of the site, or crawl the site again.")
                }
            }
        }
        .navigationTitle("Indexed pages")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.refreshIndexCount() }
    }
}

private struct SiteIndexRow: View {
    let site: SiteIndexSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(site.site)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text("\(site.pageCount) \(site.pageCount == 1 ? "page" : "pages") · newest \(site.lastFetchedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// Lists the pages of one site. Lets you open a page, delete one page, delete
/// the whole site from the index, or crawl the site again.
struct IndexedSitePagesView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let site: String

    @State private var pages: [IndexedPageSummary] = []
    @State private var selectedPage: IndexedPageSummary?
    @State private var showDeleteSiteDialog = false
    @State private var message: String?

    var body: some View {
        List {
            Section {
                LabeledContent("Pages indexed", value: "\(pages.count)")
                Button {
                    message = model.crawlSiteAgain(site)
                } label: {
                    Label("Crawl this site again", systemImage: "arrow.clockwise")
                }
                .disabled(model.isCrawling || model.isGuessing)
                Button(role: .destructive) {
                    showDeleteSiteDialog = true
                } label: {
                    Label("Delete all pages from this site", systemImage: "trash")
                }
                .disabled(pages.isEmpty || model.isCrawling)
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(site)
            } footer: {
                Text("Crawl this site again fetches its pages with Re-fetch on, so pages already in the index are updated. You can also swipe left on a page to delete it.")
            }

            Section("Pages") {
                if pages.isEmpty {
                    Text("No pages from this site are in the index.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(pages) { page in
                        Button {
                            selectedPage = page
                        } label: {
                            IndexedPageRow(page: page)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                deletePage(page)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .disabled(model.isCrawling)
                        }
                    }
                }
            }
        }
        .navigationTitle(site)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .onChange(of: model.indexCount) { _, _ in reload() }
        .sheet(item: $selectedPage) { page in
            SafariView(urlString: page.url)
                .ignoresSafeArea()
        }
        .confirmationDialog(
            "Delete all pages from \(site)?",
            isPresented: $showDeleteSiteDialog,
            titleVisibility: .visible
        ) {
            Button("Delete all pages", role: .destructive) {
                deleteSite()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes \(pages.count) \(pages.count == 1 ? "page" : "pages") from the local index. Your seeds and settings stay.")
        }
    }

    private func reload() {
        pages = model.pages(inSite: site)
    }

    private func deletePage(_ page: IndexedPageSummary) {
        if model.deleteIndexedPage(url: page.url) {
            reload()
            message = "Deleted 1 page."
            if pages.isEmpty { dismiss() }
        } else {
            message = model.isCrawling
                ? "A crawl is running. Stop it first, then delete pages."
                : "Could not delete this page from the index."
        }
    }

    private func deleteSite() {
        if let removed = model.deleteIndexedSite(site) {
            reload()
            message = "Deleted \(removed) \(removed == 1 ? "page" : "pages")."
            dismiss()
        } else {
            message = model.isCrawling
                ? "A crawl is running. Stop it first, then delete pages."
                : "Could not delete the pages from the index."
        }
    }
}

private struct IndexedPageRow: View {
    let page: IndexedPageSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(page.displayTitle)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(page.url)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("Fetched \(page.fetchedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
