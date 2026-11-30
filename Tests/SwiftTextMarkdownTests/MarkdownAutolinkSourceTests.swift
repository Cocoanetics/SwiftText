import Markdown
import Testing
@testable import SwiftTextMarkdown

@Suite("Markdown autolink source entities")
struct MarkdownAutolinkSourceTests {

	@Test("named entity suffixes remain outside links", arguments: [
		("&copy;", "©"),
		("&amp;", "&amp;"),
		("&NotEqualTilde;", "\u{2242}\u{338}")
	])
	func namedEntitySuffix(entity: String, rendered: String) {
		let html = SwiftMarkdownHTMLRenderer.convert("https://example.com\(entity)")
		#expect(html == "<p><a href=\"https://example.com\">https://example.com</a>\(rendered)</p>")
	}

	@Test("numeric entities keep their URL characters and literal punctuation is trimmed", arguments: [
		("©", "©", ""),
		("&#169;", "©", ""),
		("&#46;", ".", ""),
		(".", "", "."),
		("&period;", "", "."),
		("&copy;b?x=1&amp;y=2", "©b?x=1&amp;y=2", "")
	])
	func entityAndLiteralDistinction(source: String, linked: String, trailing: String) {
		let html = SwiftMarkdownHTMLRenderer.convert("https://example.com/a\(source)")
		#expect(html == "<p><a href=\"https://example.com/a\(linked)\">https://example.com/a\(linked)</a>\(trailing)</p>")
	}

	@Test("parsed documents use their matching source for entity boundaries")
	func parsedDocumentSource() {
		let source = "First.\r\n\r\nπ https://example.com&copy;"
		let document = Document(parsing: source, options: [.disableSmartOpts])
		let html = SwiftMarkdownHTMLRenderer.convert(document: document, source: source)
		#expect(html == "<p>First.</p>\n<p>π <a href=\"https://example.com\">https://example.com</a>©</p>")
	}

	@Test("footnote references before entity URLs preserve boundaries in body and definitions")
	func footnoteRewrite() {
		let source = "See[^a] https://example.com&copy;\n\n[^a]: See[^b] https://example.com&amp;\n\n[^b]: Deep."
		let html = MarkdownFootnoteRenderer.convert(source)
		#expect(html.contains("</sup> <a href=\"https://example.com\">https://example.com</a>©</p>"))
		#expect(html.contains("</sup> <a href=\"https://example.com\">https://example.com</a>&amp;</div>"))
	}

	@Test(arguments: ["", "&copy;"])
	func adjacentFootnote(suffix: String) {
		let html = MarkdownFootnoteRenderer.convert("See https://example.com/report\(suffix)[^1].\n\n[^1]: Note")
		let trailing = suffix.isEmpty ? "" : "©"
		#expect(html.contains("<p>See <a href=\"https://example.com/report\">https://example.com/report</a>\(trailing)"
			+ "<sup><a href=\"#fn-1\" id=\"ref-1\">[1]</a></sup>.</p>"))
		#expect(!html.contains("ref-1-2"))
		#expect(!html.contains("\u{E000}") && !html.contains("\u{E001}"))
	}

	@Test(arguments: ["[^1]", "&#91;^1]", "[^&#49;]", "&lbrack;^1&rsqb;"])
	func entityEncodedFootnote(reference: String) {
		let html = MarkdownFootnoteRenderer.convert("&NotEqualTilde; π https://example.com/report&copy;\(reference).\n\n[^1]: Note")
		#expect(html.contains("<p>\u{2242}\u{338} π <a href=\"https://example.com/report\">https://example.com/report</a>©"
			+ "<sup><a href=\"#fn-1\" id=\"ref-1\">[1]</a></sup>.</p>"))
		#expect(!html.contains("ref-1-2"))
	}

	@Test func entityEncodedFootnoteID() {
		let html = MarkdownFootnoteRenderer.convert("https://example.com/report[^a&copy;].\n\n[^a©]: Note")
		#expect(html.contains("<p><a href=\"https://example.com/report\">https://example.com/report</a>"
			+ "<sup><a href=\"#fn-1\" id=\"ref-1\">[1]</a></sup>.</p>"))
		#expect(!html.contains("ref-1-2"))
	}

	@Test func orphanReferenceRemainsInURL() {
		let html = MarkdownFootnoteRenderer.convert("https://example.com/report[^orphan]&copy;\n\n[^1]: Unused")
		#expect(html == "<p><a href=\"https://example.com/report[^orphan]\">https://example.com/report[^orphan]</a>©</p>")
	}

	@Test("DocC same-line aside extraction preserves entity boundaries")
	func doccAsideRewrite() {
		let html = SwiftMarkdownHTMLRenderer.convert("> Note: https://example.com&copy;")
		#expect(html.contains("markdown-alert-note"))
		#expect(html.contains("<p><a href=\"https://example.com\">https://example.com</a>©</p>"))
	}
}
