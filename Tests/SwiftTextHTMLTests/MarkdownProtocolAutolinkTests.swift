import Testing
import SwiftTextHTML

@Suite("Markdown protocol autolinks")
struct MarkdownProtocolAutolinkTests {

	@Test(arguments: [
		("mailto:foo@bar.baz", "mailto:foo@bar.baz", ""),
		("mailto:a.b-c_d@a.b", "mailto:a.b-c_d@a.b", ""),
		("mailto:a.b-c_d@a.b.", "mailto:a.b-c_d@a.b", "."),
		("mailto:a.b-c_d@a.b/", "mailto:a.b-c_d@a.b", "/"),
		("xmpp:foo@bar.baz", "xmpp:foo@bar.baz", ""),
		("xmpp:foo@bar.baz.", "xmpp:foo@bar.baz", "."),
		("xmpp:foo@bar.baz/txt", "xmpp:foo@bar.baz/txt", ""),
		("xmpp:foo@bar.baz/txt@bin", "xmpp:foo@bar.baz/txt@bin", ""),
		("xmpp:foo@bar.baz/txt@bin.com", "xmpp:foo@bar.baz/txt@bin.com", ""),
		("xmpp:foo@bar.baz/txt/bin", "xmpp:foo@bar.baz/txt", "/bin"),
		("xmpp:foo@bar.baz/txt@bin.com.", "xmpp:foo@bar.baz/txt@bin.com", "."),
		("xmpp:foo@bar.baz/txt-bin", "xmpp:foo@bar.baz/txt", "-bin"),
		("xmpp:foo@bar.baz/txt_bin", "xmpp:foo@bar.baz/txt", "_bin"),
		("xmpp:foo@bar.baz/", "xmpp:foo@bar.baz", "/")
	])
	func protocolLiterals(source: String, link: String, suffix: String) {
		#expect(MarkdownToHTML.convert(source) == "<p><a href=\"\(link)\">\(link)</a>\(suffix)</p>")
	}

	@Test(arguments: [
		"mailto:a.b-c_d@a.b-",
		"mailto:a.b-c_d@a.b_",
		"mailto:foo@localhost",
		"mailto:hello@mail+xyz.example",
		"xmpp:foo@bar.baz-/txt",
		"xmpp:foo@bar.baz_/txt",
		"wordmailto:foo@bar.baz",
		"wordxmpp:foo@bar.baz/txt"
	])
	func invalidProtocolLiterals(source: String) {
		#expect(MarkdownToHTML.convert(source) == "<p>\(source)</p>")
	}

	@Test(arguments: ["mailto:foo@bar.baz", "xmpp:foo@bar.baz/txt@bin.com"])
	func codeProtection(literal: String) {
		#expect(MarkdownToHTML.convert("`\(literal)`") == "<p><code>\(literal)</code></p>")
		#expect(MarkdownToHTML.convert("```text\n\(literal)\n```") ==
			"<pre><code class=\"language-text\">\(literal)</code></pre>")
		#expect(MarkdownToHTML.convert("    \(literal)") == "<pre><code>\(literal)</code></pre>")
	}

	@Test(arguments: ["mailto:foo@bar.baz", "xmpp:foo@bar.baz/txt@bin.com"])
	func existingLinkProtection(literal: String) {
		let source = "[\(literal)](https://other.example)"
		#expect(MarkdownToHTML.convert(source) == "<p><a href=\"https://other.example\">\(literal)</a></p>")
		#expect(MarkdownToHTML.convert("<\(literal)>") == "<p><a href=\"\(literal)\">\(literal)</a></p>")
		let rawAnchor = "<a href=\"https://other.example\">\(literal)</a>"
		#expect(MarkdownToHTML.convert(rawAnchor, options: [.passThroughRawHTML]) == "<p>\(rawAnchor)</p>")
	}
}
