import XCTest
@testable import WebFindCore

final class HTMLTextExtractorTests: XCTestCase {
    func testExtractsTitleMetaTextAndLinks() {
        let html = """
        <!DOCTYPE html>
        <html><head>
        <title>  Ada &amp; the Analytical Engine </title>
        <meta name="description" content="A short history of the first programmer.">
        <meta property="og:description" content="Fallback description">
        <style>body { color: red; } .hidden { display: none; }</style>
        <script>var secret = "not visible text"; function track() {}</script>
        </head>
        <body>
        <!-- a comment that must not show -->
        <h1>Ada Lovelace</h1>
        <p>She wrote the <b>first</b> algorithm for Charles Babbage&#39;s engine.</p>
        <noscript>Enable JavaScript to see this.</noscript>
        <a href="/wiki/Charles_Babbage">Charles Babbage</a>
        <a href='https://example.org/notes?x=1&amp;y=2'>Notes</a>
        <img src="babbage.png" alt="Babbage">
        </body></html>
        """
        let page = HTMLTextExtractor.parse(html)

        XCTAssertEqual(page.title, "Ada & the Analytical Engine")
        XCTAssertEqual(page.metaDescription, "A short history of the first programmer.")
        XCTAssertTrue(page.text.contains("Ada Lovelace"))
        XCTAssertTrue(page.text.contains("She wrote the first algorithm for Charles Babbage's engine."))
        XCTAssertFalse(page.text.contains("color: red"))
        XCTAssertFalse(page.text.contains("not visible text"))
        XCTAssertFalse(page.text.contains("must not show"))
        XCTAssertFalse(page.text.contains("Enable JavaScript"))
        XCTAssertFalse(page.text.contains("var secret"))
        XCTAssertFalse(page.text.contains("<"))
        XCTAssertEqual(page.rawLinks, ["/wiki/Charles_Babbage", "https://example.org/notes?x=1&y=2"])
    }

    func testBlockElementsBecomeSeparateLines() {
        let html = "<html><body><ul><li>One</li><li>Two</li></ul><p>First   paragraph</p><p>Second<br>line</p></body></html>"
        let page = HTMLTextExtractor.parse(html)
        let lines = page.text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines, ["One", "Two", "First paragraph", "Second", "line"])
    }

    func testQuotedAttributesCanContainAngleBrackets() {
        let html = #"<p>Before</p><a title="a > b" href="/x">Link text</a><p>After</p>"#
        let page = HTMLTextExtractor.parse(html)
        XCTAssertEqual(page.rawLinks, ["/x"])
        XCTAssertEqual(page.text, "Before\nLink text\nAfter")
    }

    func testMetaInReversedAttributeOrderAndCase() {
        let html = #"<html><head><META CONTENT="Reversed order" NAME="Description"></head><body><p>Body</p></body></html>"#
        let page = HTMLTextExtractor.parse(html)
        XCTAssertEqual(page.metaDescription, "Reversed order")
    }

    func testOpenGraphDescriptionIsTheFallback() {
        let html = #"<html><head><meta property="og:description" content="From Open Graph"></head><body><p>Body</p></body></html>"#
        let page = HTMLTextExtractor.parse(html)
        XCTAssertEqual(page.metaDescription, "From Open Graph")
    }

    func testBaseTagResolvesRelativeLinks() {
        let html = #"<html><head><base href="https://example.com/dir/"></head><body><a href="page.html">Page</a><a href="/root.html">Root</a></body></html>"#
        let page = HTMLTextExtractor.parse(html)
        XCTAssertEqual(page.rawLinks, ["https://example.com/dir/page.html", "https://example.com/root.html"])
    }

    func testMalformedHTMLStillProducesText() {
        let unclosed = HTMLTextExtractor.parse("<html><body><p>Hello <b>world")
        XCTAssertTrue(unclosed.text.contains("Hello"))
        XCTAssertTrue(unclosed.text.contains("world"))

        let cutTag = HTMLTextExtractor.parse("<div>One<div>Two<span class=\"x")
        XCTAssertTrue(cutTag.text.contains("One"))
        XCTAssertTrue(cutTag.text.contains("Two"))

        let unclosedScript = HTMLTextExtractor.parse("<p>Visible</p><script>var hidden = 1;")
        XCTAssertEqual(unclosedScript.text, "Visible")

        let empty = HTMLTextExtractor.parse("")
        XCTAssertEqual(empty.title, "")
        XCTAssertEqual(empty.text, "")
        XCTAssertTrue(empty.rawLinks.isEmpty)
    }

    func testEntitiesAreDecoded() {
        XCTAssertEqual(HTMLTextExtractor.decodeEntities("Tom &amp; Jerry"), "Tom & Jerry")
        XCTAssertEqual(HTMLTextExtractor.decodeEntities("5 &lt; 6 &amp;&amp; 7 &gt; 6"), "5 < 6 && 7 > 6")
        XCTAssertEqual(HTMLTextExtractor.decodeEntities("&#169; 2026 &#x2764;"), "\u{00A9} 2026 \u{2764}")
        XCTAssertEqual(HTMLTextExtractor.decodeEntities("It&rsquo;s fine &mdash; &hellip;"), "It\u{2019}s fine \u{2014} \u{2026}")
        // A bare ampersand and an unknown entity stay as they are.
        XCTAssertEqual(HTMLTextExtractor.decodeEntities("AT&T and &bogus; and &#99999999;"), "AT&T and &bogus; and &#99999999;")
    }

    func testDecodeDataUsesCharsetWhenNotUTF8() {
        let utf8 = Data("Caf\u{00E9} \u{2014} UTF-8".utf8)
        XCTAssertEqual(HTMLTextExtractor.decode(data: utf8), "Caf\u{00E9} \u{2014} UTF-8")

        let latin1 = Data([0x43, 0x61, 0x66, 0xE9, 0x20, 0x6F, 0x6B])
        XCTAssertEqual(HTMLTextExtractor.decode(data: latin1), "Caf\u{00E9} ok")
        XCTAssertEqual(HTMLTextExtractor.decode(data: latin1, charset: "iso-8859-1"), "Caf\u{00E9} ok")

        let withBOM = Data([0xEF, 0xBB, 0xBF] + Array("Hello".utf8))
        XCTAssertEqual(HTMLTextExtractor.decode(data: withBOM), "Hello")
    }
}
