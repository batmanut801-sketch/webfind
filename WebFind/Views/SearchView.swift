import SwiftUI
import UIKit
import WebFindCore

struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @State private var query = ""
    @State private var results: [SearchResult] = []
    @State private var selectedResult: SearchResult?
    @State private var searchTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchBar
                infoBar
                content
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $selectedResult) { result in
                SafariView(urlString: result.url)
                    .ignoresSafeArea()
            }
        }
        .onChange(of: query) { _, newValue in
            scheduleSearch(newValue)
        }
        .onChange(of: model.indexCount) { _, _ in
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                runSearchNow()
            }
        }
    }

    // MARK: - Pieces

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Type words to search your index", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { runSearchNow() }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemGroupedBackground)))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }

    private var infoBar: some View {
        HStack {
            Label("\(model.indexCount) \(model.indexCount == 1 ? "page" : "pages") indexed", systemImage: "internaldrive")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if !trimmedQuery.isEmpty {
                Text("\(results.count) \(results.count == 1 ? "result" : "results")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var content: some View {
        if trimmedQuery.isEmpty {
            emptyState
        } else if results.isEmpty {
            noResultsState
        } else {
            List(results) { result in
                Button {
                    selectedResult = result
                } label: {
                    SearchResultRow(result: result, terms: SearchQuery.tokens(from: query))
                }
                .buttonStyle(.plain)
                .listRowBackground(Color(.secondarySystemGroupedBackground))
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "magnifyingglass.circle")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text("Search your own index")
                .font(.headline)
            Text("Type one or more words above. WebFind shows up to 200 pages from this phone's crawl that contain all the words.\n\nNo other search engine is used. Open the Crawl tab to add pages first.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noResultsState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text("No pages match “\(trimmedQuery)”")
                .font(.headline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Text(model.indexCount == 0
                 ? "The index is empty. Crawl some pages first."
                 : "Only pages in the local index are searched. Try other words or crawl more pages.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Search

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func scheduleSearch(_ text: String) {
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            results = []
            return
        }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let found = model.search(trimmed)
            if Task.isCancelled { return }
            results = found
        }
    }

    private func runSearchNow() {
        searchTask?.cancel()
        let trimmed = trimmedQuery
        results = trimmed.isEmpty ? [] : model.search(trimmed)
    }
}

struct SearchResultRow: View {
    let result: SearchResult
    let terms: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(result.displayTitle)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 6) {
                Text(siteName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(result.url)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if !result.snippet.isEmpty {
                Text(SnippetHighlighter.attributed(snippet: result.snippet, terms: terms))
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var siteName: String {
        if !result.site.isEmpty { return result.site }
        return URL(string: result.url)?.host ?? ""
    }
}
