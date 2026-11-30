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

	@Test("DocC same-line aside extraction preserves entity boundaries")
	func doccAsideRewrite() {
		let html = SwiftMarkdownHTMLRenderer.convert("> Note: https://example.com&copy;")
		#expect(html.contains("markdown-alert-note"))
		#expect(html.contains("<p><a href=\"https://example.com\">https://example.com</a>©</p>"))
	}
}
