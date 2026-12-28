# WebFind

WebFind is a small, private search engine for the iPhone. You type words. It shows up to 200 sites from its own crawl that contain those words. Everything is stored on the phone in a local SQLite FTS5 index.

WebFind does **not** use Brave, Google, Bing, or any other search engine, search API, or outside index. It uses only its own local index.

## Features

- **Search tab**: a search box for any words, up to 200 results, and each result shows the title, the site name, the URL, and a short snippet with the matched words in bold indigo. A tap opens the page in the in-app browser (`SFSafariViewController`). The screen shows how many pages are indexed.
- **Crawler**: starts at each seed's homepage and looks for a sitemap: names listed in `robots.txt` (`Sitemap:` lines) first, then `sitemap.xml`, `sitemap_index.xml`, `sitemap-index.xml` and `sitemap.txt`. XML sitemaps and plain-text URL lists are read. It follows same-site links to a configurable depth (default 2). It also reads same-site `.js` script files and their `.js.map` source maps for page links that are not in the HTML; script files are not stored in the index. It has a hard page cap per crawl: you type any number from 1, with no upper limit (default 200). A value above 200 shows a quiet warning that the crawl can take a long time. It also has a delay between requests (default 1 second, selectable), and allowed and blocked domain lists. It skips non-HTML files (images, PDF, video, and more), paths that `robots.txt` disallows for the chosen user agent, and URLs that are already in the index unless "Re-fetch" is on. For each page it stores the URL, site, title, meta description, visible text, and fetch time.
- **Guess domains from words**: type words such as "utah solar". WebFind builds likely domain names (joined, hyphenated, reversed, with "the"/"my" prefixes, across `.com`, `.net`, `.org`, `.io`, `.co`, `.us`, plus any custom endings you add, such as `.ai`, `.app` or `co.uk`), checks each one with the AdGuard DoH resolver only, and adds the ones that resolve to a real site as seeds. It then crawls those seeds with the same crawler rules. A results log shows each candidate: resolved or not, and if resolved, whether it has an HTML title (a real site) or looks parked, empty or for sale. Parked and empty pages are skipped. The candidate limit is yours to set (default 200, maximum 2000). No search engine or outside index is used.
- **Page cap**: the Crawl tab and the Settings tab both have a "Pages per crawl" field. Type any positive number (floor 1). The default is 200.
- **Seeds**: a built-in starter list of 50 popular sites (news, reference, forums, shops, tech). You can add a seed by typing a domain or a full link, import a `.txt` file from the Files app (one seed per line), remove any seed, and restore the starter list.
- **User agent**: presets for Googlebot, Bingbot, Chrome on iPhone, the WebFind crawler, and a free text field for any user agent. Rotate mode uses a list of user agents, one per request. The chosen user agent is sent on every request: pages, `robots.txt`, `sitemap.xml`, and DNS lookups.
- **DNS over HTTPS**: before each fetch, WebFind resolves the host name with AdGuard DoH (`https://dns.adguard-dns.com/resolve`, JSON API). Hosts with no address (ad and tracker hosts) are not fetched. Answers are cached in memory for their TTL. The phone's system DNS is not changed. A blocked or failed lookup is shown in the crawl log.
- **Local index**: SQLite with an FTS5 virtual table inside the app. No third-party dependencies. Search works offline.
- **Indexed pages by site**: Settings has an "Indexed pages by site" screen. It lists every site in the index with its page count and the fetch time of its newest page. Tap a site to see its pages. There you can open a page, swipe left on a page to delete it, delete all pages of the site (with a confirm dialog), or crawl the site again. Crawl this site again uses Re-fetch on, so pages already in the index are updated. If the site is not a seed yet, it is added to your seeds.
- **Background work**: page downloads use a background `URLSession`, so switching apps mid-crawl keeps downloads going and results land when you return. A `BGProcessingTask` tops up a small batch of seeds when iOS allows it. Progress is honest, and Stop cancels the rest.
- **Crawl log**: every request result, per-site status, skip reason, DNS result, and error is listed (newest first). The **Export** button in the Crawl log header writes the whole log to a text (`.txt`) file and opens the iOS share sheet, so you can save it to Files, send it, or copy it. Each entry in the file is one line: date and time, kind (for example `indexed`, `warning`, `error`), site, and message. The file has a short header with the export time and the entry count.
- **App icon**: WebFind has its own icon: a white magnifying glass with a small globe in the lens on an indigo-to-violet square. The 1024×1024 icon is drawn by `scripts/MakeIcon.swift` with CoreGraphics during the build. The workflow turns it into a PNG with `sips` and checks that it has no alpha channel. No outside image files are needed.

