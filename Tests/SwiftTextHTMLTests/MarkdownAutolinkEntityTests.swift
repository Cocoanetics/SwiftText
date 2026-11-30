import Testing
@testable import SwiftTextHTML

@Suite("Markdown autolink source entities")
struct MarkdownAutolinkEntityTests {
	@Test(arguments: [
		("&copy;", "©"),
		("&amp;", "&amp;"),
		("&NotEqualTilde;", "≂̸"),
		("&copy;&amp;!", "©&amp;!"),
		("&copy;).", "©).")
	])
	func namedSuffixStaysOutsideLink(entity: String, rendered: String) {
		let html = MarkdownToHTML.convert("https://example.com" + entity)
		#expect(html == "<p><a href=\"https://example.com\">https://example.com</a>\(rendered)</p>")
	}

	@Test func interiorEntitiesDecodeInLinks() {
		let html = MarkdownToHTML.convert("https://example.com/&copy;?a=1&amp;b=2")
		#expect(html == #"<p><a href="https://example.com/©?a=1&amp;b=2">https://example.com/©?a=1&amp;b=2</a></p>"#)
	}

	@Test(arguments: ["©", "&#169;", "&#xA9;"])
	func literalAndNumericCharactersStayInLinks(source: String) {
		let html = MarkdownToHTML.convert("https://example.com/" + source)
		#expect(html == #"<p><a href="https://example.com/©">https://example.com/©</a></p>"#)
	}

	@Test func escapedEntitiesRemainLiteral() {
		let html = MarkdownToHTML.convert(#"https://example.com\&copy; and \&copy; &copy;"#)
		#expect(html == #"<p><a href="https://example.com">https://example.com</a>&amp;copy; and &amp;copy; ©</p>"#)
	}

	@Test func unicodeAndEscapesBeforeURLPreserveSourceOffsets() {
		let html = MarkdownToHTML.convert(#"Café \* e&#769;: https://example.com&copy;"#)
		#expect(html == "<p>Café * e\u{301}: <a href=\"https://example.com\">https://example.com</a>©</p>")
	}

	@Test func protectedContextsKeepTheirEntityPolicy() {
		#expect(MarkdownToHTML.convert("`https://example.com&copy;`") == "<p><code>https://example.com&amp;copy;</code></p>")
		#expect(MarkdownToHTML.convert("[https://example.com&copy;](https://other.example)") ==
			#"<p><a href="https://other.example">https://example.com©</a></p>"#)
		#expect(MarkdownToHTML.convert("![https://example.com&copy;](image.png)") ==
			#"<p><img src="image.png" alt="https://example.com©"></p>"#)
	}

	@Test func footnoteBodyAndDefinitionPreserveEntityBoundaries() {
		let html = MarkdownToHTML.convert("Text[^1] https://example.com&copy;.\n\n[^1]: https://example.com&copy;")
		#expect(html.contains(#"<a href="https://example.com">https://example.com</a>©."#))
		#expect(html.contains(#"<strong>[1]:</strong> <a href="https://example.com">https://example.com</a>©</div>"#))
	}

	@Test func entityURLBeforeFootnoteReference() {
		let html = MarkdownToHTML.convert("https://example.com&copy; [^1]\n\n[^1]: note")
		#expect(html.contains(#"<a href="https://example.com">https://example.com</a>© <sup>"#))
	}

	@Test func doccAsidePreservesEntityBoundary() {
		let html = MarkdownToHTML.convert("> Note: https://example.com&copy;")
		#expect(html.contains(#"<p><a href="https://example.com">https://example.com</a>©</p>"#))
	}

	@Test func numericPunctuationStaysInsideLink() {
		let html = MarkdownToHTML.convert("https://example.com/&#46;")
		#expect(html == #"<p><a href="https://example.com/.">https://example.com/.</a></p>"#)
	}

	@Test func unicodeLineSeparatorsDoNotChangeSourceLineNumbers() {
		let html = MarkdownToHTML.convert("first\u{2028}line\n\nhttps://example.com&copy;")
		#expect(html.contains(#"<p><a href="https://example.com">https://example.com</a>©</p>"#))
	}

	@Test func rawAnchorsKeepDecodedEntitiesInsideTheirExistingLink() {
		let source = #"<a href="https://other.example">*https://example.com&copy;*</a> https://example.com&copy;"#
		let html = MarkdownToHTML.convert(source, options: [.passThroughRawHTML])
		#expect(html == #"<p><a href="https://other.example"><em>https://example.com©</em></a> <a href="https://example.com">https://example.com</a>©</p>"#)
	}

	@Test func headingSlugStillUsesDecodedPlainText() {
		let html = MarkdownToHTML.convert("# https://example.com&copy;", options: [.headingIDs])
		#expect(html == #"<h1 id="httpsexamplecom"><a href="https://example.com">https://example.com</a>©</h1>"#)
	}
}
