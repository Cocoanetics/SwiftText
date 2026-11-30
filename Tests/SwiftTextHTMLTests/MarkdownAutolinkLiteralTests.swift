import Testing
@testable import SwiftTextHTML

@Suite("Markdown autolink literals")
struct MarkdownAutolinkLiteralTests {

	@Test(arguments: [
		("https://example.com/path", "https://example.com/path"),
		("http://example.com/path", "http://example.com/path"),
		("HTTPS://example.com/path", "HTTPS://example.com/path"),
		("www.example.com/path", "http://www.example.com/path"),
		("jane.doe+tag@example.com", "mailto:jane.doe+tag@example.com"),
		("a.b-c_d@a.b", "mailto:a.b-c_d@a.b"),
		("foo@bar_baz.example", "mailto:foo@bar_baz.example"),
		("https://a_b.example.com", "https://a_b.example.com")
	])
	func literalKinds(source: String, href: String) {
		let html = MarkdownToHTML.convert(source)
		#expect(html == "<p><a href=\"\(href)\">\(source)</a></p>")
	}

	@Test(arguments: [".", ",", "?", "!", ":", "*", "_", "~", "?!.,:"])
	func trailingPunctuation(suffix: String) {
		let url = "https://example.com/path"
		let html = MarkdownToHTML.convert(url + suffix)
		#expect(html == "<p><a href=\"\(url)\">\(url)</a>\(suffix)</p>")
	}

	@Test(arguments: [
		("(https://example.com/path)", "(<a href=\"https://example.com/path\">https://example.com/path</a>)"),
		("https://example.com/Foo_(bar)", "<a href=\"https://example.com/Foo_(bar)\">https://example.com/Foo_(bar)</a>"),
		("https://example.com/Foo_(bar)).", "<a href=\"https://example.com/Foo_(bar)\">https://example.com/Foo_(bar)</a>)."),
		("(www.example.com)", "(<a href=\"http://www.example.com\">www.example.com</a>)")
	])
	func trailingParentheses(source: String, expected: String) {
		#expect(MarkdownToHTML.convert(source) == "<p>\(expected)</p>")
	}

	@Test func trailingEntity() {
		// An unknown entity survives parsing, allowing the renderer to apply
		// GFM's entity-looking suffix rule after swift-markdown decodes known ones.
		let html = MarkdownToHTML.convert("https://example.com/path&hl;")
		#expect(html == #"<p><a href="https://example.com/path">https://example.com/path</a>&amp;hl;</p>"#)
	}

