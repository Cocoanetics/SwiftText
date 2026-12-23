//  NowrapPhraseTests.swift
//  SwiftTextRenderTests

import Foundation
import Testing
@testable import SwiftTextRender
import SwiftTextCSS
import SwiftTextHTML

/// The space before a phrase decides whether the line may break there (CSS
/// Text 3, §5.1), not the phrase itself. A phrase in `white-space: nowrap`
/// that does not fit after an ordinary space therefore moves to the next line
/// as a whole. It used to run out of the content area, where the page clips it.
@Suite("Line breaks around nowrap phrases")
struct NowrapPhraseTests {
	/// A line of 33 characters: Courier at 12 pt on 84 mm.
	static let css = """
	body { margin: 0; }
	p { font-family: Courier, monospace; font-size: 12pt; hyphens: none; margin: 0; }
	.phrase { white-space: nowrap; }
	"""
	static let contentWidth = (100.0 - 2 * 8) / 25.4 * 96

	static func filler(_ count: Int) -> String { String(repeating: "M", count: count) }

	@Test("A phrase that does not fit moves to the next line as a whole", arguments: [
		"<span class=\"phrase\">ten kilometres</span>",
		"<span class=\"phrase\"><b>ten</b> kilometres</span>",
		// The space before the phrase and the one that opens it collapse into one.
		"<span class=\"phrase\"> ten kilometres</span>",
		"<nobr>ten kilometres</nobr>"
	])
	func phraseMovesWhole(_ phrase: String) async throws {
		// "ten" alone would still fit after the filler.
		let lines = try await lineTexts("<p>\(Self.filler(25)) \(phrase) away</p>")
		#expect(lines == [[Self.filler(25)], ["ten", "kilometres", "away"]])
	}

	@Test("A single nowrap word moves to the next line")
	func wordMoves() async throws {
		let lines = try await lineTexts("<p>\(Self.filler(28)) <span class=\"phrase\">€60.96</span> paid</p>")
		#expect(lines == [[Self.filler(28)], ["€60.96", "paid"]])
	}

	@Test("A phrase that fits stays on its line")
	func phraseStays() async throws {
		let lines = try await lineTexts("<p>\(Self.filler(18)) <span class=\"phrase\">ten kilometres</span> away</p>")
		#expect(lines == [[Self.filler(18), "ten", "kilometres"], ["away"]])
	}

	/// The comma alone does not fit, and it may not start a line.
	@Test("Punctuation after a phrase keeps the phrase with it")
	func punctuationAfterPhrase() async throws {
		let lines = try await lineTexts("<p>\(Self.filler(18)) <span class=\"phrase\">ten kilometres</span>, away</p>")
		#expect(lines == [[Self.filler(18)], ["ten", "kilometres,", "away"]])
	}

	/// The space inside the phrase does not wrap, so the word before it belongs
	/// to the phrase too.
	@Test("A phrase that opens with its space keeps the word before it")
	func phraseAfterWord() async throws {
		let html = "<p>\(Self.filler(10)) \(Self.filler(20))<span class=\"phrase\"> km</span> away</p>"
		#expect(try await lineTexts(html) == [[Self.filler(10)], [Self.filler(20), "km", "away"]])
	}

	@Test("A phrase wider than the line starts a line of its own")
	func phraseWiderThanLine() async throws {
		let html = "<p>on <span class=\"phrase\">\(Self.filler(30)) \(Self.filler(10))</span> off</p>"
		#expect(try await lineTexts(html) == [["on"], [Self.filler(30), Self.filler(10)], ["off"]])
	}

	@Test("A nowrap paragraph stays on one line")
	func nowrapParagraph() async throws {
		let html = "<p class=\"phrase\">\(Self.filler(20)) \(Self.filler(20)) <b>\(Self.filler(20))</b></p>"
		#expect(try await lineTexts(html) == [[Self.filler(20), Self.filler(20), Self.filler(20)]])
	}

	@Test("A checkbox in a nowrap phrase moves to the next line")
	func checkboxMoves() async throws {
		let html = "<p>\(Self.filler(32)) <span class=\"phrase\"><input type=\"checkbox\"></span></p>"
		let lines = try await paragraphLines(html)
		#expect(lines.count == 2)
		#expect(lines.last?.fragments.first?.inlineControl != nil)
	}

	/// Min-content sizing breaks where layout does: the column is as wide as the
	/// phrase, not as the phrase and the word before it.
	@Test("A table column is sized to the phrase")
	func minContentWidth() async throws {
		let root = try await layoutTree("<p>Several <span class=\"phrase\">ten kilometres</span> away</p>")
		let paragraph = try #require(firstBlock(in: root) { $0.element?.localName == "p" })
		let fonts = FontBook()
		let phrase = fonts.font(for: paragraph.style).width(of: "ten kilometres", size: paragraph.style.fontSize)
		#expect(abs(LayoutEngine(fonts: fonts).minContentWidth(of: paragraph) - phrase) < 0.01)
	}

	// MARK: - Helpers

	private func paragraphLines(_ html: String) async throws -> [LineBox] {
		let root = try await layoutTree(html)
		return try #require(firstBlock(in: root) { $0.element?.localName == "p" }).lines
	}

	/// The text of each line, split where the line builder left a gap between
	/// two fragments.
	private func lineTexts(_ html: String) async throws -> [[String]] {
		try await paragraphLines(html).map { line in
			var words: [String] = []
			var previousEnd: Double?
			for fragment in line.fragments {
				if let previousEnd, fragment.x - previousEnd < 0.5, let last = words.popLast() {
					words.append(last + fragment.text)
				} else {
					words.append(fragment.text)
				}
				previousEnd = fragment.x + fragment.width
			}
			return words
		}
	}

	private func layoutTree(_ html: String) async throws -> BlockBox {
		let builder = try await DomBuilder(html: Data(html.utf8), baseURL: nil)
		let root = try #require(builder.root)
		let styled = StyledElement.build(domElement: root, resolver: StyleResolver(authorStyleSheets: [Self.css]))
		let rootBox = try #require(BoxTreeBuilder.build(from: styled) as? BlockBox)
		LayoutEngine(fonts: FontBook()).layout(root: rootBox, contentWidth: Self.contentWidth, originX: 0, originY: 0)
		return rootBox
	}

	private func firstBlock(in box: BlockBox, where predicate: (BlockBox) -> Bool) -> BlockBox? {
		if predicate(box) { return box }
		for case let child as BlockBox in box.children {
			if let found = firstBlock(in: child, where: predicate) { return found }
		}
		return nil
	}
}
