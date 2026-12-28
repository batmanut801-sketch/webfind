import SwiftUI
import WebFindCore

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var newRotationAgent = ""
    @State private var allowedDraft = ""
    @State private var blockedDraft = ""
    @State private var draftsLoaded = false

    var body: some View {
        NavigationStack {
            Form {
                userAgentSection
                crawlerSection
                dohSection
                domainsSection
                indexSection
            }
            .navigationTitle("Settings")
            .onChange(of: model.settings.pageCap) { _, newValue in
                if newValue < 1 { model.settings.pageCap = 1 }
            }
            .onAppear {
                if !draftsLoaded {
                    allowedDraft = model.settings.allowedDomains.joined(separator: "\n")
                    blockedDraft = model.settings.blockedDomains.joined(separator: "\n")
                    draftsLoaded = true
                }
            }
        }
    }

    // MARK: - User agent

    private var userAgentSection: some View {
        Section {
            Picker("Mode", selection: $model.settings.userAgentMode) {
                ForEach(UserAgentMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if model.settings.userAgentMode == .single {
                Picker("User agent", selection: $model.settings.selectedPreset) {
                    ForEach(UserAgentPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                if model.settings.selectedPreset == .custom {
                    TextField("Custom user agent", text: $model.settings.customUserAgent, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(1...3)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sent as")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(model.settings.singleUserAgent)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } else {
                if model.settings.rotationList.isEmpty {
                    Text("The rotation list is empty. WebFind uses its own crawler name.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.settings.rotationList, id: \.self) { agent in
                        Text(agent)
                            .font(.caption.monospaced())
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                    .onDelete { offsets in
                        model.settings.rotationList.remove(atOffsets: offsets)
                    }
                }
                HStack(spacing: 8) {
                    TextField("Add a user agent to the rotation", text: $newRotationAgent)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Add", action: addRotationAgent)
                        .disabled(newRotationAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Button("Reset rotation to the four presets") {
                    model.settings.rotationList = UserAgentPreset.allCases
                        .filter { $0 != .custom }
                        .map(\.userAgent)
                }
            }
        } header: {
            Text("User agent")
        } footer: {
            Text("WebFind sends this user agent on every request: pages, robots.txt, sitemap.xml and DNS lookups. Rotate mode uses the list one entry per request, in order, and starts again at the end.")
        }
    }

    private func addRotationAgent() {
        let value = newRotationAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        model.settings.rotationList.append(value)
        newRotationAgent = ""
    }

    // MARK: - Crawler

    private var crawlerSection: some View {
        Section {
            HStack {
                Text("Pages per crawl")
                Spacer()
                TextField("\(CrawlSettings.defaultPageCap)", value: $model.settings.pageCap, format: .number)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 100)
            }
            if model.settings.pageCap > CrawlSettings.largePageCapWarning {
                Text("This is above \(CrawlSettings.largePageCapWarning). With the delay between requests, a big crawl can take a long time.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Stepper("Link depth: \(model.settings.maxDepth)", value: $model.settings.maxDepth, in: 0...CrawlSettings.maximumDepth)
            Stepper(value: $model.settings.delaySeconds, in: 0.2...10, step: 0.2) {
                Text("Delay between requests: \(delayText) s")
            }
            Toggle("Re-fetch pages already in the index", isOn: $model.settings.refreshExisting)
        } header: {
            Text("Crawler")
        } footer: {
            Text("The page cap is a hard limit for one crawl. Type any number from 1. The default is 200, and there is no upper limit. A big value such as 5000 works, but it takes a long time. Depth 0 fetches only each seed's homepage and sitemap pages; depth 2 also follows the links on those pages. Without “Re-fetch”, pages already in the index are skipped.")
        }
    }

    private var delayText: String {
        String(format: "%.1f", model.settings.delaySeconds)
    }

    // MARK: - DNS over HTTPS

    private var dohSection: some View {
        Section {
            Toggle("Use DNS over HTTPS", isOn: $model.settings.dohEnabled)
            TextField("DoH endpoint", text: $model.settings.dohEndpoint, axis: .vertical)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .lineLimit(1...3)
                .disabled(!model.settings.dohEnabled)
            Button("Reset to the AdGuard endpoint") {
                model.settings.dohEndpoint = CrawlSettings.defaultDoHEndpoint
            }
            .disabled(model.settings.dohEndpoint == CrawlSettings.defaultDoHEndpoint)
        } header: {
            Text("DNS over HTTPS")
        } footer: {
            Text("Before each fetch, WebFind asks the DoH endpoint for the host's IP address (AdGuard JSON API). Hosts with no address, such as ad and tracker hosts, are not fetched and the crawl log shows why. Answers are cached in memory. The phone's own DNS settings are not changed.")
        }
    }

    // MARK: - Domain lists

    private var domainsSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("Allowed domains (optional)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("One domain per line, for example example.com", text: $allowedDraft, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .lineLimit(2...6)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Blocked domains")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("One domain per line, for example ads.example.com", text: $blockedDraft, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .lineLimit(2...6)
            }
        } header: {
            Text("Domain lists")
        } footer: {
            Text("A domain also matches its subdomains. If the allowed list has entries, WebFind crawls only those sites. The blocked list always wins. Changes apply to the next crawl.")
        }
        .onChange(of: allowedDraft) { _, newValue in
            model.settings.allowedDomains = DomainRules.parseList(newValue)
        }
        .onChange(of: blockedDraft) { _, newValue in
            model.settings.blockedDomains = DomainRules.parseList(newValue)
        }
    }

    // MARK: - Index

    private var indexSection: some View {
        Section {
            LabeledContent("Pages indexed") {
                Text("\(model.indexCount)")
            }
            NavigationLink {
                IndexedSitesView()
            } label: {
                LabeledContent("Indexed pages by site", value: "\(model.indexedSites.count)")
            }
            .disabled(model.indexCount == 0)
            Button("Clear local index", role: .destructive) {
                model.clearIndex()
            }
            .disabled(model.indexCount == 0 || model.isCrawling)
        } header: {
            Text("Local index")
        } footer: {
            Text("The index is one SQLite file with an FTS5 table in the app's Application Support folder. It works offline. “Indexed pages by site” lists every site and its pages, where you can delete one page or a whole site, or crawl the site again. Clearing the index does not remove your seeds or settings.")
        }
    }
}
