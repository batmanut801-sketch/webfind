import Foundation
import SwiftUI
import BackgroundTasks
import WebFindCore

/// Small lock-protected flag so that only one of several callbacks completes a BGTask.
final class OnceFlag {
    private let lock = NSLock()
    private var fired = false

    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if fired { return false }
        fired = true
        return true
    }
}

/// One result of the "Guess domains from words" check.
struct GuessResult: Identifiable, Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        /// DoH gave an address and the homepage has a real HTML title.
        case realSite(title: String, alreadySeed: Bool)
        /// DoH gave an address, but the title looks parked or for sale.
        case parked(title: String)
        /// DoH gave an address, but the page has no HTML title.
        case emptyPage
        /// DoH gave no address (not found or blocked).
        case noAddress(String)
        /// The lookup or the homepage fetch did not work.
        case failed(String)
    }

    let id: String
    let host: String
    let outcome: Outcome

    var isRealSite: Bool {
        if case .realSite = outcome { return true }
        return false
    }

    /// Parked or empty pages are not crawled.
    var isParked: Bool {
        switch outcome {
        case .parked, .emptyPage: return true
        default: return false
        }
    }

    var isResolved: Bool {
        switch outcome {
        case .realSite, .parked, .emptyPage: return true
        case .noAddress, .failed: return false
        }
    }

    var statusText: String {
        switch outcome {
        case .realSite(let title, let alreadySeed):
            return alreadySeed ? "Real site (already in your seeds): “\(title)”" : "Real site: “\(title)”"
        case .parked(let title):
            return "Parked or for-sale page: “\(title)”"
        case .emptyPage:
            return "Resolved, but no HTML title (parked or empty page)"
        case .noAddress(let reason):
            return "Not found: \(reason)"
        case .failed(let reason):
            return "Lookup failed: \(reason)"
        }
    }
}

