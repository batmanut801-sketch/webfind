import Foundation
import CSQLite

/// Splits a search string into clean words for the FTS5 query.
public enum SearchQuery {
    /// Lowercase words with letters and numbers only. Up to 12 words.
    public static func tokens(from query: String, maximum: Int = 12) -> [String] {
        var out: [String] = []
        var current = String.UnicodeScalarView()
        func flush() {
            if !current.isEmpty {
                out.append(String(current))
                current = String.UnicodeScalarView()
            }
        }
        for scalar in query.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.append(scalar)
            } else {
                flush()
            }
        }
        flush()
        // Remove duplicates but keep the order.
        var seen = Set<String>()
        var unique: [String] = []
        for token in out where !seen.contains(token) {
            seen.insert(token)
            unique.append(token)
            if unique.count >= maximum { break }
        }
        return unique
    }

    /// Builds an FTS5 MATCH expression: every word must match, as a prefix.
    public static func ftsExpression(for query: String) -> String? {
        let tokens = tokens(from: query)
        if tokens.isEmpty { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }
}

/// One site in the local index: its name, how many pages it has and when its
/// newest page was fetched.
public struct SiteIndexSummary: Identifiable, Hashable, Sendable {
    public var site: String
    public var pageCount: Int
    public var lastFetchedAt: Date

    public var id: String { site }

    public init(site: String, pageCount: Int, lastFetchedAt: Date) {
        self.site = site
        self.pageCount = pageCount
        self.lastFetchedAt = lastFetchedAt
    }
}

/// One page of a site in the index, without its text.
public struct IndexedPageSummary: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var url: String
    public var site: String
    public var title: String
    public var fetchedAt: Date

    public init(id: Int64, url: String, site: String, title: String, fetchedAt: Date) {
        self.id = id
        self.url = url
        self.site = site
        self.title = title
        self.fetchedAt = fetchedAt
    }

    public var displayTitle: String {
        title.isEmpty ? url : title
    }
}

/// The local search index: SQLite with an FTS5 virtual table that mirrors
/// the `pages` table through triggers. All calls are serialized.
public final class IndexStore {
    public enum IndexError: Error, LocalizedError {
        case openFailed(String)
        case sqlite(String)
        case unavailable

        public var errorDescription: String? {
            switch self {
            case .openFailed(let message): return "Could not open the index: \(message)"
            case .sqlite(let message): return "Index error: \(message)"
            case .unavailable: return "The index is not open."
            }
        }
    }

