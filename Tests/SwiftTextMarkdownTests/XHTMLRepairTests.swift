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
		#expect(XHTMLRepair.repair("<P CLASS=x>t</P>") == #"<p class="x">t</p>"#)
		#expect(XHTMLRepair.repair(#"<Img Src="c.png" Alt="C">"#) == #"<img src="c.png" alt="C" />"#)
		// SVG and MathML names are case-sensitive and keep their case.
		#expect(XHTMLRepair.repair(#"<SVG viewBox="0 0 1 1"><linearGradient gradientUnits=a /></SVG>"#)
			== #"<svg viewBox="0 0 1 1"><linearGradient gradientUnits="a" /></svg>"#)
	}

	@Test func unbalancedTags() {
		#expect(XHTMLRepair.repair("<div><span>a</div>b</span>") == "<div><span>a</span></div>b")
		#expect(XHTMLRepair.repair("<em>open") == "<em>open</em>")
		#expect(XHTMLRepair.repair("<ul><li>a<li>b</ul>") == "<ul><li>a</li><li>b</li></ul>")
		#expect(XHTMLRepair.repair("<ul><li><p>one<li><p>two</ul>") == "<ul><li><p>one</p></li><li><p>two</p></li></ul>")
		// A nested list's item doesn't close the outer one.
		#expect(XHTMLRepair.repair("<ul><li>a<ul><li>b<li>c</ul></ul>") == "<ul><li>a<ul><li>b</li><li>c</li></ul></li></ul>")
		#expect(XHTMLRepair.repair("<p>a<div>b</div>") == "<p>a</p><div>b</div>")
		#expect(XHTMLRepair.repair("<table><tr><td>a<td>b<tr><td>c</table>")
			== "<table><tr><td>a</td><td>b</td></tr><tr><td>c</td></tr></table>")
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