	@Test(arguments: [
		("*https://example.com*", #"<em><a href="https://example.com">https://example.com</a></em>"#),
		("_www.example.com_", #"<em><a href="http://www.example.com">www.example.com</a></em>"#),
		("~~https://example.com~~", #"<del><a href="https://example.com">https://example.com</a></del>"#),
		("Visit https://example.com", #"Visit <a href="https://example.com">https://example.com</a>"#)
	])
	func allowedStarts(source: String, expected: String) {
		#expect(MarkdownToHTML.convert(source) == "<p>\(expected)</p>")
	}

	@Test(arguments: [
		"foohttps://example.com",
		"xwww.example.com",
		"https://localhost",
		"https://example_com.org",
		"https://example.c_om",
		"www.x_y.z_w",
		"jane@localhost",
		"jane@example.com-",
		"jane@example.com_"
	])
	func invalidLiterals(source: String) {
		let html = MarkdownToHTML.convert(source)
		#expect(!html.contains("<a href="))
		#expect(html.contains(source))
	}

	@Test func trailingEmailPeriod() {
		let html = MarkdownToHTML.convert("Contact jane@example.com.")
		#expect(html == #"<p>Contact <a href="mailto:jane@example.com">jane@example.com</a>.</p>"#)
	}

	@Test(arguments: [
		("`https://example.com`", "<p><code>https://example.com</code></p>"),
		("```text\nhttps://example.com\n```", #"<pre><code class="language-text">https://example.com</code></pre>"#),
		("    https://example.com", "<pre><code>https://example.com</code></pre>"),
		("[https://example.com](https://other.example)", #"<p><a href="https://other.example">https://example.com</a></p>"#),
		("[*https://example.com*](https://other.example)", #"<p><a href="https://other.example"><em>https://example.com</em></a></p>"#),
		("<https://example.com>", #"<p><a href="https://example.com">https://example.com</a></p>"#),
		("![https://example.com](image.png)", #"<p><img src="image.png" alt="https://example.com"></p>"#)
	])
	func protectedContexts(source: String, expected: String) {
		#expect(MarkdownToHTML.convert(source) == expected)
	}

	@Test(arguments: [
		#"<a href="https://other.example">https://example.com</a>"#,
		#"<A HREF="https://other.example">https://example.com</A>"#,
		#"<a href="https://other.example"><em>https://example.com</em></a>"#
	])
	func rawHTMLAnchors(source: String) {
		let html = MarkdownToHTML.convert(source, options: [.passThroughRawHTML])
		#expect(html == "<p>\(source)</p>")
	}

	@Test func rawAnchorContainsMarkdownEmphasis() {
		let source = #"<a href="https://other.example">*https://example.com*</a> https://example.com/after"#
		let html = MarkdownToHTML.convert(source, options: [.passThroughRawHTML])
		#expect(html == #"<p><a href="https://other.example"><em>https://example.com</em></a> <a href="https://example.com/after">https://example.com/after</a></p>"#)
	}

	@Test func rawAnchorClosingInsideEmphasis() {
		let source = #"<a href="https://other.example">*inside </a> https://example.com/outside* https://example.com/after"#
		let html = MarkdownToHTML.convert(source, options: [.passThroughRawHTML])
		#expect(html == #"<p><a href="https://other.example"><em>inside </a> <a href="https://example.com/outside">https://example.com/outside</a></em> <a href="https://example.com/after">https://example.com/after</a></p>"#)
	}

	@Test func rawAnchorStateEndsAtParagraph() {
		let source = "<a href=\"https://other.example\">https://example.com\n\nhttps://example.com/after"
		let html = MarkdownToHTML.convert(source, options: [.passThroughRawHTML])
		#expect(html.contains(#"<a href="https://other.example">https://example.com</p>"#))
		#expect(html.contains(#"<p><a href="https://example.com/after">https://example.com/after</a></p>"#))
	}

	@Test func headingSlugUsesPlainText() {
		let html = MarkdownToHTML.convert("# See https://example.com/path", options: [.headingIDs])
		#expect(html == #"<h1 id="see-httpsexamplecompath">See <a href="https://example.com/path">https://example.com/path</a></h1>"#)
	}

	@Test(arguments: [
		("| URL |\n| --- |\n| https://example.com |", #"<td><a href="https://example.com">https://example.com</a></td>"#),
		("- https://example.com", #"<li><a href="https://example.com">https://example.com</a></li>"#),
		("> https://example.com", #"<p><a href="https://example.com">https://example.com</a></p>"#)
	])
	func blockContainers(source: String, expected: String) {
		#expect(MarkdownToHTML.convert(source).contains(expected))
	}

	@Test func footnoteDefinition() {
		let html = MarkdownToHTML.convert("Text[^1].\n\n[^1]: See https://example.com/note.")
		#expect(html.contains(#"<a href="https://example.com/note">https://example.com/note</a>."#))
		#expect(html.contains(#"id="fn-1""#))
	}

	@Test func citationsAndReferenceItems() {
		let source = "[1] see https://example.com/body.\n\n- [1] Source https://example.com/reference"
		let html = MarkdownToHTML.convert(source, options: [.linkCitations])
		#expect(html.contains(##"<a href="#citation-1">[1]</a> see <a href="https://example.com/body">https://example.com/body</a>."##))
		#expect(html.contains(#"<li id="citation-1">[1] Source <a href="https://example.com/reference">https://example.com/reference</a></li>"#))
	}

	@Test func attributeAndTextEscaping() {
		let html = MarkdownToHTML.convert(#"https://example.com/?a=1&b="2""#)
		#expect(html == #"<p><a href="https://example.com/?a=1&amp;b=&quot;2&quot;">https://example.com/?a=1&amp;b="2"</a></p>"#)
	}

	@Test func adjacentTextNodesStayTogether() {
		let html = MarkdownToHTML.convert("https://example.com/path[1]!")
		#expect(html == #"<p><a href="https://example.com/path[1]">https://example.com/path[1]</a>!</p>"#)
	}
}
