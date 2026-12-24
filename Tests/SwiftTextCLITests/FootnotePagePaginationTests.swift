//  FootnotePagePaginationTests.swift
//  SwiftTextCLITests
//
//  `--footnotes page` paginates at print time in a `beforeprint` script, so
//  these tests print through WebKit and read the result back page by page.

#if os(macOS)
import Foundation
import PDFKit
import Testing
@testable import SwiftTextCLI
import SwiftTextHTML

@Suite("render footnotes page pagination", .serialized)
@MainActor
struct FootnotePagePaginationTests {
	private let a4 = CGSize(width: 595.28, height: 841.89)

	/// The repro from #177: seven long list items, each ending in a reference to
	/// a long note, then a short second chapter.
	private var overflowMarkdown: String {
		let body = String(repeating: "Lorem ipsum dolor sit amet, consetetur sadipscing elitr, sed diam nonumy eirmod tempor invidunt ut labore et dolore magna aliquyam erat, sed diam voluptua. ", count: 2)
		let study = "Mustermann A et al. Eine lange Studie mit einem langen Titel, randomisiert und kontrolliert, "
			+ "in einer Fachzeitschrift mit langem Namen 2024, Übersicht über alle Ergebnisse (Quellenverzeichnis Nr. 1.) "
			+ "Beispiel B et al. Noch eine Studie zum selben Thema, Folgearbeit 2025 (Quellenverzeichnis Nr. 2.) "
		let note = String(repeating: study, count: 2)
		var lines = ["# Kapitel 1", ""]
		lines += (1...7).map { "\($0). **Punkt \($0).** \(body)[^n\($0)]" }
		lines.append("")
		for index in 1...7 { lines += ["[^n\(index)]: \(note)", ""] }
		lines += ["# Kapitel 2", "", "Satz.[^z]", "", "[^z]: Kurze Note."]
		return lines.joined(separator: "\n")
	}

	private func document(_ markdown: String) async throws -> PDFDocument {
		let html = markdownToHTML(markdown, paper: .a4, landscape: false, passThroughRawHTML: true, pageBreakBefore: .h1, footnotes: .page)
		let browser = WebKitBrowser(htmlString: html)
		browser.timeout = 30
		browser.frameSize = a4
		browser.preserveFrameHeight = true
		let data = try await browser.exportPaginatedPDFData(paperSize: a4)
		return try #require(PDFDocument(data: data))
	}

