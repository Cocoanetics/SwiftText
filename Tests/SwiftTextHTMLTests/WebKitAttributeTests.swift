#if os(macOS) || os(iOS)
import Testing
@testable import SwiftTextHTML

@Suite("WebKit Markdown attributes", .serialized)
@MainActor
struct WebKitAttributeTests {
	@Test("Unlisted headings are omitted from the PDF outline", .timeLimit(.minutes(1)))
	func unlistedOutline() async throws {
		let source = "# Thanks {.prelim .unlisted}\n\n# Main {.unnumbered}\n\n## Hidden {.unlisted}\n\n## Visible {.section}"
		let browser = WebKitBrowser(htmlString: MarkdownToHTML.document(source, options: [.headingIDs]))
		browser.timeout = 30
		let headings = try await browser.outlineHeadings()
		#expect(headings.map(\.title) == ["Main", "Visible"])
		#expect(headings.map(\.level) == [1, 2])
	}
}
#endif
