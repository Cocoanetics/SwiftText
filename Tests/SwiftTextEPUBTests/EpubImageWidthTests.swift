import Testing
@testable import SwiftTextEPUB

/// Issue #328: what an EPUB reader gets to size an image with. These check the
/// chapter XHTML and the stylesheet, not a reader's rendering.
@Suite("EPUB image widths")
struct EpubImageWidthTests {
	private func files(_ attributes: String) -> [EpubFile] {
		MarkdownToEpub.makeFiles("# Chapter\n\n![A](a.png)\(attributes)", metadata: fixedMetadata(), options: EpubOptions())
	}

	private func image(_ attributes: String) throws -> String {
		let chapter = string(file(files(attributes), "OEBPS/text/ch001.xhtml"))
		expectWellFormedXML(chapter, "chapter with \(attributes)")
		let start = try #require(chapter.range(of: "<img "))
		let end = try #require(chapter.range(of: "/>", range: start.lowerBound..<chapter.endIndex))
		return String(chapter[start.lowerBound..<end.upperBound])
	}

	@Test("Percent and pixel widths reach the chapter", arguments: ["25%", "120", "120px"])
	func relativeAndPixelWidths(width: String) throws {
		let tag = try image("{width=\(width)}")
		let css = width == "120" ? "120px" : width
		#expect(tag.contains("style=\"width: \(css)\"") && !tag.contains("width=\""), "\(tag)")
	}

	@Test("An unsized image gets no width")
	func unsized() throws {
		#expect(try !image("").contains("width"))
	}

	@Test("An absolute width is a CSS length, not a width attribute", arguments: ["36pt", "3pc", "1.5in", "3cm", "30mm", "40q"])
	func absoluteWidth(width: String) throws {
		let tag = try image("{width=\(width)}")
		#expect(tag.contains("style=\"width: \(width)\"") && !tag.contains("width=\""), "\(tag)")
	}

	@Test("The default stylesheet caps an image's width without replacing it")
	func stylesheetKeepsAuthoredWidth() {
		let css = string(file(files("{width=25%}"), "OEBPS/styles/stylesheet.css"))
		#expect(css.contains("img { max-width: 100%; height: auto; }"))
		#expect(!css.contains("img { width:"))
		#expect(!css.contains("@media print"))
	}
}
