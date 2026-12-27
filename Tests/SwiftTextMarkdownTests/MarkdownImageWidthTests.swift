import Testing
import SwiftTextMarkdown

/// Issue #328: HTML's `width` attribute knows only pixels and percent, so an
/// absolute CSS unit in it is read as pixels.
@Suite("Markdown image widths")
struct MarkdownImageWidthTests {
	private func image(_ attributes: String, xhtml: Bool) -> String {
		SwiftMarkdownHTMLRenderer.convert("![A](a.png)\(attributes)", options: xhtml ? [.xhtml] : [])
	}

	@Test("Percent and pixel widths keep a form HTML reads correctly", arguments: ["25%", "120", "120px"], [false, true])
	func relativeAndPixelWidths(width: String, xhtml: Bool) {
		let html = image("{width=\(width)}", xhtml: xhtml)
		let css = width == "120" ? "120px" : width
		#expect(html.contains("width=\"\(width)\"") || html.contains("width: \(css)"), "\(html)")
	}

	@Test("An unsized image gets no width", arguments: [false, true])
	func unsized(xhtml: Bool) {
		#expect(!image("", xhtml: xhtml).contains("width"))
	}

	@Test("An absolute width is a CSS length, not a width attribute", arguments: ["3cm"], [false, true])
	func absoluteWidth(width: String, xhtml: Bool) {
		let html = image("{width=\(width)}", xhtml: xhtml)
		withKnownIssue("#328: the unit is written into the width attribute") {
			#expect(html.contains("width: \(width)") && !html.contains("width=\""), "\(html)")
		}
	}
}
