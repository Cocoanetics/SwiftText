//  StyleRunLineBreakTests.swift
//  SwiftTextRenderTests

import Foundation
import Testing
@testable import SwiftTextRender
import SwiftTextCSS
import SwiftTextHTML

/// A style change is no break opportunity (UAX #14). Where emphasis ends right
/// before punctuation, the line may break only where the joined text could, so
/// the mark stays on the line with the word.
@Suite("Line breaks across style runs")
struct StyleRunLineBreakTests {
	/// The page from the report: 100 mm wide with 8 mm margins, and Courier at
	/// 12 pt, so 33 characters fit on a line. The body's default margin would
	/// narrow the line, so it goes.
	static let css = """
	body { margin: 0; }
	p { font-family: Courier, monospace; font-size: 12pt; hyphens: none; -webkit-hyphens: none; margin: 0; }
	"""
	static let contentWidth = (100.0 - 2 * 8) / 25.4 * 96
	/// Leaves room for a space and eight more characters on the line.
	static let filler = String(repeating: "M", count: 25)

	@Test("Punctuation after emphasis stays on the line with the word", arguments: [
		("MMMMMMMMMMMMMMMMMMMMMMMMMM **clause**.", ["MMMMMMMMMMMMMMMMMMMMMMMMMM", "clause."]),
		("MMMMMMMMMMMMMMMMMMMMMMMMM **someone**:", ["MMMMMMMMMMMMMMMMMMMMMMMMM", "someone:"]),
		("MMMMMMMMMMMMMMMMMMMMMMMMMMMM *name*,", ["MMMMMMMMMMMMMMMMMMMMMMMMMMMM", "name,"]),
		// A word joiner between the emphasis and the mark changes nothing.
		("MMMMMMMMMMMMMMMMMMMMMMMMMM **clause**\u{2060}.", ["MMMMMMMMMMMMMMMMMMMMMMMMMM", "clause."])
	])
	func punctuationAfterEmphasis(_ testCase: (markdown: String, lines: [String])) async throws {
		let html = MarkdownToHTML.convert(testCase.markdown)
		#expect(try await lineTexts(html).map { $0.joined(separator: " ") } == testCase.lines)
	}

	@Test("Punctuation after an HTML element stays on the line with the word", arguments: ["strong", "em", "a href=\"#n\"", "span"])
	func punctuationAfterElement(_ element: String) async throws {
		let name = element.prefix { $0 != " " }
		let html = "<p>MMMMMMMMMMMMMMMMMMMMMMMMMM <\(element)>clause</\(name)>.</p>"
		#expect(try await lineTexts(html).map { $0.joined(separator: " ") } == ["MMMMMMMMMMMMMMMMMMMMMMMMMM", "clause."])
	}

	/// UAX #14 breaks after a hyphen or an en dash, so the line still ends there
	/// when the next style starts right after it.
	@Test("A break opportunity where the style changes still breaks the line", arguments: [
		("well-<em>known</em> word", [["well-"], ["known", "word"]]),
		("1844–<strong>1849</strong>", [["1844–"], ["1849"]])
	])
	func breakOpportunityAtStyleChange(_ testCase: (html: String, lines: [[String]])) async throws {
		let lines = try await lineTexts("<p>\(Self.filler) \(testCase.html)</p>")
		#expect(lines == [[Self.filler] + testCase.lines[0], testCase.lines[1]])
	}

	/// A word joiner forbids the break after the en dash, also where it opens
	/// the next style.
	@Test("A word joiner at a style change keeps the words together")
	func wordJoinerAtStyleChange() async throws {
		let lines = try await lineTexts("<p>\(Self.filler) 1844–<strong>\u{2060}1849</strong></p>")
		#expect(lines == [[Self.filler], ["1844–1849"]])
	}

	/// A soft hyphen next to a style change is a hyphenation point like any
	/// other: the line ends there with a hyphen, set like the soft hyphen's text.
	@Test("A soft hyphen next to a style change breaks with a hyphen", arguments: [
		("Donau\u{00AD}<strong>dampfschiff</strong>", false),
		("<strong>Donau</strong>\u{00AD}dampfschiff", false),
		("<strong>Donau\u{00AD}</strong>dampfschiff", true)
	])
	func softHyphenAtStyleChange(_ testCase: (html: String, boldHyphen: Bool)) async throws {
		let lines = try await paragraphLines("<p style=\"hyphens: manual\">\(Self.filler) \(testCase.html)</p>")
		#expect(words(in: lines) == [[Self.filler, "Donau-"], ["dampfschiff"]])
		let hyphen = try #require(lines.first?.fragments.last)
		#expect(hyphen.text.hasSuffix("-"))
		#expect((hyphen.style.fontWeight >= 700) == testCase.boldHyphen)
	}

