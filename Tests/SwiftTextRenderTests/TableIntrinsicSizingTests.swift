//  TableIntrinsicSizingTests.swift
//  SwiftTextRenderTests

import Testing
@testable import SwiftTextRender

extension RenderPDFTests {
	@Test("Descendant nowrap runs set table min-content width")
	func descendantNowrapPreservesTableMinContentWidth() async throws {
		let html = """
		<table><tr><td><span style="white-space: nowrap">several long words</span></td>
		<td>Several ordinary words create a wide preferred column</td></tr></table>
		"""
		let css = ["table { max-width: 100%; } td { padding: 0; }"]
		let root = try await layoutTree(html, css: css, contentWidth: 220)
		let cells = collectBlocks(in: root) { $0.element?.localName == "td" }
		let nowrapCell = try #require(cells.first)

		#expect(nowrapCell.lines.count == 1)
		let rightEdge = nowrapCell.lines.flatMap(\.fragments)
			.map { $0.x + $0.width }.max() ?? nowrapCell.x
		#expect(rightEdge <= nowrapCell.x + nowrapCell.width + 0.01)
	}

	@Test("Break-word does not reduce table min-content width")
	func breakWordPreservesTableMinContentWidth() async throws {
		let html = """
		<table><tr><td>Dokumentnummer</td><td>Several ordinary words create a wide preferred column</td></tr></table>
		"""
		func firstCell(for wrappingRule: String, contentWidth: Double = 220) async throws -> BlockBox {
			let css = ["table { max-width: 100%; } td { padding: 0; \(wrappingRule) }"]
			let root = try await layoutTree(html, css: css, contentWidth: contentWidth)
			let cells = collectBlocks(in: root) { $0.element?.localName == "td" }
			return try #require(cells.first)
		}

		let normal = try await firstCell(for: "overflow-wrap: normal")
		let breakWord = try await firstCell(for: "overflow-wrap: break-word")
		let anywhere = try await firstCell(for: "overflow-wrap: anywhere")
		let breakAll = try await firstCell(for: "word-break: break-all")
		let constrainedBreakWord = try await firstCell(for: "overflow-wrap: break-word", contentWidth: 80)

		#expect(abs(breakWord.width - normal.width) < 0.01)
		#expect(anywhere.width < breakWord.width)
		#expect(abs(breakAll.width - anywhere.width) < 0.01)
		#expect(breakWord.lines.count == 1)
		#expect(anywhere.lines.count > 1)
		#expect(constrainedBreakWord.lines.count > 1)
		#expect(constrainedBreakWord.lines.flatMap(\.fragments).map(\.text).joined() == "Dokumentnummer")
	}

	@Test("Short cells and headers stay whole beside a long prose column")
	func shortCellsStayWholeBesideProse() async throws {
		let rows = [
			("LVG 1", "Lehrveranstaltungen aus einem wissenschaftlichen Fach, ausgenommen universitärer Sprachunterricht", "45,00", "100 %"),
			("LVG 2", "Universitärer Sprachunterricht", "38,25", "85 %"),
			("LVG 3", "Lehrveranstaltungen, in denen die Leitung überwiegend anleitend oder kontrollierend tätig ist", "24,25", "rund 54 %"),
			("LVG 4", "Lehrveranstaltungen mit besonderem Praxisbezug, gehalten von externen Fachleuten, die Expertise aus ihrer praktischen Berufserfahrung einbringen", "18,25", "50 %"),
		]
		let body = rows.map { "<tr><td>\($0.0)</td><td>\($0.1)</td><td>\($0.2)</td><td>\($0.3)</td></tr>" }.joined()
		let html = """
		<table><thead><tr><th></th><th>Wofür</th><th>Arbeitsstunden je SSt</th><th>Anteil am Satz für LVG 1</th></tr></thead>
		<tbody>\(body)</tbody></table>
		"""
		// The proportions of the A4 brochure this came from.
		let css = ["body { font-size: 14px; } table { max-width: 100%; border-collapse: collapse; } th, td { padding: 6px 10px; border: 1px solid; }"]
		let root = try await layoutTree(html, css: css, contentWidth: 640)
		let cells = collectBlocks(in: root) { ["td", "th"].contains($0.element?.localName ?? "") }
		func cell(_ text: String) throws -> BlockBox {
			try #require(cells.first { $0.lines.flatMap(\.fragments).map(\.text).joined(separator: " ")
				.split(separator: " ").joined(separator: " ") == text }, "no cell \(text)")
		}

		for text in ["LVG 1", "100 %", "rund 54 %", "45,00", "Arbeitsstunden je SSt"] {
			#expect(try cell(text).lines.count == 1, "\(text) wrapped: \(cells.map { ($0.width, $0.lines.count) })")
		}
		#expect(try cell("Anteil am Satz für LVG 1").lines.count <= 2, "the header stacks word by word")
		let prose = try cell("Universitärer Sprachunterricht")
		#expect(cells.allSatisfy { $0.width <= prose.width + 0.01 }, "the prose column is not the widest")
	}
}
