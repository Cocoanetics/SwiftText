import Foundation
import Testing
@testable import SwiftTextEPUB

@Suite("EPUB autolinks adjacent to footnotes")
struct EpubAutolinkFootnoteTests {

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
		let markdown = "# Chapter\n\nSee \(source)[^1].\n\n[^1]: Note"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions())
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains("<p>See <a href=\"\(href)\">\(text)</a>\(suffix)<sup>"
			+ "<a href=\"#fn-1\" id=\"ref-1\" class=\"noteref\" epub:type=\"noteref\" role=\"doc-noteref\">1</a></sup>.</p>"))
		#expect(chapter.components(separatedBy: "id=\"ref-1\"").count - 1 == 1)
		#expect(!chapter.contains("ref-1-2"))
		#expect(!chapter.contains("\u{E000}") && !chapter.contains("\u{E001}"))
		expectWellFormedXML(chapter, "autolink adjacent to footnote")
	}

	@Test(arguments: ["", "&copy;"])
	func adjacentReferenceInsideDefinition(suffix: String) {
		let markdown = "# Chapter\n\nText[^1].\n\n[^1]: See https://example.com/report\(suffix)[^2].\n\n[^2]: Note"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions())
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		let trailing = suffix.isEmpty ? "" : "©"
		#expect(chapter.contains("See <a href=\"https://example.com/report\">https://example.com/report</a>\(trailing)<sup>"
			+ "<a href=\"#fn-2\" id=\"ref-2\" class=\"noteref\" epub:type=\"noteref\" role=\"doc-noteref\">2</a></sup>.</p></aside>"))
		#expect(chapter.components(separatedBy: "id=\"ref-2\"").count - 1 == 1)
		#expect(!chapter.contains("ref-2-2"))
		#expect(!chapter.contains("\u{E000}") && !chapter.contains("\u{E001}"))
		expectWellFormedXML(chapter, "autolink adjacent to nested footnote")
	}
}
