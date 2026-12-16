import Testing
@testable import SwiftTextPages

@Suite("Pages Markdown attributes")
struct PagesAttributeTests {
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