## Screens

| Tab | What it does | Main controls |
| --- | --- | --- |
| Search | Searches the local index for up to 200 pages that contain all typed words. Shows title, site, URL, and a highlighted snippet. Shows the page count. | Search box, clear button, result list, in-app browser sheet |
| Crawl | Starts and stops a crawl. Shows progress, per-site status, and the crawl log. Has the page cap field and a link to "Guess domains from words". | Start crawl, Stop, Pages per crawl field, Guess domains from words, progress bar, counters (indexed, skipped, failed), per-site rows, log rows, Export (saves the log as a .txt file) |
| Guess domains from words (on the Crawl tab) | Builds likely domain names from typed words, checks them with AdGuard DoH only, and crawls the ones that resolve to real sites. | Words field, Custom domain endings field (optional, up to 20), candidate limit field (default 200, max 2000), count of candidates to check, Check domains and crawl real sites, Stop guess, results log |
| Seeds | Lists all seeds and lets you manage them. | Add seed field, Add, Import `.txt`, swipe to delete, Restore starter seeds, count |
| Settings | Holds all crawler options and opens the index browser. | User agent mode and presets, custom user agent, rotation list, page cap field (any number from 1, default 200, no upper limit), depth, delay, re-fetch toggle, DoH on/off and endpoint, allowed and blocked domain lists, pages indexed, Indexed pages by site, clear local index |
| Indexed pages by site (on the Settings tab) | Lists every site in the local index, then the pages of the chosen site. | Sites list with page counts, pages list, tap a page to open it, swipe to delete one page, Crawl this site again, Delete all pages from this site (with confirm dialog) |

## How it works

### Search

Each typed word is cleaned to letters and numbers and turned into an FTS5 prefix term, for example `"quantum"* AND "telescope"*`. Only pages that contain all words are returned, best matches first (BM25 with more weight on the title). The result cap is 200. `snippet()` returns a short piece of the visible text with the matched words marked. The app turns that into a styled text and also highlights any word that matches the query.

### Crawler

1. Each seed is prepared first: WebFind fetches `robots.txt`, then looks for a sitemap. Sitemap names listed in `robots.txt` are tried first, then the common names `sitemap.xml`, `sitemap_index.xml`, `sitemap-index.xml` and `sitemap.txt`. Reading stops at the first file that gives links. A sitemap index reads up to 3 child sitemaps. Every request uses the next user agent and goes through DoH first.
2. The homepage (depth 0) and same-site sitemap URLs (depth 1) go into the seed's queue. Sitemap links that are already in the index are skipped before queuing (unless Re-fetch is on), so the 100 queued links go to new pages.
3. Pages are scheduled round-robin across seeds, at most 3 downloads at a time and never more than the page cap. Each seed gets a fair share of the page cap at first (for example 4 pages each with 50 seeds and a cap of 200), so a few sites do not take all the pages. When a seed has no links left or finishes early, its unused pages go to the other seeds. Each scheduled page waits for the configured delay.
4. For each downloaded page: check the HTTP status, skip non-HTML (by `Content-Type`) and files larger than 3 MB, reject off-site redirects, read the HTML (script, style, noscript, and similar content is removed), then store it with an upsert.
5. If the page depth is below the maximum, same-site links are added to the queue. Links without `http`/`https`, links with fragment-only or `mailto:`/`javascript:` targets, file links (`.pdf`, `.jpg`, `.mp4`, `.zip`, ...), tracking query parameters (`utm_*`, `fbclid`, `gclid`, ...), other sites, and domains on the blocked list (or not on the allowed list) are removed.
6. Same-site script files on an indexed page (`<script src>`, `.js`, `.mjs` or `.map`, up to 6 per page) are queued too, and a script can add its `.js.map` source map. WebFind reads quoted paths that start with `/` and full http(s) URLs in the script, and the `sourcesContent` of the source map. New same-site page links go into the queue at the next depth. Script files are not stored in the index.
7. `robots.txt` is applied for the user agent of each request. Crawler user agents use their own group (`Googlebot`, `bingbot`, `WebFindBot`); browser-like user agents use the `*` group.

### Guess domains from words

This mode uses only the app's own logic and the AdGuard DoH resolver. It does not ask a search engine or any outside index.

