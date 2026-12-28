import Testing

import Markdown
@testable import SwiftTextMarkdown

@Suite("Block styles from CSS")
struct MarkdownBlockStylesTests {
	private typealias Element = MarkdownBlockStyles.Element

	@Test("A class selector applies to elements with the class")
	func classSelector() {
		let styles = MarkdownBlockStyles(css: ".centre { text-align: center; margin-top: 2cm }")
		let resolved = styles.resolve([Element(tag: "div", classes: ["book", "centre"])])
		#expect(resolved.textAlign?.value == .center)
		#expect(resolved.textAlign?.namesClass == true)
		#expect(resolved.marginTop?.value == .points(2 * 72 / 2.54))
		#expect(styles.resolve([Element(tag: "div", classes: ["other"])]).textAlign == nil)
	}

	@Test("Descendant selectors match through the ancestors, in order")
	func descendants() {
		let styles = MarkdownBlockStyles(css: "body .titlepage .subtitle { color: #555 }")
		let page = Element(tag: "div", classes: ["titlepage"])
		let subtitle = Element(tag: "div", classes: ["subtitle"])
		#expect(styles.resolve([page, Element(tag: "div"), subtitle]).color?.value == "555555")
		#expect(styles.resolve([subtitle, page]).color == nil)
		#expect(styles.resolve([subtitle]).color == nil)
	}

	@Test("`!important`, then specificity, then order decide")
	func cascade() {
		let path = [Element(tag: "div", classes: ["a", "b"])]
		#expect(MarkdownBlockStyles(css: ".a.b { text-align: right } .a { text-align: center }").resolve(path).textAlign?.value == .right)
		#expect(MarkdownBlockStyles(css: ".a { text-align: right } .b { text-align: center }").resolve(path).textAlign?.value == .center)
		#expect(MarkdownBlockStyles(css: ".a { text-align: right !important } .a.b { text-align: center }").resolve(path).textAlign?.value == .right)
	}

	@Test("Normal and bold weights use the declaration cascade")
	func fontWeight() {
		let path = [Element(tag: "div", classes: ["titlepage"]), Element(tag: "h1", classes: ["title"])]
		func weight(_ css: String) -> MarkdownBlockStyles.FontWeight? {
			MarkdownBlockStyles(css: css).resolve(path).fontWeight?.value
		}
		#expect(weight(".title { font-weight: NORMAL }") == .normal)
		#expect(weight(".titlepage .title { font-weight: bold } .title { font-weight: normal }") == .bold)
		#expect(weight(".title { font-weight: bold; font-weight: normal }") == .normal)
		#expect(weight(".title { font-weight: normal !important } .titlepage .title { font-weight: bold }") == .normal)
		#expect(weight(".title { font-weight: bold; font-weight: 400 }") == .bold)
		#expect(weight(".titlepage { font-weight: bold }") == nil)
		#expect(MarkdownBlockStyles(classes: ["title": .init(fontWeight: .normal)]).resolve(path).fontWeight?.value == .normal)
		#expect(MarkdownBlockStyles(css: "h1 { font-weight: bold }").resolve(path).fontWeight?.namesClass == false)
		#expect(MarkdownBlockStyles.none.resolve(path).fontWeight == nil)
	}

	@Test("Unsupported font weights leave defaults", arguments: ["400", "700", "bolder", "lighter", "inherit", "var(--weight)", "normal bold"])
	func unsupportedFontWeight(value: String) {
		#expect(MarkdownBlockStyles(css: ".title { font-weight: \(value) }").isEmpty)
	}

	@Test("Shorthands set the top edge")
	func shorthands() {
		let resolved = MarkdownBlockStyles(css: ".t { margin: 1em auto; padding: 10% 0 }").resolve([Element(tag: "div", classes: ["t"])])
		#expect(resolved.marginTop?.value == .em(1))
		#expect(resolved.paddingTop?.value == .percent(10))
	}

	@Test("Unsupported selectors and at-rules are ignored", arguments: [
		"div > .a { text-align: center }", "#a { text-align: center }", ".a:first-child { text-align: center }",
		"@media print { .a { text-align: center } }", ".a { text-align: inherit; margin-top: 3; color: var(--x) }"
	])
	func unsupported(css: String) {
		#expect(MarkdownBlockStyles(css: css).isEmpty)
	}

	@Test("Classes can be styled without a stylesheet")
	func classes() {
		let styles = MarkdownBlockStyles(classes: ["title": .init(textAlign: .left, color: "#1A5276")])
		let resolved = styles.resolve([Element(tag: "h1", classes: ["title"])])
		#expect(resolved.color?.value == "1A5276")
		#expect(resolved.textAlign?.value == .left)
		#expect(MarkdownBlockStyles.none.isEmpty)
	}

	@Test("Image widths are percentages or absolute lengths, bare numbers pixels", arguments: [
		("25%", MarkdownLength.percent(25)), ("120", .points(90)), ("120px", .points(90)), ("100pt", .points(100)),
		("1in", .points(72)), ("2PC", .points(24)), ("2.54cm", .points(72)), ("25.4mm", .points(72)), ("101.6q", .points(72))
	])
	func imageWidth(value: String, expected: MarkdownLength) throws {
		let width = try #require(MarkdownAttributes.parse("{width=\(value)}")?.imageWidth)
		func points(_ length: MarkdownLength) -> Double { length.points(fontSize: 1, bodyFontSize: 1, textWidth: 100) }
		#expect(abs(points(width) - points(expected)) < 0.0001)
	}

	@Test("Other image widths leave the natural size", arguments: ["0", "-5", "auto", "3em", "wide", "%"])
	func noImageWidth(value: String) {
		#expect(MarkdownLength(imageDimension: value) == nil)
	}
}
