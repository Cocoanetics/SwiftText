import Testing
import Foundation
import SwiftTextHTML
#if canImport(PDFKit)
import PDFKit
#endif
@testable import SwiftTextRender

@Suite("Outline titles")
struct OutlineTitleTests {
	@Test("Unlisted headings are rendered but omitted from the PDF outline")
	func unlistedHeadings() async throws {
		let source = "# Thanks {.prelim .unlisted}\n\n# Main {.unnumbered}\n\n## Hidden {.unlisted}\n\n## Visible {.section}"
		let data = try await HTMLRenderer.renderPDF(html: MarkdownToHTML.convert(source, options: [.headingIDs]))
		#if canImport(PDFKit)
		let document = try #require(PDFDocument(data: data))
		#expect(document.string?.contains("Thanks") == true)
		#expect(document.string?.contains("Hidden") == true)
		#expect(document.string?.contains("{.") == false)
		let outline = try #require(document.outlineRoot)
		#expect(outline.numberOfChildren == 1)
		#expect(outline.child(at: 0)?.label == "Main")
		#expect(outline.child(at: 0)?.numberOfChildren == 1)
		#expect(outline.child(at: 0)?.child(at: 0)?.label == "Visible")
		#endif
	}
	@Test("Outline title of a heading wrapped at a hyphen is the source text")
	func outlineTitleIgnoresWrap() async throws {
		let title = "Wie Sie Ihre Parkinson-Erkrankung bremsen können"
		let html = "<style>h1 { font-size: 24pt; width: 190pt }</style><h1>\(title)</h1><p>Body.</p>"
		let data = try await HTMLRenderer.renderPDF(html: html)
		#if canImport(PDFKit)
		let document = try #require(PDFDocument(data: data))
		let outline = try #require(document.outlineRoot)
		#expect(outline.child(at: 0)?.label == title)
		#endif
	}

	@Test("Outline title keeps a space at a <br> line break")
	func outlineTitleBreak() async throws {
		let data = try await HTMLRenderer.renderPDF(html: "<h1>Chapter 1<br>The Beginning</h1><p>Body.</p>")
		#if canImport(PDFKit)
		let document = try #require(PDFDocument(data: data))
		let outline = try #require(document.outlineRoot)
		#expect(outline.child(at: 0)?.label == "Chapter 1 The Beginning")
		#endif
	}
}