1. The typed words are cleaned to lower-case ASCII letters and digits. Diacritics are folded (`café` becomes `cafe`), duplicates are dropped, and only the first 8 words are used.
2. Base names are built, most likely first: joined (`utahsolar`), hyphenated (`utah-solar`), reversed (`solarutah`), reversed and hyphenated (`solar-utah`), then `the` and `my` prefixes on the joined form (`theutahsolar`, `myutahsolar`). For three or more words, word pairs are added in both orders, joined and hyphenated (`utahsolar`, `solarpower`, `utah-power`, ...). For the example "utah solar" this gives 6 base names, and with the 6 TLDs (`.com`, `.net`, `.org`, `.io`, `.co`, `.us`) 36 candidates.
3. Each base name is combined with each ending. The built-in endings (`.com`, `.net`, `.org`, `.io`, `.co`, `.us`) come first, then the custom domain endings you typed (up to 20, for example `.ai`, `.app`, `xyz` or `co.uk`). A leading dot is optional. A custom ending needs at least one letter and may use letters, digits, hyphens and single dots between labels; built-in endings and duplicates are dropped. The list stops at the candidate limit (default 200, allowed 1 to 2000). The screen shows the endings used and how many candidates will be checked before you start.
4. Each candidate (all base names across all endings) is checked with `DoHResolver` (AdGuard JSON API at `/resolve`). Hosts with no address (NXDOMAIN or blocked) are shown as "Not found". A lookup error is shown as "Lookup failed".
5. For a host that resolves, WebFind fetches the homepage once with the normal user agent and reads its HTML title.
   - No HTML title, or a non-HTML page: shown as parked or empty and skipped.
   - A title that matches the parked-page list (for example "is for sale", "domain is parked", "buy this domain", "under construction", "coming soon", "welcome to nginx", "index of /", "account suspended") is shown as parked or for-sale and skipped.
   - Any other title: shown as "Real site" with the title. The host is added as a seed and crawled with your normal rules: depth, page cap, delay, user agent, robots.txt and the allowed/blocked lists.
6. Candidates are checked 4 at a time. The results log lists every candidate in order with its outcome. Stop guess cancels the rest.
7. When the checks end, WebFind starts a crawl of the new seeds found and shows it on the Crawl tab. Existing seeds are marked "already in your seeds" and are not added twice.

### User agents

| Preset | Value |
| --- | --- |
| Googlebot | `Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)` |
| Bingbot | `Mozilla/5.0 (compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm)` |
| Chrome on iPhone | `Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0.6778.73 Mobile/15E148 Safari/604.1` |
| WebFind crawler | `WebFindBot/1.0 (+https://github.com/batmanut801-sketch/webfind)` |
| Custom | Any text you type |

### DNS over HTTPS

`DoHResolver` sends `GET <endpoint>?name=<host>&type=A` with `Accept: application/dns-json` and the current user agent. If there is no `A` answer, it asks for `AAAA`. AdGuard returns `0.0.0.0` or `::` (or NXDOMAIN) for blocked hosts. A host with no usable address is **not fetched**, and the log shows "DoH gave no address". An answer is cached in memory for its TTL (clamped to 30 to 3600 seconds). A network or HTTP error is reported as a failed lookup in the log, and the crawl continues with the next link.

The default endpoint is `https://dns.adguard-dns.com/resolve`. Version 1.0.0 and 1.1.0 used `https://dns.adguard-dns.com/dns-query` for the same JSON request. AdGuard changed that path: `/dns-query` now accepts only the binary DNS format and answers a `?name=` request with HTTP 400 ("no 'dns' query parameter found"). Saved settings with the old AdGuard path are moved to `/resolve` automatically. If you typed another custom endpoint, it is kept as is.

When the DoH server sends an HTTP error code, the log shows the code and a short piece of the server's text, for example `Lookup failed: DoH HTTP 400: no 'dns' query parameter found`.

WebFind does not change the phone's DNS settings. After a host passes the DoH check, the page request itself is made by iOS `URLSession` to the original host name.

### Background behaviour

- Page downloads run in a background `URLSession` (`URLSessionConfiguration.background`). When you switch apps, the downloads continue. When you come back, the delegate receives each finished file, parses it, and adds it to the index.
- `robots.txt` and `sitemap.xml` fetches are small foreground requests. They run while the app is active.
- `BGProcessingTask` (`com.frankcontreras.webfind.refresh`, registered in `BackgroundRefresh.swift`) is scheduled when the app goes to the background, at least one hour later. When iOS runs it, WebFind crawls 3 seeds (rotating through the seed list) with a cap of 12 pages, depth 1, delay 0.2 seconds, and re-fetch on. The task stops itself after 20 seconds or when the batch ends.
- Stop cancels the session and all remaining work. Pages that were already stored stay in the index.

