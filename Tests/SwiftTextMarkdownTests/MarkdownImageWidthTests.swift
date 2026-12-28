import Testing
import SwiftTextMarkdown

/// Issue #328: HTML's `width` attribute knows only pixels and percent, so an
/// absolute CSS unit in it would be read as pixels. Widths are inline styles.
@Suite("Markdown image widths")
struct MarkdownImageWidthTests {
	private func image(_ attributes: String, xhtml: Bool) -> String {
		SwiftMarkdownHTMLRenderer.convert("![A](a.png)\(attributes)", options: xhtml ? [.xhtml] : [])
	}

	@Test("Percent and pixel widths are CSS lengths", arguments: ["25%", "120", "120px"], [false, true])
	func relativeAndPixelWidths(width: String, xhtml: Bool) {
		let html = image("{width=\(width)}", xhtml: xhtml)
		let css = width == "120" ? "120px" : width
		#expect(html.contains("style=\"width: \(css)\"") && !html.contains("width=\""), "\(html)")
	}

	@Test("An unsized image gets no width", arguments: [false, true])
	func unsized(xhtml: Bool) {
		#expect(!image("", xhtml: xhtml).contains("width"))
	}

	@Test("An absolute width is a CSS length, not a width attribute", arguments: ["36pt", "3pc", "1.5in", "3cm", "30mm", "40q"], [false, true])
	func absoluteWidth(width: String, xhtml: Bool) {
		let html = image("{width=\(width)}", xhtml: xhtml)
		#expect(html.contains("style=\"width: \(width)\"") && !html.contains("width=\""), "\(html)")
	}

	@Test("Only a plain length becomes a style", arguments: [
		"0", "-3cm", "3furlongs", "auto", "3cm;color:red", "3.", "1.2.3cm", "nan", "inf", "1e309px",
		String(repeating: "9", count: 310), String(repeating: "9", count: 307) + "in"
	])
	func otherValues(width: String) {
		let html = image("{width=\"\(width)\"}", xhtml: false)
		#expect(!html.contains("width") && !html.contains("style="), "\(html)")
		#expect(MarkdownLength(imageDimension: width) == nil)
	}

	@Test("Image CSS and shared lengths accept the same positive dimensions", arguments: ["+3CM", ".5in", " 120 ", "25%"])
	func sharedLengths(width: String) {
		#expect(MarkdownLength(imageDimension: width) != nil)
		#expect(image("{width='\(width)'}", xhtml: false).contains("style="))
	}

	@Test("Width emission preserves escaping and raw HTML policy", arguments: [false, true], [false, true])
	func rawHTMLPolicy(raw: Bool, xhtml: Bool) {
		var options: SwiftMarkdownHTMLRenderer.Options = xhtml ? [.xhtml] : []
		if raw { options.insert(.passThroughRawHTML) }
		let html = SwiftMarkdownHTMLRenderer.convert(#"![A](a.png){id='a"<&' class='c"<&' height='42"<&' width=3cm onclick='alert(1)'} <b>raw</b>"#, options: options)
		#expect(html.contains(#"id="a&quot;&lt;&amp;" class="c&quot;&lt;&amp;" style="width: 3cm" height="42&quot;&lt;&amp;""#))
		#expect(!html.contains("onclick"))
		#expect(html.contains(raw ? "<b>raw</b>" : "&lt;b&gt;raw&lt;/b&gt;"))
	}

	@Test("The unit's case does not matter")
	func unitCase() {
		#expect(image("{width=3CM}", xhtml: false).contains("style=\"width: 3cm\""))
	}

	@Test("A fenced div keeps its attributes as written")
	func fencedDiv() {
		let html = SwiftMarkdownHTMLRenderer.convert("::: {.box width=50%}\nText\n:::")
		#expect(html.contains("<div class=\"box\" width=\"50%\">"), "\(html)")
	}
}
