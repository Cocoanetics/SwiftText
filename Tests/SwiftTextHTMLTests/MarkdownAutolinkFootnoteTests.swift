import Foundation
import Testing
@testable import SwiftTextHTML

@Suite("Markdown autolinks adjacent to footnotes")
struct MarkdownAutolinkFootnoteTests {

	@Test(arguments: [
		("https://example.com/report", "https://example.com/report", "https://example.com/report", ""),
		("https://example.com", "https://example.com", "https://example.com", ""),
		("www.example.com", "http://www.example.com", "www.example.com", ""),
		("jane@example.com", "mailto:jane@example.com", "jane@example.com", ""),
		("mailto:jane@example.com", "mailto:jane@example.com", "mailto:jane@example.com", ""),
		("xmpp:jane@example.com/resource", "xmpp:jane@example.com/resource", "xmpp:jane@example.com/resource", ""),
		("https://example.com&copy;", "https://example.com", "https://example.com", "©"),
		("https://example.com/report&copy;", "https://example.com/report", "https://example.com/report", "©"),
		("https://example.com/report?a=1&amp;b=2", "https://example.com/report?a=1&amp;b=2", "https://example.com/report?a=1&amp;b=2", "")
	])
	func adjacentReference(source: String, href: String, text: String, suffix: String) {
		let html = MarkdownToHTML.convert("See \(source)[^1].\n\n[^1]: Note")
		#expect(html.contains("<p>See <a href=\"\(href)\">\(text)</a>\(suffix)"
			+ "<sup><a href=\"#fn-1\" id=\"ref-1\">[1]</a></sup>.</p>"))
		#expect(html.components(separatedBy: "id=\"ref-1\"").count - 1 == 1)
		#expect(!html.contains("ref-1-2"))
		#expect(!html.contains("\u{E000}") && !html.contains("\u{E001}"))
	}

	@Test(arguments: ["", "&copy;"])
	func adjacentReferenceInsideDefinition(suffix: String) {
		let html = MarkdownToHTML.convert("Text[^1].\n\n[^1]: See https://example.com/report\(suffix)[^2].\n\n[^2]: Note")
		let trailing = suffix.isEmpty ? "" : "©"
		#expect(html.contains("<strong>[1]:</strong> See <a href=\"https://example.com/report\">https://example.com/report</a>"
			+ "\(trailing)<sup><a href=\"#fn-2\" id=\"ref-2\">[2]</a></sup>.</div>"))
		#expect(html.components(separatedBy: "id=\"ref-2\"").count - 1 == 1)
		#expect(!html.contains("ref-2-2"))
		#expect(!html.contains("\u{E000}") && !html.contains("\u{E001}"))
	}
}
