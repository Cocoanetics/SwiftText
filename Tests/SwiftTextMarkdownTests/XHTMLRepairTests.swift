import Testing
@testable import SwiftTextMarkdown

@Suite("XHTMLRepair")
struct XHTMLRepairTests {

	@Test func wellFormedMarkupIsUnchanged() {
		let html = #"<p class="a">x &amp; y &lt; z <br /><img src="a.png" alt="&quot;A&quot;" /></p>"#
		#expect(XHTMLRepair.repair(html) == html)
	}

	@Test func voidElementsAndAttributes() {
		#expect(XHTMLRepair.repair("a<br>b<hr/>") == "a<br />b<hr />")
		#expect(XHTMLRepair.repair("<input type=checkbox checked disabled>") == #"<input type="checkbox" checked="checked" disabled="disabled" />"#)
		#expect(XHTMLRepair.repair("<a href='x?a=1&b=2' href=y>l</a>") == #"<a href="x?a=1&amp;b=2">l</a>"#)
		#expect(XHTMLRepair.repair("<P CLASS=x>t</P>") == #"<p CLASS="x">t</p>"#)
	}

	@Test func unbalancedTags() {
		#expect(XHTMLRepair.repair("<div><span>a</div>b</span>") == "<div><span>a</span></div>b")
		#expect(XHTMLRepair.repair("<em>open") == "<em>open</em>")
		#expect(XHTMLRepair.repair("<ul><li>a<li>b</ul>") == "<ul><li>a</li><li>b</li></ul>")
		#expect(XHTMLRepair.repair("</br>x") == "x")
	}

	@Test func characterReferences() {
		#expect(XHTMLRepair.repair("&nbsp;&eacute;&yuml;&mdash;&Omega;&sigmaf;&apos;") == "&#160;&#233;&#255;&#8212;&#937;&#962;&apos;")
		#expect(XHTMLRepair.repair("&#x41;&#65;&#0;&unknown; a & b &copy") == "&#65;&#65;&amp;#0;&amp;unknown; a &amp; b &amp;copy")
	}

	@Test func textMarkupAndComments() {
		#expect(XHTMLRepair.repair("a < b > c") == "a &lt; b &gt; c")
		#expect(XHTMLRepair.repair("<!DOCTYPE html><?php x ?>t") == "t")
		#expect(XHTMLRepair.repair("<!-- a -- b --->") == "<!-- a - - b - -->")
		#expect(XHTMLRepair.repair("<script>if (a < b && c) {}</script>") == "<script>if (a &lt; b &amp;&amp; c) {}</script>")
		#expect(XHTMLRepair.repair("<a href=\"x") == "&lt;a href=\"x")
	}

	@Test func renderedWithXHTMLAndPassThrough() {
		let html = SwiftMarkdownHTMLRenderer.convert("<p class=\"law-label\">The Law</p>\n\nText<br>more", options: [.xhtml, .passThroughRawHTML])
		#expect(html == "<p class=\"law-label\">The Law</p>\n<p>Text<br />more</p>")
		// Without .xhtml, pass-through stays verbatim.
		#expect(SwiftMarkdownHTMLRenderer.convert("Text<br>more", options: .passThroughRawHTML) == "<p>Text<br>more</p>")
	}
}
