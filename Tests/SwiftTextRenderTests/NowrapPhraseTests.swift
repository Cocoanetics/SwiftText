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

	static let pixel = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="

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

	/// The label is part of the phrase, wherever the box stands in it.
	@Test("A checkbox moves to the next line with its label", arguments: [
		("<input type=\"checkbox\"> I agree to it", ["", "I", "agree", "to", "it"]),
		("agree <input type=\"checkbox\"> or not", ["agree", "", "or", "not"]),
		("<b><input type=\"checkbox\"></b> <i>I agree to it</i>", ["", "I", "agree", "to", "it"])
	])
	func checkboxLabel(_ phrase: String, _ words: [String]) async throws {
		// The box and the first word of the phrase would still fit.
		let html = "<p>\(Self.filler(22)) <span class=\"phrase\">\(phrase)</span> now</p>"
		#expect(try await lineTexts(html) == [[Self.filler(22)], words + ["now"]])
	}

	@Test("An image in a nowrap phrase moves with the words around it")
	func imageInPhrase() async throws {
		let image = "<img src=\"\(Self.pixel)\" style=\"width: 24pt; height: 6pt\">"
		let phrase = "<span class=\"phrase\">ten \(image) kilometres</span>"
		#expect(try await lineTexts("<p>\(Self.filler(22)) \(phrase) away</p>")
			== [[Self.filler(22)], ["ten", "", "kilometres", "away"]])
		#expect(try await lineTexts("<p>\(Self.filler(10)) \(phrase) away</p>")
			== [[Self.filler(10), "ten", "", "kilometres"], ["away"]])
	}

	/// The spaces in `pre` are text of their own, and no break opportunities either.
	@Test("A preformatted phrase moves to the next line as a whole")
	func preformattedPhrase() async throws {
		let html = "<p>\(Self.filler(22)) <span style=\"white-space: pre\">let ten  = 10</span> now</p>"
		#expect(try await lineTexts(html) == [[Self.filler(22)], ["let ten  = 10", "now"]])
	}

	@Test("An image that wraps leaves the words after it alone")
	func imageOutsidePhrase() async throws {
		let image = "<img src=\"\(Self.pixel)\" style=\"width: 24pt; height: 6pt\">"
		#expect(try await lineTexts("<p>\(Self.filler(22)) \(image) kilometres away</p>")
			== [[Self.filler(22), ""], ["kilometres", "away"]])
	}

	/// The line skips an image of no size, and the spaces around it collapse
	/// into one: the phrase fits after the filler with less than a space to spare.
	@Test("An image of no size in a phrase takes no room")
	func zeroSizeImageInPhrase() async throws {
		let image = "<img src=\"\(Self.pixel)\" style=\"width: 0; height: 0\">"
		let html = "<p>\(Self.filler(18)) <span class=\"phrase\">ten \(image) kilometres</span> away</p>"
		#expect(try await lineTexts(html) == [[Self.filler(18), "ten", "kilometres"], ["away"]])
	}

	/// The line skips an image of no size, so it is no break opportunity: the
	/// phrases on both sides of it move to the next line together.
	@Test("An image of no size between two nowrap phrases keeps them together")
	func zeroSizeImageBetweenPhrases() async throws {
		let image = "<img src=\"\(Self.pixel)\" style=\"width: 0; height: 0\">"
		let html = "<p>\(Self.filler(22)) <nobr>ten</nobr>\(image)<nobr>kilometres</nobr> away</p>"
		#expect(try await lineTexts(html) == [[Self.filler(22)], ["tenkilometres", "away"]])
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

	@Test("A table column is sized to a phrase with an image in it")
	func minContentWidthWithImage() async throws {
		let image = "<img src=\"\(Self.pixel)\" style=\"width: 24pt; height: 6pt\">"
		let root = try await layoutTree("<p>Several <span class=\"phrase\">ten \(image) kilometres</span> away</p>")
		let paragraph = try #require(firstBlock(in: root) { $0.element?.localName == "p" })
		let fonts = FontBook()
		let words = fonts.font(for: paragraph.style).width(of: "ten  kilometres", size: paragraph.style.fontSize)
		#expect(abs(LayoutEngine(fonts: fonts).minContentWidth(of: paragraph) - words - 32) < 0.01)
	}

	/// The space before the phrase and the smaller one that opens it collapse
	/// into the one that wraps, which layout sets. Max-content sizing counts
	/// that one too, so a box sized to its content still holds the line.
	@Test("A box that shrinks to fit holds a phrase that opens with a smaller space", arguments: [
		("<table><tr><td id=\"box\">", "</td></tr></table>"),
		("<p><span id=\"box\" style=\"display: inline-block\">", "</span></p>")
	])
	func maxContentWidth(_ open: String, _ close: String) async throws {
		let phrase = "<span class=\"phrase\" style=\"font-size: 9pt\"> 60.96 EUR</span>"
		let root = try await layoutTree("\(open)Total \(phrase)\(close)")
		let box = try #require(firstBlock(in: root) { $0.element?.attributeValue("id") == "box" })
		#expect(box.lines.count == 1)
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

	/// The first block that matches, looking into inline-blocks too.
	private func firstBlock(in box: BlockBox, where predicate: (BlockBox) -> Bool) -> BlockBox? {
		if predicate(box) { return box }
		for case let child as BlockBox in box.children {
			if let found = firstBlock(in: child, where: predicate) { return found }
		}
		for case .block(let inner, _, _)? in box.lines.flatMap(\.fragments).map(\.inlineControl) {
			if let found = firstBlock(in: inner, where: predicate) { return found }
		}
		return nil
	}
}
