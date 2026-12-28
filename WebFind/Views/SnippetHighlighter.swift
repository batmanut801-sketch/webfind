import SwiftUI
import UIKit

/// Turns an FTS5 snippet (with `[[` and `]]` around matched words) and the
/// search words into a styled string. Matched words are bold and indigo.
enum SnippetHighlighter {
    static func attributed(snippet: String, terms: [String]) -> AttributedString {
        var plain = ""
        var marked: [NSRange] = []
        var markStart = 0
        var inMark = false
        var offset = 0
        var i = snippet.startIndex

        while i < snippet.endIndex {
            if snippet[i...].hasPrefix("[[") {
                inMark = true
                markStart = offset
                i = snippet.index(i, offsetBy: 2)
                continue
            }
            if snippet[i...].hasPrefix("]]") {
                inMark = false
                if offset > markStart {
                    marked.append(NSRange(location: markStart, length: offset - markStart))
                }
                i = snippet.index(i, offsetBy: 2)
                continue
            }
            let ch = snippet[i]
            plain.append(ch)
            offset += String(ch).utf16.count
            i = snippet.index(after: i)
        }
        if inMark && offset > markStart {
            marked.append(NSRange(location: markStart, length: offset - markStart))
        }

        let ns = plain as NSString
        let result = NSMutableAttributedString(string: plain)
        let baseFont = UIFont.systemFont(ofSize: 15)
        let hitFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
        let hitColor = UIColor.systemIndigo
        let fullRange = NSRange(location: 0, length: ns.length)
        result.addAttribute(.font, value: baseFont, range: fullRange)
        result.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: fullRange)

        func mark(_ range: NSRange) {
            guard range.location != NSNotFound, range.length > 0, range.location + range.length <= ns.length else { return }
            result.addAttributes([.font: hitFont, .foregroundColor: hitColor], range: range)
        }

        for range in marked {
            mark(range)
        }
        for term in terms where !term.isEmpty {
            var search = fullRange
            while search.length > 0 {
                let found = ns.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: search)
                if found.location == NSNotFound || found.length == 0 { break }
                mark(found)
                let next = found.location + found.length
                if next >= ns.length { break }
                search = NSRange(location: next, length: ns.length - next)
            }
        }
        return AttributedString(result)
    }
}