	/// A `<wbr>` is a break opportunity between words that otherwise touch, in
	/// layout and in min-content sizing alike.
	@Test("A <wbr> lets the line break between the words around it")
	func wordBreakOpportunity() async throws {
		#expect(try await lineTexts("<p>\(Self.filler) Super<wbr>Long</p>") == [[Self.filler, "Super"], ["Long"]])
		let root = try await layoutTree("<p>Super<wbr>Long</p>", css: [Self.css], contentWidth: 600)
		let paragraph = try #require(firstBlock(in: root) { $0.element?.localName == "p" })
		let fonts = FontBook()
		let longer = fonts.font(for: paragraph.style).width(of: "Super", size: paragraph.style.fontSize)
		#expect(abs(LayoutEngine(fonts: fonts).minContentWidth(of: paragraph) - longer) < 0.01)
	}

	/// The margin, border and padding of an inline box sit between the word and
	/// the mark, but they are no break opportunity either.
	@Test("Punctuation after padded inline code stays with the code")
	func punctuationAfterPaddedCode() async throws {
		let html = "<p>\(Self.filler) <code style=\"padding: 0 4px\">call()</code>.</p>"
		#expect(try await lineTexts(html) == [[Self.filler], ["call()", "."]])
	}

	/// Min-content sizing breaks where layout does: a column sized to its
	/// narrowest content still holds the word with its mark.
	@Test("A table column holds the word and the mark after its emphasis")
	func minContentKeepsPunctuationWithEmphasis() async throws {
		let html = """
		<table><tr><td><strong>clause</strong>.</td>
		<td>Several ordinary words create a wide preferred column</td></tr></table>
		"""
		let css = ["table { max-width: 100%; } td { padding: 0; font-family: Courier; font-size: 16px; }"]
		let root = try await layoutTree(html, css: css, contentWidth: 200)
		let cell = try #require(firstBlock(in: root) { $0.element?.localName == "td" })
		#expect(cell.lines.map { $0.fragments.map(\.text).joined() } == ["clause."])
		let rightEdge = cell.lines.flatMap(\.fragments).map { $0.x + $0.width }.max() ?? cell.x
		#expect(rightEdge <= cell.x + cell.width + 0.01)
	}

	/// `word-break: break-all` and `overflow-wrap: anywhere` let min-content
	/// sizing break between any two characters, also where the style changes.
	/// An inline box's edges keep to its text there: the start edge moves to
	/// the next line with it, the end edge stays on the line it ends.
	@Test("Breaking anywhere counts every character for min-content, also where the style changes", arguments: [
		("word-break: break-all", "a<strong>b</strong>c", 0.0),
		("overflow-wrap: anywhere", "a<strong>b</strong>c", 0.0),
		("word-break: break-all", "a<strong style=\"padding: 0 2px\">b</strong>c", 4.0)
	])
	func minContentBreaksAnywhereAcrossStyles(_ testCase: (rule: String, html: String, edges: Double)) async throws {
		let root = try await layoutTree("<p style=\"\(testCase.rule)\">\(testCase.html)</p>", css: [Self.css], contentWidth: 600)
		let paragraph = try #require(firstBlock(in: root) { $0.element?.localName == "p" })
		let fonts = FontBook()
		// In Courier every character is as wide as any other.
		let character = fonts.font(for: paragraph.style).width(of: "b", size: paragraph.style.fontSize)
		let width = LayoutEngine(fonts: fonts).minContentWidth(of: paragraph)
		#expect(abs(width - (character + testCase.edges)) < 0.01)
	}

	// MARK: - Helpers

	/// The lines of the first paragraph on the report's page.
	private func paragraphLines(_ html: String) async throws -> [LineBox] {
		let root = try await layoutTree(html, css: [Self.css], contentWidth: Self.contentWidth)
		return try #require(firstBlock(in: root) { $0.element?.localName == "p" }).lines
	}

	/// The text of each line of the first paragraph, split where the line
	/// builder left a gap between two fragments.
	private func lineTexts(_ html: String) async throws -> [[String]] {
		words(in: try await paragraphLines(html))
	}

	private func words(in lines: [LineBox]) -> [[String]] {
		lines.map { line in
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

	private func layoutTree(_ html: String, css: [String], contentWidth: Double) async throws -> BlockBox {
		let builder = try await DomBuilder(html: Data(html.utf8), baseURL: nil)
		let root = try #require(builder.root)
		let styled = StyledElement.build(domElement: root, resolver: StyleResolver(authorStyleSheets: css))
		let rootBox = try #require(BoxTreeBuilder.build(from: styled) as? BlockBox)
		LayoutEngine(fonts: FontBook()).layout(root: rootBox, contentWidth: contentWidth, originX: 0, originY: 0)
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
