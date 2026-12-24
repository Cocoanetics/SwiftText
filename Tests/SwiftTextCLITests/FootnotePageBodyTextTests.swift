//  FootnotePageBodyTextTests.swift
//  SwiftTextCLITests
//
//  Text directly in `<body>`, such as the rest of a raw block after its closing
//  tag, under `--footnotes page`. The paginator runs at print time, so these
//  tests print through WebKit and look the text up in the result.

#if os(macOS)
import Foundation
import PDFKit
import Testing
@testable import SwiftTextCLI
import SwiftTextHTML

@Suite("render footnotes page with text directly in the body", .serialized)
@MainActor
struct FootnotePageBodyTextTests {
	private let a4 = CGSize(width: 595.28, height: 841.89)

	private func document(_ markdown: String, pageBreakBefore: HeadingBreakLevel? = nil) async throws -> PDFDocument {
		let html = markdownToHTML(markdown, paper: .a4, landscape: false, passThroughRawHTML: true, pageBreakBefore: pageBreakBefore, footnotes: .page)
		let browser = WebKitBrowser(htmlString: html)
		browser.timeout = 30
		browser.frameSize = a4
		browser.preserveFrameHeight = true
		let data = try await browser.exportPaginatedPDFData(paperSize: a4)
		return try #require(PDFDocument(data: data))
	}

	/// The page a phrase is printed on and its distance from the top of that page.
	/// The document must print it exactly once.
	private func place(of phrase: String, in document: PDFDocument) throws -> (page: Int, top: CGFloat) {
		let found = document.findString(phrase, withOptions: [])
		#expect(found.count == 1, "\"\(phrase)\" is printed \(found.count) times")
		let selection = try #require(found.first)
		let page = try #require(selection.pages.first)
		return (document.index(for: page), a4.height - selection.bounds(for: page).maxY)
	}

	@Test("text directly in the body is printed at its place", .timeLimit(.minutes(1)), arguments: [
		// After a raw block, the document from #321.
		(
			"# Title\n\nOpening paragraph.\n\n<div>A raw block</div>\nBare text after the tag.\n\nClosing paragraph.[^1]\n\n[^1]: A note.",
			["Title", "Opening paragraph.", "A raw block", "Bare text after the tag.", "Closing paragraph.", "A note."]
		),
		// Before the first block.
		(
			"<!-- start --> Bare text in front.\n\nOpening paragraph.[^1]\n\n[^1]: A note.",
			["Bare text in front.", "Opening paragraph.", "A note."]
		),
		// Between two raw blocks.
		(
			"Opening paragraph.[^1]\n\n<div>A raw block</div>\nBare text between.\n<div>Another one</div>\n\nClosing paragraph.\n\n[^1]: A note.",
			["Opening paragraph.", "A raw block", "Bare text between.", "Another one", "Closing paragraph.", "A note."]
		),
		// At the end.
		(
			"Opening paragraph.[^1]\n\n[^1]: A note.\n\n<div>A raw block</div>\nBare text at the end.",
			["Opening paragraph.", "A raw block", "Bare text at the end.", "A note."]
		),
		// Twice, each time at its own place.
		(
			"<div>A raw block</div>\nBare text one.\n\nOpening paragraph.[^1]\n\n<div>Another one</div>\nBare text two.\n\nClosing paragraph.\n\n[^1]: A note.",
			["A raw block", "Bare text one.", "Opening paragraph.", "Another one", "Bare text two.", "Closing paragraph.", "A note."]
		),
		// Inline elements only, but a note's marker has a word joiner in front of it.
		(
			"Opening paragraph.\n\n<div>A raw block</div>\n<b>Bare bold words</b><sup><a href=\"#fn-1\">[1]</a></sup>\n\nClosing paragraph.[^1]\n\n[^1]: A note.",
			["Opening paragraph.", "A raw block", "Bare bold words", "Closing paragraph.", "A note."]
		),
		// A no-break space is text too. Comments and white space are not.
		(
			"Opening paragraph.[^1]\n\n<!-- a comment -->\n\n<div>A raw block</div>\n&nbsp;\n\n<!-- a comment -->\n\nClosing paragraph.\n\n[^1]: A note.",
			["Opening paragraph.", "A raw block", "Closing paragraph.", "A note."]
		)
	])
	func textAtItsPlace(markdown: String, order: [String]) async throws {
		let document = try await document(markdown)
		#expect(document.pageCount == 1)
		let places = try order.map { try place(of: $0, in: document) }
		for (index, (upper, lower)) in zip(places, places.dropFirst()).enumerated() {
			#expect((upper.page, upper.top) < (lower.page, lower.top), "\"\(order[index])\" is not above \"\(order[index + 1])\"")
		}
	}

	@Test("the inline elements in the text stay in its line", .timeLimit(.minutes(1)))
	func inlineElementsStayInTheLine() async throws {
		let document = try await document("""
		Opening paragraph.

		<div>A raw block</div>
		Bare text <b>in bold</b> <i>and italics</i>, <!-- a comment -->then <span style="float: right">an aside</span><a href="https://example.com">a link</a>.

		Closing paragraph.[^1]

		[^1]: A note.
		""")
		#expect(document.pageCount == 1)
		let line = try place(of: "Bare text in bold and italics, then", in: document)
		for phrase in ["a link.", "an aside"] {
			let place = try place(of: phrase, in: document)
			#expect(place.page == line.page)
			#expect(abs(place.top - line.top) < 4, "\"\(phrase)\" is \(place.top - line.top) pt below its line")
		}
		#expect(try place(of: "A raw block", in: document).top < line.top)
		#expect(try place(of: "Closing paragraph.", in: document).top > line.top)
	}

	@Test("text longer than a page continues on the next, with its note at the foot", .timeLimit(.minutes(1)))
	func textLongerThanAPage() async throws {
		// Numbered in one word, which the end of a page cannot divide.
		let sentences = (1...150).map { "Sentence no\($0) stands directly in the body." }
		let document = try await document("""
		# One

		<div>A raw block</div>
		\(sentences.joined(separator: "\n"))<sup><a href="#fn-1">[1]</a></sup>

		# Two

		Closing paragraph.[^1]

		[^1]: A note.
		""", pageBreakBefore: .h1)
		// No page count: it rides on the runner's text metrics.
		let printed = (0..<document.pageCount).map { index in
			(document.page(at: index)?.string ?? "").matches(of: /\bno(\d+)\b/).compactMap { Int($0.1) }
		}
		#expect(try place(of: "A raw block", in: document).page == 0)
		#expect(printed.first?.first == 1)
		#expect(printed.filter { !$0.isEmpty }.count > 1)
		#expect(printed.flatMap { $0 } == Array(1...150))
		// The text refers to the note first, so it stands at the foot of the text's last page.
		let last = try #require(printed.lastIndex { $0.contains(150) })
		let note = try place(of: "A note.", in: document)
		#expect(note.page == last)
		#expect(try place(of: "Closing paragraph.", in: document).page == last + 1)
	}

	@Test("text in front of the first heading does not make it break to a new page", .timeLimit(.minutes(1)))
	func textBeforeTheFirstHeading() async throws {
		let document = try await document("<!-- start --> Bare text in front.\n\n# Title\n\nOpening paragraph.[^1]\n\n[^1]: A note.", pageBreakBefore: .h1)
		#expect(document.pageCount == 1)
		#expect(try place(of: "Bare text in front.", in: document).top < place(of: "Title", in: document).top)
	}
}
#endif
