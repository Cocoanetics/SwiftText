//  SmallCapsTests.swift
//  SwiftTextRenderTests

import Foundation
import Testing
@testable import SwiftTextRender
import SwiftTextCSS
import SwiftTextHTML

/// `font-variant: small-caps` draws lowercase letters as synthesised small
/// capitals: uppercased, at a reduced size, on the same baseline.
@Suite("Small capitals")
struct SmallCapsTests {
	static let css = "body { margin: 0; } p { font-size: 20px; margin: 0; }"

	@Test("Lowercase letters become smaller capitals; capitals and spaces keep the font size")
	func smallCaps() async throws {
		let fragments = try await paragraphFragments("<p style=\"font-variant: small-caps\">Part I</p>")
		#expect(fragments.map(\.text) == ["P", "ART", "I"])
		#expect(fragments.map(\.style.fontSize) == [20, 20 * LayoutEngine.smallCapsScale, 20])
		// One word: the small capitals follow the capital without a gap.
		#expect(abs(fragments[1].x - (fragments[0].x + fragments[0].width)) < 0.001)
		#expect(Set(fragments.map(\.baseline)).count == 1)
	}

	@Test("all-small-caps sets capitals small too")
	func allSmallCaps() async throws {
		let fragments = try await paragraphFragments("<p style=\"font-variant-caps: all-small-caps\">Part 1</p>")
		#expect(fragments.map(\.text) == ["PART", "1"])
		#expect(fragments.map(\.style.fontSize) == [20 * LayoutEngine.smallCapsScale, 20])
	}

	@Test("Without the property, text is drawn as written")
	func normal() async throws {
		let fragments = try await paragraphFragments("<p>Part I</p>")
		#expect(fragments.map(\.text) == ["Part", "I"])
	}

	@Test("A part's label is set in small capitals above its title")
	func partLabel() async throws {
		let html = MarkdownToHTML.convert("# Part I: Beginnings {.part}")
		let css = Self.css + " .part-label { display: block; font-variant: small-caps; } .part-separator { color: transparent; }"
		let root = try await layoutTree(html, css: [css])
		let texts = fragments(in: root).map(\.text)
		#expect(texts.starts(with: ["P", "ART", "I"]))
		#expect(texts.last == "Beginnings")
	}

	@Test("A running header is set in small capitals")
	func marginBox() async throws {
		let css = """
		@page { margin: 48px; @top-center { content: "Header"; font-family: sans-serif; font-size: 20px; font-variant: small-caps; } }
		"""
		let data = try await HTMLRenderer.renderPDF(html: "<p>Body</p>", css: [css],
		                                            options: RenderOptions(compressStreams: false, imageLoader: nil))
		let operators = String(decoding: data, as: UTF8.self)
		#expect(operators.contains("(H) Tj"))
		#expect(operators.contains("(EADER) Tj"))
		#expect(!operators.contains("(Header) Tj"))
	}

	// MARK: - Helpers

	private func paragraphFragments(_ html: String) async throws -> [TextFragment] {
		let root = try await layoutTree(html, css: [Self.css])
		return try #require(firstBlock(in: root) { $0.element?.localName == "p" }).lines.flatMap(\.fragments)
	}

	private func layoutTree(_ html: String, css: [String]) async throws -> BlockBox {
		let builder = try await DomBuilder(html: Data(html.utf8), baseURL: nil)
		let root = try #require(builder.root)
		let styled = StyledElement.build(domElement: root, resolver: StyleResolver(authorStyleSheets: css))
		let rootBox = try #require(BoxTreeBuilder.build(from: styled) as? BlockBox)
		LayoutEngine(fonts: FontBook()).layout(root: rootBox, contentWidth: 600, originX: 0, originY: 0)
		return rootBox
	}

	private func fragments(in box: BlockBox) -> [TextFragment] {
		box.lines.flatMap(\.fragments) + box.children.compactMap { $0 as? BlockBox }.flatMap { fragments(in: $0) }
	}

	private func firstBlock(in box: BlockBox, where predicate: (BlockBox) -> Bool) -> BlockBox? {
		if predicate(box) { return box }
		for case let child as BlockBox in box.children {
			if let found = firstBlock(in: child, where: predicate) { return found }
		}
		return nil
	}
}
