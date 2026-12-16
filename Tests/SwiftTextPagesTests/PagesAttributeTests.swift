import Testing
@testable import SwiftTextPages

@Suite("Pages Markdown attributes")
struct PagesAttributeTests {
	@Test("Fenced divs inside list items preserve their text and formatting", arguments: ["-", "1."])
	func fencedDivInList(marker: String) throws {
		let indent = String(repeating: " ", count: marker.count + 1)
		let source = "\(marker) ::: outer\n\(indent)::: inner\n\(indent)A **body**\n\(indent):::\n\(indent):::"
		let paragraphs = MarkdownToPages.paragraphs(source)
		try #require(paragraphs.count == 1)
		#expect(paragraphs[0].text == "A body")
		#expect(paragraphs[0].listStyle == (marker == "-" ? PagesStyleID.bulletList : PagesStyleID.numberedList))
		#expect(paragraphs[0].runs.contains { $0.style.bold })
	}

	@Test("Attributes and fenced divs are consumed while text, formatting and images survive")
	func attributes() {
		let source = "# A **title** {.prelim}\n\n::: {.book .centre}\nA **centred** line\n:::\n\n![A mark](mark.svg){.centre width=35%}"
		let paragraphs = MarkdownToPages.paragraphs(source)
		#expect(paragraphs.map(\.text) == ["A title", "A centred line", "\u{FFFC}"])
		#expect(paragraphs.first?.paragraphStyle == PagesStyleID.heading(level: 1))
		#expect(paragraphs.last?.image?.source == "mark.svg")
		#expect(paragraphs[1].runs.contains { $0.style.bold })
	}
}