    public let path: String
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.frankcontreras.webfind.index")
    private static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Default database location: Application Support/WebFind/webfind.sqlite.
    public static func defaultPath() throws -> String {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = base.appendingPathComponent("WebFind", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("webfind.sqlite").path
    }

    /// Opens (and creates if needed) the index. Pass ":memory:" or a file path in tests.
    public init(path: String? = nil) throws {
        let resolved = try path ?? IndexStore.defaultPath()
        self.path = resolved
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(resolved, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let handle { sqlite3_close(handle) }
            throw IndexError.openFailed(message)
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 5000)
        try queue.sync {
            if resolved != ":memory:" {
                try exec("PRAGMA journal_mode=WAL;")
            }
            try migrate()
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    // MARK: - Schema

    private func migrate() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS pages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            url TEXT NOT NULL UNIQUE,
            site TEXT NOT NULL,
            title TEXT NOT NULL,
            description TEXT NOT NULL,
            content TEXT NOT NULL,
            fetched_at REAL NOT NULL
        );
        """)
        try exec("""
        CREATE VIRTUAL TABLE IF NOT EXISTS pages_fts USING fts5(
            title,
            description,
            content,
            content='pages',
            content_rowid='id',
            tokenize='unicode61 remove_diacritics 2'
        );
        """)
        try exec("""
        CREATE TRIGGER IF NOT EXISTS pages_ai AFTER INSERT ON pages BEGIN
            INSERT INTO pages_fts(rowid, title, description, content)
            VALUES (new.id, new.title, new.description, new.content);
        END;
        """)
        try exec("""
        CREATE TRIGGER IF NOT EXISTS pages_ad AFTER DELETE ON pages BEGIN
            INSERT INTO pages_fts(pages_fts, rowid, title, description, content)
            VALUES ('delete', old.id, old.title, old.description, old.content);
        END;
        """)
        try exec("""
        CREATE TRIGGER IF NOT EXISTS pages_au AFTER UPDATE ON pages BEGIN
            INSERT INTO pages_fts(pages_fts, rowid, title, description, content)
            VALUES ('delete', old.id, old.title, old.description, old.content);
            INSERT INTO pages_fts(rowid, title, description, content)
            VALUES (new.id, new.title, new.description, new.content);
        END;
        """)
    }

    // MARK: - Writing

    /// Adds a page or replaces the page with the same URL.
    /// The FTS5 table is updated by triggers.
    public func upsert(_ page: IndexedPage) throws {
        try queue.sync {
            guard let db else { throw IndexError.unavailable }
            let stmt = try prepare("""
            INSERT INTO pages(url, site, title, description, content, fetched_at)
            VALUES(?1, ?2, ?3, ?4, ?5, ?6)
            ON CONFLICT(url) DO UPDATE SET
                site = excluded.site,
                title = excluded.title,
                description = excluded.description,
                content = excluded.content,
                fetched_at = excluded.fetched_at;
            """, db: db)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, page.url)
            bindText(stmt, 2, page.site)
            bindText(stmt, 3, page.title)
            bindText(stmt, 4, page.metaDescription)
            bindText(stmt, 5, String(page.text.prefix(IndexStore.maximumStoredCharacters)))
            sqlite3_bind_double(stmt, 6, page.fetchedAt.timeIntervalSince1970)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw IndexError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    /// True when a page with this URL is already stored.
    public func contains(url: String) -> Bool {
        queue.sync {
            guard let db else { return false }
            guard let stmt = try? prepare("SELECT 1 FROM pages WHERE url = ?1 LIMIT 1;", db: db) else { return false }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, url)
            return sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    /// Removes one page from the index.
    public func remove(url: String) throws {
        try queue.sync {
            guard let db else { throw IndexError.unavailable }
            let stmt = try prepare("DELETE FROM pages WHERE url = ?1;", db: db)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, url)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw IndexError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    /// Removes every page that belongs to a site. Returns how many pages were removed.
    @discardableResult
    public func removeAll(inSite site: String) throws -> Int {
        try queue.sync {
            guard let db else { throw IndexError.unavailable }
            let stmt = try prepare("DELETE FROM pages WHERE site = ?1;", db: db)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, site)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw IndexError.sqlite(String(cString: sqlite3_errmsg(db)))
            }
            return Int(sqlite3_changes(db))
        }
    }

    /// Removes all pages. The schema stays.
    public func clear() throws {
        try queue.sync {
            guard let db else { throw IndexError.unavailable }
            try exec("DELETE FROM pages;", db: db)
        }
    }

    // MARK: - Reading

    /// Number of pages in the index.
    public func pageCount() -> Int {
        queue.sync {
            guard let db else { return 0 }
            guard let stmt = try? prepare("SELECT COUNT(*) FROM pages;", db: db) else { return 0 }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                return Int(sqlite3_column_int64(stmt, 0))
            }
            return 0
        }
    }

    /// Every site in the index, with its page count and the fetch time of its
    /// newest page. Sites with the most pages come first, then by name.
    public func siteSummaries() -> [SiteIndexSummary] {
        queue.sync {
            guard let db else { return [] }
            guard let stmt = try? prepare("""
            SELECT site, COUNT(*), MAX(fetched_at)
            FROM pages
            GROUP BY site
            ORDER BY COUNT(*) DESC, site COLLATE NOCASE ASC;
            """, db: db) else { return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [SiteIndexSummary] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(SiteIndexSummary(
                    site: columnText(stmt, 0),
                    pageCount: Int(sqlite3_column_int64(stmt, 1)),
                    lastFetchedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
                ))
            }
            return out
        }
    }

    /// All pages of one site, sorted by URL. Page text is not loaded.
    public func pages(inSite site: String) -> [IndexedPageSummary] {
        queue.sync {
            guard let db else { return [] }
            guard let stmt = try? prepare("""
            SELECT id, url, site, title, fetched_at
            FROM pages
            WHERE site = ?1
            ORDER BY url COLLATE NOCASE ASC;
            """, db: db) else { return [] }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, site)
            var out: [IndexedPageSummary] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(IndexedPageSummary(
                    id: sqlite3_column_int64(stmt, 0),
                    url: columnText(stmt, 1),
                    site: columnText(stmt, 2),
                    title: columnText(stmt, 3),
                    fetchedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                ))
            }
            return out
        }
    }

    /// Searches the FTS5 index. Returns at most `limit` results (capped at 200),
    /// best matches first, each with a snippet around the matched words.
    public func search(_ query: String, limit: Int = 200) -> [SearchResult] {
        guard let match = SearchQuery.ftsExpression(for: query) else { return [] }
        let capped = max(1, min(limit, 200))
        return queue.sync {
            guard let db else { return [] }
            do {
                let stmt = try prepare("""
                SELECT p.id, p.url, p.site, p.title, p.description, p.fetched_at,
                       snippet(pages_fts, 2, '[[', ']]', '…', 28) AS snip
                FROM pages_fts
                JOIN pages AS p ON p.id = pages_fts.rowid
                WHERE pages_fts MATCH ?1
                ORDER BY bm25(pages_fts, 8.0, 4.0, 1.0)
                LIMIT ?2;
                """, db: db)
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, match)
                sqlite3_bind_int(stmt, 2, Int32(capped))
                var results: [SearchResult] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    results.append(SearchResult(
                        id: sqlite3_column_int64(stmt, 0),
                        url: columnText(stmt, 1),
                        site: columnText(stmt, 2),
                        title: columnText(stmt, 3),
                        metaDescription: columnText(stmt, 4),
                        snippet: columnText(stmt, 6),
                        fetchedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
                    ))
                }
                return results
            } catch {
                return []
            }
        }
    }

    public static let maximumStoredCharacters = 60_000

    // MARK: - SQLite helpers

    private func exec(_ sql: String, db: OpaquePointer? = nil) throws {
        guard let handle = db ?? self.db else { throw IndexError.unavailable }
        var message: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &message)
        if rc != SQLITE_OK {
            let text = message.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            if let message { sqlite3_free(message) }
            throw IndexError.sqlite(text)
        }
    }

    private func prepare(_ sql: String, db: OpaquePointer) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            throw IndexError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        guard let stmt else { throw IndexError.sqlite("could not prepare statement") }
        return stmt
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, IndexStore.transientDestructor)
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cString = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cString)
    }
}