	private func pages(_ markdown: String) async throws -> [String] {
		let document = try await self.document(markdown)
		// Line breaks become single spaces so phrases match across lines.
		return (0..<document.pageCount).map { index in
			(document.page(at: index)?.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
		}
	}

	private func labels(_ text: String, pattern: String) throws -> Set<String> {
		let regex = try NSRegularExpression(pattern: pattern)
		let range = NSRange(text.startIndex..., in: text)
		return Set(regex.matches(in: text, range: range).compactMap { match in
			Range(match.range(at: 1), in: text).map { String(text[$0]) }
		})
	}

	@Test("long notes shorten the page instead of leaving the heading alone", .timeLimit(.minutes(1)))
	func longNotesShortenThePage() async throws {
		let pages = try await pages(overflowMarkdown)
		// No page count: it rides on the runner's text metrics (3 pages locally, more
		// on the CI image). The checks below hold the layout regardless.
		try #require(pages.count >= 2)
		#expect(pages[0].contains("Kapitel 1"))
		#expect(pages[0].contains("Punkt 1."))
		for (index, page) in pages.enumerated() {
			// Every reference on a page has its note at the foot of that page.
			let references = try labels(page, pattern: #"\[(\d+)\](?!:)"#)
			let notes = try labels(page, pattern: #"\[(\d+)\]:"#)
			#expect(references.isSubset(of: notes), "page \(index + 1): references \(references.sorted()) but notes \(notes.sorted())")
		}
		let last = try #require(pages.last)
		#expect(last.contains("Kapitel 2"))
		#expect(last.contains("Kurze Note."))
		// Splitting list items across pages loses and repeats no text.
		let all = pages.joined(separator: " ")
		for index in 1...7 { #expect(all.components(separatedBy: "Punkt \(index).").count == 2) }
		#expect(all.components(separatedBy: "Quellenverzeichnis Nr. 1.").count - 1 == 14)
	}

	/// A table that starts low on a page is split between its rows instead of
	/// moving whole to the next page and leaving this one half empty.
	@Test("a table that does not fit is split between its rows", .timeLimit(.minutes(1)))
	func tableSplitsBetweenRows() async throws {
		let paragraph = "Dies ist ein Absatz mit genügend Text, damit die Seite sich füllt und die Tabelle weit unten beginnt. "
		var lines = ["# Tabelle", ""]
		for index in 1...6 { lines += [String(repeating: paragraph, count: 2) + "[^p\(index)]", ""] }
		lines += ["| | Beschreibung | Stunden |", "|---|---|---:|"]
		for row in 1...8 {
			let marker = String(format: "row-%02d", row)
			let note = row == 7 ? "[^t]" : ""
			let text = "Lehrveranstaltungen mit besonderem Praxisbezug, gehalten von externen Fachleuten, "
				+ "die Expertise aus ihrer praktischen Berufserfahrung einbringen"
			lines.append("| \(marker) | \(text)\(note) | \(row * 7),00 |")
		}
		lines += ["", "Nach der Tabelle.", ""]
		for index in 1...6 { lines += ["[^p\(index)]: Fußnote zum Absatz \(index).", ""] }
		lines += ["[^t]: Fußnote in der Tabelle."]
		let pages = try await pages(lines.joined(separator: "\n"))

		#expect(pages[0].contains("row-01"), "the table moved whole to the next page")
		let tablePages = pages.indices.filter { pages[$0].contains("row-") }
		#expect(tablePages.count >= 2, "the fixture no longer straddles a page")
		for index in tablePages {
			#expect(pages[index].contains("Beschreibung"), "table page \(index + 1) has no repeated header")
		}
		for row in 1...8 {
			let marker = String(format: "row-%02d", row)
			#expect(pages.filter { $0.contains(marker) }.count == 1, "\(marker) is lost or repeated")
		}
		// A reference in a row has its note on that row's page.
		let notePage = try #require(pages.firstIndex { $0.contains("row-07") })
		#expect(pages[notePage].contains("Fußnote in der Tabelle."))
		let last = try #require(tablePages.last)
		#expect(pages[last].contains("Nach der Tabelle."), "the text after the table was not kept with its last rows")
	}

	/// The parts of a split table keep the whole table's columns: a column whose
	/// widest value is only on the next page does not change width at the break.
	@Test("the parts of a split table keep its column widths", .timeLimit(.minutes(1)))
	func splitTableKeepsColumnWidths() async throws {
		var lines = ["# Tabelle", "", "Absatz vor der Tabelle.[^a]", "", "| Nr | Betrag | Notiz |", "|---|---:|---|"]
		for row in 1...70 {
			lines.append("| \(row) | \(row == 70 ? "1.234.567.890,00" : "1,00") | ok |")
		}
		lines += ["", "[^a]: Fußnote."]
		let document = try await self.document(lines.joined(separator: "\n"))

		var positions: [CGFloat] = []
		for index in 0..<document.pageCount {
			let page = try #require(document.page(at: index))
			guard let match = document.findString("Notiz", withOptions: []).first(where: { $0.pages.first == page }) else { continue }
			positions.append(match.bounds(for: page).minX)
		}
		#expect(positions.count >= 2, "the fixture no longer straddles a page")
		let spread = (positions.max() ?? 0) - (positions.min() ?? 0)
		#expect(spread < 1, "the header moved between the parts: \(positions)")
	}

	/// Two headings and a label over a paragraph, at heights that carry them across the foot of the page.
	@Test("a run of headings never ends a page", .timeLimit(.minutes(1)))
	func headingRunStaysWithItsText() async throws {
		let heights = Array(stride(from: 600, through: 800, by: 20))
		let text = String(repeating: "Lorem ipsum dolor sit amet, consetetur sadipscing elitr, sed diam nonumy eirmod tempor. ", count: 4)
		var lines: [String] = []
		for height in heights {
			lines += ["# Kapitel \(height)", "", "<div style=\"height: \(height)px\">fill-\(height)</div>", "", "## head-\(height)", "", "### sub-\(height)", "",
			          "<p style=\"break-after: avoid\">label-\(height)</p>", "", "next-\(height).[^\(height)] \(text)", ""]
		}
		for height in heights { lines += ["[^\(height)]: note-\(height)", ""] }
		let pages = try await pages(lines.joined(separator: "\n"))
		var moved = 0
		for height in heights {
			let run = ["head", "sub", "label", "next", "note"].map { word in pages.indices.filter { pages[$0].contains("\(word)-\(height)") } }
			#expect(run.allSatisfy { $0.count == 1 }, "\(height): lost or repeated, pages \(run)")
			#expect(Set(run).count == 1, "\(height): the headings, the label, the text and its note are on pages \(run)")
			if run[0] != pages.indices.filter({ pages[$0].contains("fill-\(height)") }) { moved += 1 }
		}
		#expect((1 ..< heights.count).contains(moved), "the fixture no longer straddles the foot of the page")
	}

	@Test("a note longer than a page continues at the foot of the next", .timeLimit(.minutes(1)))
	func noteLongerThanAPage() async throws {
		let sentence = "Sehr lange Fußnote mit vielen Wörtern, die nicht auf eine Seite passt. "
		let text = String(repeating: "Lorem ipsum dolor sit amet, consetetur sadipscing elitr, sed diam nonumy eirmod tempor. ", count: 6)
		let markdown = "# Lang\n\nKurz.[^a] \(text)\n\n[^a]: \(String(repeating: sentence, count: 120))"
		let pages = try await pages(markdown)
		try #require(pages.count >= 2)
		// The heading keeps the first lines of the paragraph with it.
		#expect(pages[0].contains("Kurz."))
		#expect(pages[0].contains("Sehr lange Fußnote"))
		#expect(pages[1].contains("Sehr lange Fußnote"))
		let all = pages.joined(separator: " ")
		#expect(all.components(separatedBy: "passt.").count - 1 == 120)
	}
}
#endif