### Local index

`WebFindCore/IndexStore.swift` opens one SQLite file in `Application Support/WebFind/webfind.sqlite` (WAL mode).

```sql
CREATE TABLE pages (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    url TEXT NOT NULL UNIQUE,
    site TEXT NOT NULL,
    title TEXT NOT NULL,
    description TEXT NOT NULL,
    content TEXT NOT NULL,
    fetched_at REAL NOT NULL
);
CREATE VIRTUAL TABLE pages_fts USING fts5(
    title, description, content,
    content='pages', content_rowid='id',
    tokenize='unicode61 remove_diacritics 2'
);
```

Triggers keep `pages_fts` in sync for inserts, updates, and deletes. Search uses `bm25()` and `snippet()`.

## Project layout

```
WebFind/                 SwiftUI app (Search, Crawl, Guess domains from words, Seeds, Settings, Indexed pages)
WebFindCore/             Swift package: HTML reader, link filter, robots.txt, sitemap reader,
                         seeds, user agents, DoH resolver and parser, domain guesser and
                         parked-page detector, SQLite FTS5 index
WebFindCore/Tests/       Unit tests and the FTS end-to-end dry run
scripts/MakeIcon.swift   Draws the 1024x1024 app icon with CoreGraphics (used by the build)
project.yml              XcodeGen project definition
.github/workflows/       "Build unsigned iOS IPA" workflow
```

## Build information

- **Workflow**: `Build unsigned iOS IPA` in `.github/workflows/build-ipa.yml`. It runs on every push to `main` and on manual dispatch.
- **Runner**: `macos-15` (free for public repositories).
- **Steps**: run the `WebFindCore` unit tests with `swift test`, install XcodeGen, draw the app icon with `swift scripts/MakeIcon.swift` into `WebFind/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png` and turn it into a PNG without alpha with `sips`, generate `WebFind.xcodeproj`, build for `iphoneos` with code signing turned off (`CODE_SIGNING_ALLOWED=NO`, `CODE_SIGNING_REQUIRED=NO`, empty identity and team), package `Payload/WebFind.app` into `WebFind.ipa` (with the compiled icon files), verify that it is unsigned and arm64, upload it as a workflow artifact, and publish the GitHub release **`ipa-8`** with the asset **`WebFind.ipa`**. (Releases [`ipa-1`](../../releases/tag/ipa-1), [`ipa-2`](../../releases/tag/ipa-2), [`ipa-3`](../../releases/tag/ipa-3), [`ipa-4`](../../releases/tag/ipa-4), [`ipa-5`](../../releases/tag/ipa-5), [`ipa-6`](../../releases/tag/ipa-6) and [`ipa-7`](../../releases/tag/ipa-7) stay online for the older versions.)
- **Unsigned check**: the IPA must contain `Payload/WebFind.app/WebFind` for `arm64` only, the app icon files (`AppIcon60x60@2x.png`), no `_CodeSignature` folder, no `embedded.mobileprovision`, and `codesign -dv` must report that the app is not signed.
- **Install**: download `WebFind.ipa` from release [`ipa-8`](../../releases/tag/ipa-8), sign it on the iPhone with LCSign, and install it. The app targets iOS 17 or newer and was made for iOS 26.
- **Bundle ID**: `com.frankcontreras.webfind`. Version 1.6.0 (build 8).
- **Build locally** (macOS with Xcode 16 or newer):

```sh
brew install xcodegen
swift test --package-path WebFindCore
ICON=WebFind/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png
swift scripts/MakeIcon.swift "$ICON"
sips -s format jpeg -s formatOptions 100 "$ICON" --out /tmp/webfind-icon.jpg
sips -s format png /tmp/webfind-icon.jpg --out "$ICON"
xcodegen generate
xcodebuild -project WebFind.xcodeproj -scheme WebFind -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" DEVELOPMENT_TEAM="" build
```

## Tests

`swift test --package-path WebFindCore` runs 89 tests on the macOS runner:

