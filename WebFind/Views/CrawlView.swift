import SwiftUI
import WebFindCore

struct CrawlView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                controlSection
                guessSection
                progressSection
                sitesSection
                logSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Crawl")
            .onChange(of: model.settings.pageCap) { _, newValue in
                if newValue < 1 { model.settings.pageCap = 1 }
            }
        }
    }

    private var controlSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                if model.isCrawling {
                    Button(role: .destructive) {
                        model.stopCrawl()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                } else {
                    Button {
                        model.startCrawl()
                    } label: {
                        Label("Start crawl", systemImage: "arrow.down.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.seeds.isEmpty || model.isGuessing)
                }
                HStack {
                    Text("Pages per crawl")
                        .font(.subheadline)
                    Spacer()
                    TextField("\(CrawlSettings.defaultPageCap)", value: $model.settings.pageCap, format: .number)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 90)
                        .disabled(model.isCrawling || model.isGuessing)
                }
                if model.settings.pageCap > CrawlSettings.largePageCapWarning {
                    Text("Above \(CrawlSettings.largePageCapWarning) pages. With the delay between requests, this crawl can take a long time.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Text(model.lastSummary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Crawl")
        } footer: {
            Text("WebFind fetches pages in a background URLSession. If you switch apps during a crawl, downloads keep going and the results land when you return. Stop cancels the remaining work.")
        }
    }

    private var guessSection: some View {
        Section {
            NavigationLink {
                DomainGuessView()
            } label: {
                Label("Guess domains from words", systemImage: "text.magnifyingglass")
            }
        } footer: {
            Text("Type words like “utah solar”. WebFind builds likely domain names, checks them with AdGuard DoH, and crawls the ones that resolve as real sites. No search engine is used.")
        }
    }

    private var progressSection: some View {
        Section("Progress") {
            VStack(alignment: .leading, spacing: 8) {
                ProgressView(
                    value: Double(model.progress.completed),
                    total: Double(max(1, model.progress.started))
                )
                HStack {
                    Text("Pages finished: \(model.progress.completed) of \(model.progress.started) started")
                        .font(.footnote.weight(.medium))
                    Spacer()
                    if model.progress.active + model.progress.lookup > 0 {
                        Text("In flight: \(model.progress.active + model.progress.lookup)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Page cap: \(model.progress.started) of \(model.progress.cap) started")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 18) {
                    countLabel("Indexed", model.progress.indexed, .green)
                    countLabel("Skipped", model.progress.skipped, .orange)
                    countLabel("Failed", model.progress.failed, .red)
                    Spacer()
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var sitesSection: some View {
        Section("Sites") {
            if model.statuses.isEmpty {
                Text("Start a crawl to see the status of each seed site here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.statuses) { status in
                    SiteStatusRow(status: status)
                }
            }
        }
    }

    private var logSection: some View {
        Section("Crawl log") {
            if model.log.isEmpty {
                Text("Messages from the crawler appear here: indexed pages, skipped links, DNS results and errors. Newest first.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(model.log.reversed())) { entry in
                    LogRow(entry: entry)
                }
            }
        }
    }

    private func countLabel(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("\(value)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(color)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

struct SiteStatusRow: View {
    let status: SiteCrawlStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(status.seed.displayName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                Text(status.state)
                    .font(.caption)
                    .foregroundStyle(stateColor)
            }
            Text(detailText)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var detailText: String {
        var parts = ["Indexed \(status.indexed)", "Skipped \(status.skipped)", "Failed \(status.failed)"]
        if status.queued > 0 { parts.append("Queued \(status.queued)") }
        return parts.joined(separator: " · ")
    }

    private var stateColor: Color {
        if status.state == "Stopped" || status.state == "Cap reached" { return .orange }
        if status.state.hasPrefix("Fetching") || status.state.hasPrefix("Preparing") || status.state.hasPrefix("Queued") { return .orange }
        if status.state == "Finished" { return .green }
        return .secondary
    }
}

struct LogRow: View {
    let entry: LogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: entry.kind.symbol)
                .font(.caption)
                .foregroundStyle(entry.kind.color)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.message)
                    .font(.caption)
                    .textSelection(.enabled)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var subtitle: String {
        let time = entry.date.formatted(date: .omitted, time: .standard)
        return entry.site.isEmpty ? time : "\(entry.site) · \(time)"
    }
}

extension LogKind {
    var symbol: String {
        switch self {
        case .info: return "info.circle"
        case .page: return "checkmark.circle"
        case .skip: return "arrow.turn.down.right"
        case .dns: return "network.slash"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark.octagon"
        case .done: return "flag.checkered"
        case .stop: return "stop.circle"
        }
    }

    var color: Color {
        switch self {
        case .info: return .secondary
        case .page: return .green
        case .skip: return .orange
        case .dns: return .purple
        case .warning: return .yellow
        case .error: return .red
        case .done: return .blue
        case .stop: return .red
        }
    }
}
