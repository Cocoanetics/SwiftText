import SwiftTextDOCX
import Testing

@Suite("DOCX Markdown attributes")
struct DocxAttributeTests {
	@Test("Attributes and fenced divs are consumed while text, formatting and images survive")
	func attributes() throws {
		let source = "# A **title** {.prelim}\n\n::: {.book .centre}\nA **centred** line\n:::\n\n![A mark](mark.svg){.centre width=35%}"
		let blocks = MarkdownToDocx.parseBlocks(source)
		try #require(blocks.count == 3)
		guard case .heading(let level, let title) = blocks[0],
		      case .paragraph(let runs) = blocks[1],
		      case .image(let source, let alt) = blocks[2] else {
			Issue.record("Expected heading, paragraph and standalone image")
			return
		}
		#expect(level == 1)
		#expect(title.map(\.text).joined() == "A title")
		#expect(runs.map(\.text).joined() == "A centred line")
		#expect(runs.contains { $0.bold && $0.text == "centred" })
		#expect(source == "mark.svg")
		#expect(alt == "A mark")
	}
}
