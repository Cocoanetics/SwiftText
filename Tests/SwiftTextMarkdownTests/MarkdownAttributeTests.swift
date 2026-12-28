import Markdown
import Testing
@testable import SwiftTextMarkdown

@Suite("Pandoc Markdown attributes")
struct MarkdownAttributeTests {
	@Test("Trailing image attributes belong to the image inside a heading")
	func attributedHeadingImages() {
		let source = "# ![Logo](logo.png){.logo width=100}"
		#expect(SwiftMarkdownHTMLRenderer.convert(source) == #"<h1><img src="logo.png" alt="Logo" class="logo" style="width: 100px"></h1>"#)
		#expect(SwiftMarkdownHTMLRenderer.convert(source, options: [.headingIDs, .xhtml]) ==
			#"<h1 id="logo"><img src="logo.png" alt="Logo" class="logo" style="width: 100px" /></h1>"#)
		let both = SwiftMarkdownHTMLRenderer.convert(source + " {#chapter .unlisted}", options: [.headingIDs])
		#expect(both == #"<h1 id="chapter" class="unlisted"><img src="logo.png" alt="Logo" class="logo" style="width: 100px"></h1>"#)
	}

	@Test("Heading attributes retain formatting and produce clean, stable anchors")
	func headings() {
		let source = "# Copyright {.prelim .copyright}\n\n# *Thanks* again {#thanks .unlisted .unnumbered}\n\n# Copyright {.other}"
		let html = SwiftMarkdownHTMLRenderer.convert(source, options: [.headingIDs])
		#expect(html.contains(#"<h1 id="copyright" class="prelim copyright">Copyright</h1>"#))
		#expect(html.contains(#"<h1 id="thanks" class="unlisted unnumbered"><em>Thanks</em> again</h1>"#))
		#expect(html.contains(#"<h1 id="copyright-1" class="other">Copyright</h1>"#))
		#expect(SwiftMarkdownHTMLRenderer.convert("# Title {.class}") == #"<h1 class="class">Title</h1>"#)
		#expect(SwiftMarkdownHTMLRenderer.convert("# `{.literal}`", options: [.headingIDs]).contains("<code>{.literal}</code>"))
		#expect(SwiftMarkdownHTMLRenderer.convert("# Title {ordinary text}").contains("{ordinary text}"))
	}

	@Test("Image classes and dimensions work in HTML and XHTML without raw HTML")
	func images() {
		let source = #"![*A mark*](mark.svg){#mark .centre width=35% height="42"} after ![B](b.png){width=10} tail"#
		let html = SwiftMarkdownHTMLRenderer.convert(source)
		#expect(html.contains(#"<img src="mark.svg" alt="A mark" id="mark" class="centre" style="width: 35%" height="42"> after"#))
		#expect(html.contains(#"<img src="b.png" alt="B" style="width: 10px"> tail"#))
		let xhtml = SwiftMarkdownHTMLRenderer.convert(source, options: [.xhtml])
		#expect(xhtml.contains(#"height="42" /> after"#))
		#expect(!html.contains("{width"))
		#expect(SwiftMarkdownHTMLRenderer.convert("![A](a) {width=10}").contains(" {width=10}"))
	}

	@Test("Fenced divs nest and keep Markdown blocks, including without blank lines")
	func fencedDivs() {
		let source = "::: {.book .centre}\nA **centred** line\n\n::: inner\n## Heading {.unnumbered}\n\n- Item\n:::\n:::\n\nAfter."
		let html = SwiftMarkdownHTMLRenderer.convert(source, options: [.xhtml])
		#expect(html == """
		<div class="book centre">
		<p>A <strong>centred</strong> line</p>
		<div class="inner">
		<h2 class="unnumbered">Heading</h2>
		<ul><li>Item</li></ul>
		</div>
		</div>
		<p>After.</p>
		""")
	}

	@Test("Code, raw HTML and unmatched fences remain literal")
	func literalSyntax() {
		let source = "```markdown\n# Title {.class}\n::: centre\n![A](a){width=35%}\n:::\n```\n\n`::: centre`\n\n::: {.unclosed}\nBody.\n\n<div>raw</div>"
		let html = SwiftMarkdownHTMLRenderer.convert(source)
		#expect(html.contains("# Title {.class}\n::: centre\n![A](a){width=35%}\n:::"))
		#expect(html.contains("<code>::: centre</code>"))
		#expect(html.contains("::: {.unclosed}"))
		#expect(html.contains("&lt;div&gt;raw&lt;/div&gt;"))
		#expect(SwiftMarkdownHTMLRenderer.convert("::: {.unclosed}\nBody.") == "<p>::: {.unclosed}\nBody.</p>")
	}

	@Test("Hard line breaks inside a fenced div survive")
	func fencedLineBreaks() {
		let html = SwiftMarkdownHTMLRenderer.convert("::: centre\nFirst  \nSecond\n:::")
		#expect(html.contains("First<br>Second"))
	}

	@Test("Attribute values are escaped, unknown keys cannot inject HTML")
	func escaping() throws {
		let attributes = try #require(MarkdownAttributes.parse(#"{#id .centre width='35%"<&' onclick='alert(1)'}"#))
		#expect(attributes.html == #" id="id" class="centre" width="35%&quot;&lt;&amp;""#)
		#expect(MarkdownAttributes.parse("{.}") == nil)
		#expect(MarkdownAttributes.parse("{width=}") == nil)
		#expect(MarkdownAttributes.parse("{width='broken}") == nil)
	}

	@Test("Editable formats consume attributes and preserve a standalone image")
	func strippedAST() throws {
		let source = "# A **title** {.prelim}\n\n::: centre\nBody.\n:::\n\n![A](a.svg){.centre width=35%}"
		let document = MarkdownAttributes.prepare(Document(parsing: source), strippingAttributes: true)
		let heading = try #require(document.child(at: 0) as? Heading)
		#expect(swiftMarkdownPlainText(of: heading) == "A title")
		let imageParagraph = try #require(document.child(at: document.childCount - 1) as? Paragraph)
		#expect(imageParagraph.childCount == 1)
		#expect(imageParagraph.child(at: 0) is Image)
	}
}
