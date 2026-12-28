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
    @Published private(set) var isCrawling: Bool = false
    @Published private(set) var statuses: [SiteCrawlStatus] = []
    @Published private(set) var log: [LogEntry] = []
    @Published private(set) var progress = CrawlProgress(cap: 200)
    @Published private(set) var lastSummary: String = "No crawl yet. Press Start crawl."

    let store: IndexStore

    private var engine: CrawlEngine?
    private var topUpEngine: CrawlEngine?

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
    }

    func search(_ query: String) -> [SearchResult] {
        store.search(query, limit: 200)
    }

    func clearIndex() {
        guard !isCrawling else { return }
        try? store.clear()
        indexCount = store.pageCount()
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
        guard !isCrawling else { return }
        guard !seeds.isEmpty else {
            lastSummary = "No seeds yet. Add seeds in the Seeds tab, then press Start crawl."
            return
        }
        log = []
        statuses = []
        progress = CrawlProgress(cap: settings.normalized().pageCap)
        lastSummary = "Crawl is starting…"
        isCrawling = true

        let newEngine = CrawlEngine(settings: settings, seeds: seeds, store: store, backgroundSession: true, label: "main")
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
        indexCount = store.pageCount()
        engine = nil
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