/// The app's single source of truth: settings, seeds, the local index, the
/// crawl state and the crawl log. All UI updates happen on the main actor.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var settings: CrawlSettings {
        didSet { persistSettings() }
    }
    @Published var seeds: [Seed] {
        didSet { persistSeeds() }
    }
    @Published private(set) var indexCount: Int = 0
    @Published private(set) var indexedSites: [SiteIndexSummary] = []
    @Published private(set) var isCrawling: Bool = false
    @Published private(set) var statuses: [SiteCrawlStatus] = []
    @Published private(set) var log: [LogEntry] = []
    @Published private(set) var progress = CrawlProgress(cap: 200)
    @Published private(set) var lastSummary: String = "No crawl yet. Press Start crawl."

    // Guess domains from words
    @Published private(set) var guessResults: [GuessResult] = []
    @Published private(set) var isGuessing: Bool = false
    @Published private(set) var guessStatus: String = "Type words and press the button to check likely domain names."

    let store: IndexStore

    private var engine: CrawlEngine?
    private var topUpEngine: CrawlEngine?
    private var guessTask: Task<Void, Never>?

    private static let settingsKey = "webfind.settings.v1"
    private static let seedsKey = "webfind.seeds.v1"
    private static let topUpCursorKey = "webfind.topup.cursor"
    private static let maximumLogEntries = 800

    private init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(CrawlSettings.self, from: data) {
            settings = decoded.normalized()
        } else {
            settings = CrawlSettings()
        }
        if let data = defaults.data(forKey: Self.seedsKey),
           let decoded = try? JSONDecoder().decode([Seed].self, from: data) {
            seeds = decoded
        } else {
            seeds = StarterSeeds.make()
        }
        if let opened = try? IndexStore() {
            store = opened
        } else {
            // FTS5 should always exist on iOS. Keep the app usable if the file cannot open.
            store = try! IndexStore(path: ":memory:")
        }
        let count = store.pageCount()
        indexCount = count
        indexedSites = store.siteSummaries()
        // didSet does not run during init. Write the defaults once here.
        persistSettings()
        persistSeeds()
    }

    // MARK: - Persistence

    private func persistSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    private func persistSeeds() {
        if let data = try? JSONEncoder().encode(seeds) {
            UserDefaults.standard.set(data, forKey: Self.seedsKey)
        }
    }

    // MARK: - Index

    func refreshIndexCount() {
        let count = store.pageCount()
        if count != indexCount { indexCount = count }
        let sites = store.siteSummaries()
        if sites != indexedSites { indexedSites = sites }
    }

    func search(_ query: String) -> [SearchResult] {
        store.search(query, limit: 200)
    }

    func clearIndex() {
        guard !isCrawling else { return }
        try? store.clear()
        refreshIndexCount()
    }

    // MARK: - Index browser

    /// All pages of one site, sorted by URL.
    func pages(inSite site: String) -> [IndexedPageSummary] {
        store.pages(inSite: site)
    }

    /// Deletes one page from the index. Returns false when a crawl is running
    /// or the delete failed.
    @discardableResult
    func deleteIndexedPage(url: String) -> Bool {
        guard !isCrawling else { return false }
        do {
            try store.remove(url: url)
            refreshIndexCount()
            return true
        } catch {
            return false
        }
    }

    /// Deletes every page of one site from the index. Returns how many pages
    /// were removed, or nil when a crawl is running or the delete failed.
    @discardableResult
    func deleteIndexedSite(_ site: String) -> Int? {
        guard !isCrawling else { return nil }
        do {
            let removed = try store.removeAll(inSite: site)
            refreshIndexCount()
            return removed
        } catch {
            return nil
        }
    }

    /// Crawls one site again. The site is added as a seed when it is not in the
    /// seed list yet. This crawl has Re-fetch on, so pages already in the index
    /// are fetched again. Returns a short status message for the screen.
    func crawlSiteAgain(_ site: String) -> String {
        guard !isCrawling, !isGuessing else {
            return "A crawl or domain guess is running. Stop it first, then try again."
        }
        let target = site.lowercased()
        var seed = seeds.first { $0.host == target || $0.displayName == target }
        if seed == nil {
            guard let newSeed = SeedParser.normalize("https://\(site)") else {
                return "“\(site)” is not a valid domain name, so WebFind cannot crawl it."
            }
            seeds.append(newSeed)
            seed = newSeed
        }
        guard let seed else { return "Could not start a crawl." }
        var runSettings = settings.normalized()
        runSettings.refreshExisting = true
        startCrawl(with: [seed], emptyMessage: "", override: runSettings)
        return "Crawl started for \(seed.displayName) with Re-fetch on. Follow it on the Crawl tab."
    }

    // MARK: - Seeds

    /// Adds one seed from a domain or a link. Returns false when the input is
    /// not valid or the seed already exists.
    @discardableResult
    func addSeed(_ input: String) -> Bool {
        guard let seed = SeedParser.normalize(input) else { return false }
        if seeds.contains(where: { $0.url == seed.url }) { return false }
        seeds.append(seed)
        return true
    }

    /// Imports one seed per line from a .txt file. Returns the number added.
    func importSeeds(from url: URL) -> Int {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return 0 }
        let text = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .utf16)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
        var added = 0
        for seed in SeedParser.parseTextFile(text) where !seeds.contains(where: { $0.url == seed.url }) {
            seeds.append(seed)
            added += 1
        }
        return added
    }

    func removeSeed(_ seed: Seed) {
        seeds.removeAll { $0.id == seed.id }
    }

    func restoreStarterSeeds() {
        let existing = Set(seeds.map(\.url))
        for starter in StarterSeeds.make() where !existing.contains(starter.url) {
            seeds.append(starter)
        }
    }

    // MARK: - Crawl

    func startCrawl() {
        guard !isGuessing else { return }
        startCrawl(with: seeds, emptyMessage: "No seeds yet. Add seeds in the Seeds tab, then press Start crawl.")
    }

    private func startCrawl(with seedsToCrawl: [Seed], emptyMessage: String, override: CrawlSettings? = nil) {
        guard !isCrawling else { return }
        guard !seedsToCrawl.isEmpty else {
            lastSummary = emptyMessage
            return
        }
        let runSettings = (override ?? settings).normalized()
        log = []
        statuses = []
        progress = CrawlProgress(cap: runSettings.pageCap)
        lastSummary = "Crawl is starting…"
        isCrawling = true

        let newEngine = CrawlEngine(settings: runSettings, seeds: seedsToCrawl, store: store, backgroundSession: true, label: "main")
        engine = newEngine
        newEngine.onLog = { [weak self] entry in self?.receive(entry) }
        newEngine.onProgress = { [weak self] statuses, progress in self?.receive(statuses: statuses, progress: progress) }
        newEngine.onFinished = { [weak self] summary in self?.crawlFinished(summary) }
        newEngine.start()
    }

    func stopCrawl() {
        engine?.stop()
    }

    private func receive(_ entry: LogEntry) {
        log.append(entry)
        if log.count > Self.maximumLogEntries {
            log.removeFirst(log.count - Self.maximumLogEntries)
        }
    }

    private func receive(statuses newStatuses: [SiteCrawlStatus], progress newProgress: CrawlProgress) {
        statuses = newStatuses
        progress = newProgress
    }

    private func crawlFinished(_ summary: String) {
        isCrawling = false
        lastSummary = summary
        refreshIndexCount()
        engine = nil
    }

    // MARK: - Guess domains from words

    /// Builds likely domain names from the typed words, checks each one with
    /// the AdGuard DoH resolver, and crawls the ones that look like real sites.
    /// No search engine or outside index is used.
    func startGuess(wordsInput: String) {
        guard !isCrawling, !isGuessing else { return }
        let normalized = settings.normalized()
        let candidates = DomainGuesser.candidates(
            forWords: wordsInput,
            limit: normalized.guessCandidateLimit,
            customTLDs: normalized.customTLDs
        )
        guard !candidates.isEmpty else {
            guessStatus = "Type one or more words first, for example utah solar."
            return
        }
        guessResults = []
        isGuessing = true
        guessStatus = "Checking \(candidates.count) domain names with AdGuard DoH…"
        let resolver = DoHResolver(endpoint: normalized.dohEndpoint, isEnabled: true)
        let userAgents = UserAgentProvider(settings: normalized)
        let existing = Set(seeds.map(\.url))
        let total = candidates.count

        guessTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var found: [Seed] = []
            var index = 0
            let batchSize = 4
            while index < total {
                if Task.isCancelled { break }
                let batch = Array(candidates[index..<min(index + batchSize, total)])
                index += batchSize
                let order = Dictionary(uniqueKeysWithValues: batch.enumerated().map { ($0.element.host, $0.offset) })
                let results = await withTaskGroup(of: (DomainCandidate, GuessResult).self) { group in
                    for candidate in batch {
                        let agent = userAgents.next()
                        let isExisting = existing.contains(candidate.url)
                        group.addTask {
                            let outcome = await Self.checkCandidate(
                                candidate,
                                userAgent: agent,
                                settings: normalized,
                                resolver: resolver,
                                isExistingSeed: isExisting
                            )
                            return (candidate, GuessResult(id: candidate.host, host: candidate.host, outcome: outcome))
                        }
                    }
                    var collected: [(DomainCandidate, GuessResult)] = []
                    for await item in group { collected.append(item) }
                    return collected.sorted { (order[$0.0.host] ?? 0) < (order[$1.0.host] ?? 0) }
                }
                if Task.isCancelled { break }
                for (candidate, result) in results {
                    guessResults.append(result)
                    if case .realSite = result.outcome,
                       !existing.contains(candidate.url),
                       !found.contains(where: { $0.url == candidate.url }),
                       let seed = SeedParser.normalize(candidate.url) {
                        found.append(seed)
                        addSeed(candidate.url)
                    }
                }
                let checked = min(index, total)
                let realSoFar = guessResults.filter(\.isRealSite).count
                guessStatus = "Checking domains with DoH: \(checked) of \(total) done. \(realSoFar) real \(realSoFar == 1 ? "site" : "sites") found so far."
            }

            let wasCancelled = Task.isCancelled
            isGuessing = false
            guessTask = nil
            let realCount = guessResults.filter(\.isRealSite).count
            let parkedCount = guessResults.filter(\.isParked).count
            let otherCount = total - realCount - parkedCount
            if wasCancelled {
                guessStatus = "Guess stopped: checked \(guessResults.count) of \(total). \(realCount) real \(realCount == 1 ? "site" : "sites") found."
                return
            }
            var summary = "Done: checked \(total). \(realCount) real \(realCount == 1 ? "site" : "sites"), \(parkedCount) parked or empty, \(otherCount) not found or failed."
            if found.isEmpty {
                summary += " No new seeds to crawl."
                guessStatus = summary
            } else {
                summary += " Starting a crawl of \(found.count) new \(found.count == 1 ? "seed" : "seeds"). Follow it on the Crawl tab."
                guessStatus = summary
                startCrawl(with: found, emptyMessage: "No seeds to crawl.")
            }
        }
    }

    func stopGuess() {
        guard isGuessing else { return }
        guessStatus = "Stopping…"
        guessTask?.cancel()
    }

    /// Checks one candidate: DoH first, then the homepage to read its title.
    nonisolated private static func checkCandidate(
        _ candidate: DomainCandidate,
        userAgent: String,
        settings: CrawlSettings,
        resolver: DoHResolver,
        isExistingSeed: Bool
    ) async -> GuessResult.Outcome {
        let status = await resolver.resolve(host: candidate.host, userAgent: userAgent)
        if Task.isCancelled { return .failed("cancelled") }
        switch status {
        case .blocked(let reason):
            return .noAddress(reason)
        case .failed(let reason):
            return .failed(reason)
        case .resolved:
            guard let url = URL(string: candidate.url) else { return .failed("bad candidate URL") }
            let fetched = await DirectFetcher.fetch(url: url, userAgent: userAgent, settings: settings, resolver: resolver)
            if Task.isCancelled { return .failed("cancelled") }
            switch fetched {
            case .success(let data, _, let mime, let charset):
                guard mime.isEmpty || mime.contains("html") else { return .emptyPage }
                let html = HTMLTextExtractor.decode(data: data, charset: charset)
                let parsed = HTMLTextExtractor.parse(html)
                let title = parsed.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if title.isEmpty { return .emptyPage }
                if ParkedPageDetector.looksParked(title: title) { return .parked(title: title) }
                return .realSite(title: title, alreadySeed: isExistingSeed)
            case .httpError(let code, _):
                return .failed("resolved, but the homepage gave HTTP \(code)")
            case .skipped(let reason):
                return .failed(reason)
            case .failed(let reason):
                return .failed("resolved, but the homepage fetch failed: \(reason)")
            }
        }
    }

    // MARK: - Background top-up (BGProcessingTask)

    /// Tops up a few seeds in a small batch when iOS gives the app time.
    /// The caller (BackgroundRefresh) already scheduled the next task.
    func performBackgroundTopUp(task: BGProcessingTask) {
        guard !isCrawling, !seeds.isEmpty else {
            task.setTaskCompleted(success: true)
            return
        }
        let batch = nextTopUpBatch()
        guard !batch.isEmpty else {
            task.setTaskCompleted(success: true)
            return
        }

        let topSettings = CrawlSettings().topUp(base: settings)
        let newEngine = CrawlEngine(settings: topSettings, seeds: batch, store: store, backgroundSession: false, label: "topup")
        topUpEngine = newEngine

        let once = OnceFlag()
        let complete: () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if once.trySet() {
                    self.topUpEngine?.stop()
                    self.topUpEngine = nil
                    self.indexCount = self.store.pageCount()
                    task.setTaskCompleted(success: true)
                }
            }
        }

        task.expirationHandler = {
            complete()
        }
        newEngine.onFinished = { _ in
            complete()
        }
        newEngine.start()

        // A BGProcessingTask gets only a short amount of time. Stop the batch
        // if it is still running after 20 seconds.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            complete()
        }
    }

    private func nextTopUpBatch() -> [Seed] {
        let count = min(3, seeds.count)
        guard count > 0 else { return [] }
        let defaults = UserDefaults.standard
        let start = defaults.integer(forKey: Self.topUpCursorKey) % seeds.count
        var batch: [Seed] = []
        var used = Set<String>()
        for offset in 0..<seeds.count {
            if batch.count >= count { break }
            let seed = seeds[(start + offset) % seeds.count]
            if used.contains(seed.url) { continue }
            used.insert(seed.url)
            batch.append(seed)
        }
        defaults.set((start + batch.count) % seeds.count, forKey: Self.topUpCursorKey)
        return batch
    }
}