- `HTMLTextExtractorTests`: title, meta description, visible text, script/style removal, entities, links, base tag, malformed HTML, charset decoding.
- `LinkFilterTests`: URL cleanup, tracking parameters, non-HTML files, same-site subdomains, allowed/blocked lists.
- `DoHResolverTests`: JSON answer parsing, `0.0.0.0` blocking, NXDOMAIN, A then AAAA, caching and TTL, HTTP and network errors (HTTP code plus a short server text in the message), request URL and headers (`/resolve` by default).
- `RobotsTxtTests`: group selection (Googlebot, Bingbot, WebFindBot, `*`), wildcards, longest match, Allow ties, query strings.
- `SitemapAndSeedTests`, `UserAgentsTests`: sitemap and sitemap index parsing, seed normalization and `.txt` import, 50 unique starter seeds, presets, rotation, settings cleaning and JSON round trip, page cap kept without an upper limit (5000 and 1,000,000 stay as typed, floor 1), candidate limit clamped to 1 to 2000, old saved settings without the candidate limit still decode, old AdGuard `/dns-query` endpoints move to `/resolve` while other custom endpoints stay as typed, and custom domain endings are cleaned (leading dots removed, built-ins and duplicates dropped).
- `IndexStoreTests`: an end-to-end dry run of the FTS index with fake pages (single word, prefix, two words, snippets, special characters, upsert refresh, 200 result cap, remove, clear), reopening the database, diacritics folding, site summaries (page counts, newest fetch time, order), pages of one site sorted by URL, and removing one page or all pages of a site while the search index stays in sync.
- `LogExportTests`: the exported crawl log text: header lines and entry count, newest entry first, one line per entry even when a message has line breaks, empty site shown as `-`, and an empty log.
- `CrawlScheduleTests`: the fair share of the page cap across seeds (200 over 50 seeds gives 4 each, rounded up, never zero, and bad input gives 0).
- `SiteDiscoveryTests`: sitemap names in robots.txt, sitemap candidate order and limit (other sites skipped), plain-text sitemaps, links in JavaScript (quoted paths, full URLs, escaped slashes, template strings skipped), source maps (`sourcesContent` and `sourceMappingURL`), and `<script src>` links in HTML.
- `DomainGuesserTests`, `ParkedPageDetectorTests`: word cleaning, joined/hyphenated/reversed/prefix base names, word pairs, all six TLDs, candidate counts for two to five words, the candidate limit and its 1 to 2000 clamp, custom domain endings (cleaning, invalid entries, the 20-ending cap, list parsing, candidates with `.ai` and `co.uk` after the built-in endings), candidate URLs that normalize to valid seeds, parked and for-sale titles, and real-site titles that must not be flagged.

## Honest limits

- WebFind does not run JavaScript. Pages that build their text with JavaScript may give little or no visible text, and WebFind skips pages without readable HTML.
- The DoH step is a check before each fetch. The page request after the check goes to the host name through iOS `URLSession`.
- Background downloads need the app process to stay alive (suspended is fine). If you force-quit WebFind during a crawl, the remaining queue is not restored.
- `BGProcessingTask` is best effort. iOS decides when, and if, it runs.
- A `robots.txt` fetch that fails with a network error is logged, and the crawl continues with all paths allowed for that site.
- Sitemap files are read as XML or as a plain-text URL list (`.txt`, one URL per line). Compressed sitemaps (`.xml.gz`) are not unpacked.
- A seed tries at most 6 sitemap files: names from `robots.txt` first, then `sitemap.xml`, `sitemap_index.xml`, `sitemap-index.xml` and `sitemap.txt`. Reading stops at the first file that gives links. A sitemap index reads up to 3 child sitemaps per seed, and each seed queues up to 100 new same-site sitemap URLs. Sitemap links already in the index are skipped (unless Re-fetch is on).
- Script reading does not run JavaScript. It only looks for quoted paths that start with `/` and full http(s) URLs in the `.js` file, and for links in the `sourcesContent` of its source map. Script files count toward the page cap and the fair share, and they are not stored in the index.
- The fair share is a starting share, not a hard limit per site. If other seeds have no links left (for example because robots.txt blocks them or the site failed), their pages go to the seeds that still have links.
- The page cap has no upper limit, but the crawl speed still depends on the delay between requests. A cap of 5000 with a 1 second delay takes well over an hour, and iOS may pause the app when it is in the background.
- "Guess domains from words" only tests the name patterns listed above. It does not ask a domain registry, and it does not try other word orders or synonyms. A host counts as a real site when its homepage has an HTML title that is not on the parked-page phrase list. A page that builds its title with JavaScript looks empty to WebFind.
- Custom domain endings are only name endings to try. WebFind does not check whether an ending is a real or active top-level domain. An ending that does not exist simply gives "Not found" from DoH.
- The app icon is drawn by code, not by a designer. It has one 1024×1024 image in the asset catalog; there is no separate dark or tinted icon variant.

## Support

I'm here helping the community and would appreciate your help. Venmo me at https://venmo.com/u/Frank-Contreras-80

## License

MIT. See [LICENSE](LICENSE).
