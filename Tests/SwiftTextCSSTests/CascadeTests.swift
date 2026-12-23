//  CascadeTests.swift
//  SwiftTextCSSTests

import Testing
@testable import SwiftTextCSS

/// A mock element supporting attributes (including `style`), parent and siblings.
private final class Element: SelectorElement {
	let localName: String
	private let attributes: [String: String]
	weak var parent: Element?
	private(set) var children: [Element] = []

	init(_ localName: String, _ attributes: [String: String] = [:]) {
		self.localName = localName
		var lowered: [String: String] = [:]
		for (key, value) in attributes { lowered[key.lowercased()] = value }
		self.attributes = lowered
	}

	func attributeValue(_ name: String) -> String? { attributes[name.lowercased()] }
	var parentSelectorElement: SelectorElement? { parent }
	var previousSelectorSibling: SelectorElement? {
		guard let parent, let index = parent.children.firstIndex(where: { $0 === self }), index > 0 else { return nil }
		return parent.children[index - 1]
	}
	var nextSelectorSibling: SelectorElement? {
		guard let parent, let index = parent.children.firstIndex(where: { $0 === self }), index + 1 < parent.children.count else { return nil }
		return parent.children[index + 1]
	}

	@discardableResult
	func adding(_ child: Element) -> Element { child.parent = self; children.append(child); return self }
}

@Suite("CSS Cascade")
struct CascadeTests {

	private func style(_ element: Element, resolver: StyleResolver, parent: ComputedStyle = .initial) -> ComputedStyle {
		resolver.style(for: element, inheriting: parent, rootFontSize: 16)
	}

	@Test("User-agent defaults: block display and margins")
	func uaDefaults() {
		let resolver = StyleResolver()
		let p = style(Element("p"), resolver: resolver)
		#expect(p.display == .block)
		#expect(p.fontSize == 16)
		#expect(p.margin.top == .px(16))    // 1em
		#expect(p.margin.bottom == .px(16))
		#expect(p.color == RGBA(0, 0, 0, 1))
	}

	@Test("Table border model and spacing are computed and inherited")
	func tableBorders() {
		let resolver = StyleResolver(authorStyleSheets: [
			"table { border-collapse: collapse; border-spacing: 3px 5px }"
		])
		let table = Element("table")
		let cell = Element("td")
		table.adding(cell)
		let tableStyle = style(table, resolver: resolver)
		#expect(tableStyle.borderCollapse == .collapse)
		#expect(tableStyle.borderSpacing == BorderSpacing(horizontal: 3, vertical: 5))

		let cellStyle = resolver.style(for: cell, inheriting: tableStyle, rootFontSize: 16)
		#expect(cellStyle.borderCollapse == .collapse)
		#expect(cellStyle.borderSpacing == BorderSpacing(horizontal: 3, vertical: 5))
	}

	@Test("min-width is computed, clamps independently of max-width, and does not inherit")
	func minWidth() {
		let resolver = StyleResolver(authorStyleSheets: [
			"div { min-width: 120px; max-width: 75% }",
			"section { min-width: 40% }"
		])

		let div = Element("div")
		let child = Element("span")
		div.adding(child)
		let divStyle = style(div, resolver: resolver)
		#expect(divStyle.minWidth == .px(120))
		#expect(divStyle.maxWidth == .percent(75))

		// min-width is not an inherited property: the child falls back to `auto`.
		let childStyle = resolver.style(for: child, inheriting: divStyle, rootFontSize: 16)
		#expect(childStyle.minWidth == .auto)

		// Percentages are kept unresolved until a containing block is known.
		let sectionStyle = style(Element("section"), resolver: resolver)
		#expect(sectionStyle.minWidth == .percent(40))

		// The initial value is `auto`, which resolves to no minimum.
		#expect(ComputedStyle.initial.minWidth == .auto)
		#expect(ComputedStyle.initial.minWidth.resolved(percentageBasis: 500) == nil)
	}

	@Test("User-agent headings: size and weight")
	func uaHeadings() {
		let resolver = StyleResolver()
		let h1 = style(Element("h1"), resolver: resolver)
		#expect(h1.fontSize == 32)           // 2em
		#expect(h1.fontWeight == 700)
		#expect(h1.display == .block)
		#expect(h1.margin.top == .px(32 * 0.67)) // .67em of the h1 font size
	}

	@Test("User-agent inline styling: em is italic, script is hidden")
	func uaInline() {
		let resolver = StyleResolver()
		#expect(style(Element("em"), resolver: resolver).fontStyle == .italic)
		#expect(style(Element("script"), resolver: resolver).display == Display.none)
		#expect(style(Element("b"), resolver: resolver).fontWeight == 700)
	}

	@Test("A border shorthand resets the color longhand to currentColor")
	func borderShorthandResetsColor() {
		let resolver = StyleResolver()
		// `border` omits a color, so it resets border-*-color to currentColor,
		// overriding the earlier `border-color: red`. currentColor is the text color.
		let element = Element("p", ["style": "color: blue; border-color: red; border: 2px solid"])
		let resolved = style(element, resolver: resolver)
		#expect(resolved.borderColor.top == RGBA(0, 0, 1, 1)) // blue (currentColor), not red
		#expect(resolved.borderWidth.top == 2)
		#expect(resolved.borderStyle.top == .solid)
	}

	@Test("A background shorthand without a color resets the background color")
	func backgroundShorthandResetsColor() {
		// The built-in inline-code chip, then an author rule taking it off again.
		let resolver = StyleResolver(authorStyleSheets: [
			"code { background: #f5f5f5; border: 1px solid #e0e0e0; padding: 0.1em 0.4em }",
			"td code { display: block; background: none; border: 0; padding: 0 }"
		])
		let cell = Element("td")
		let code = Element("code")
		cell.adding(code)
		let resolved = style(code, resolver: resolver)
		#expect(resolved.backgroundColor == nil)
		#expect(resolved.borderWidth.top == 0)
		#expect(resolved.padding.left == .px(0))
		#expect(resolved.display == .block)

		let plain = style(Element("code"), resolver: resolver)
		#expect(plain.backgroundColor == RGBA(245.0 / 255, 245.0 / 255, 245.0 / 255, 1))
	}

	@Test("A background shorthand with an unsupported color syntax keeps the earlier fallback")
	func backgroundShorthandUnsupportedColorKeepsFallback() {
		let resolver = StyleResolver(authorStyleSheets: [
			".box { background: #eee; background: rgb(240 240 240) }",
			".modern { background: #eee; background: oklch(95% 0 0) }",
			".image { background: #eee; background: url(x.png) no-repeat center / 50% }"
		])
		let gray = RGBA(238.0 / 255, 238.0 / 255, 238.0 / 255, 1)
		#expect(style(Element("p", ["class": "box"]), resolver: resolver).backgroundColor == gray)
		#expect(style(Element("p", ["class": "modern"]), resolver: resolver).backgroundColor == gray)
		// An image-only shorthand is valid and resets the color, as in a browser.
		#expect(style(Element("p", ["class": "image"]), resolver: resolver).backgroundColor == nil)
	}

	@Test("Author rules override the UA, and em margins follow the new size")
	func authorOverride() {
		let resolver = StyleResolver(authorStyleSheets: ["p { color: red; font-size: 20px }"])
		let p = style(Element("p"), resolver: resolver)
		#expect(p.color == RGBA(1, 0, 0, 1))
		#expect(p.fontSize == 20)
		#expect(p.margin.top == .px(20)) // 1em now resolves against 20px
	}

	@Test("Inline styles beat author rules; !important beats inline")
	func importance() {
		let normal = StyleResolver(authorStyleSheets: ["p { color: red }"])
		#expect(style(Element("p", ["style": "color: green"]), resolver: normal).color == RGBA(0, 0.5019607843137255, 0, 1))

		let important = StyleResolver(authorStyleSheets: ["p { color: red !important }"])
		#expect(style(Element("p", ["style": "color: green"]), resolver: important).color == RGBA(1, 0, 0, 1))
	}

	@Test("Higher specificity wins")
	func specificity() {
		let resolver = StyleResolver(authorStyleSheets: ["p { color: red } .foo { color: blue }"])
		let element = Element("p", ["class": "foo"])
		#expect(style(element, resolver: resolver).color == RGBA(0, 0, 1, 1))
	}

	@Test("Print and all media rules participate in the cascade")
	func printMediaRules() {
		let resolver = StyleResolver(authorStyleSheets: ["""
			body { max-width: 960px; margin: 0 auto; padding: 2em }
			@media print { body { max-width: none; margin: 0; padding: 0 } }
			@media all { body { color: blue } }
			"""])
		let body = style(Element("body"), resolver: resolver)
		#expect(body.maxWidth == nil)
		#expect(body.margin == Edges(.px(0)))
		#expect(body.padding == Edges(.px(0)))
		#expect(body.color == RGBA(0, 0, 1, 1))
	}

	@Test("Non-print and unsupported media rules do not participate in the cascade")
	func nonPrintMediaRules() {
		let resolver = StyleResolver(authorStyleSheets: ["""
			p { color: red; padding: 1px }
			@media screen { p { color: blue } }
			@media speech { p { padding: 2px } }
			@media print and (min-width: 1px) { p { padding: 3px } }
			"""])
		let paragraph = style(Element("p"), resolver: resolver)
		#expect(paragraph.color == RGBA(1, 0, 0, 1))
		#expect(paragraph.padding == Edges(.px(1)))
	}

	@Test("Media query lists and type modifiers match the print medium")
	func mediaQueryListsAndModifiers() {
		let resolver = StyleResolver(authorStyleSheets: ["""
			p { color: red; padding: 1px }
			@media screen, only print { p { color: blue } }
			@media not screen { p { padding: 2px } }
			"""])
		let paragraph = style(Element("p"), resolver: resolver)
		#expect(paragraph.color == RGBA(0, 0, 1, 1))
		#expect(paragraph.padding == Edges(.px(2)))
	}

	@Test("Inherited properties flow to children")
	func inheritance() {
		let resolver = StyleResolver(authorStyleSheets: ["div { color: red; font-size: 20px }"])
		let parent = Element("div")
		let child = Element("span")
		parent.adding(child)
		let parentStyle = style(parent, resolver: resolver)
		let childStyle = resolver.style(for: child, inheriting: parentStyle, rootFontSize: 16)
		#expect(childStyle.color == RGBA(1, 0, 0, 1))
		#expect(childStyle.fontSize == 20)
		#expect(childStyle.display == .inline) // display does not inherit
	}

	@Test("Text wrapping properties inherit and max-width does not")
	func textWrappingProperties() {
		let resolver = StyleResolver(authorStyleSheets: [
			"div { overflow-wrap: anywhere; word-break: break-word; max-width: 75% }"
		])
		let parent = Element("div")
		let child = Element("span")
		parent.adding(child)
		let parentStyle = style(parent, resolver: resolver)
		#expect(parentStyle.overflowWrap == .anywhere)
		#expect(parentStyle.wordBreak == .breakWord)
		#expect(parentStyle.maxWidth == .percent(75))

		let childStyle = resolver.style(for: child, inheriting: parentStyle, rootFontSize: 16)
		#expect(childStyle.overflowWrap == .anywhere)
		#expect(childStyle.wordBreak == .breakWord)
		#expect(childStyle.maxWidth == nil)
	}

	@Test("word-wrap aliases overflow-wrap in the cascade")
	func wordWrapAlias() {
		let modernLast = StyleResolver(authorStyleSheets: ["p { word-wrap: anywhere; overflow-wrap: normal }"])
		#expect(style(Element("p"), resolver: modernLast).overflowWrap == .normal)

		let legacyLast = StyleResolver(authorStyleSheets: ["p { overflow-wrap: normal; word-wrap: anywhere }"])
		#expect(style(Element("p"), resolver: legacyLast).overflowWrap == .anywhere)
	}

	@Test("Box shorthands expand to edges")
	func boxShorthand() {
		let resolver = StyleResolver(authorStyleSheets: ["div { margin: 10px 20px; padding: 5px }"])
		let div = style(Element("div"), resolver: resolver)
		#expect(div.margin.top == .px(10))
		#expect(div.margin.right == .px(20))
		#expect(div.margin.bottom == .px(10))
		#expect(div.margin.left == .px(20))
		#expect(div.padding.left == .px(5))
	}

	@Test("Border shorthand sets width, style and color")
	func borderShorthand() {
		let resolver = StyleResolver(authorStyleSheets: ["div { border: 2px solid red }"])
		let div = style(Element("div"), resolver: resolver)
		#expect(div.borderWidth.top == 2)
		#expect(div.borderStyle.top == .solid)
		#expect(div.borderColor.top == RGBA(1, 0, 0, 1))
		#expect(div.borderStyle.top.isVisible)
	}

	@Test("direction from the dir attribute and CSS, and its inheritance")
	func direction() {
		// dir="rtl" sets direction via the UA stylesheet, and it inherits.
		let resolver = StyleResolver()
		let div = Element("div", ["dir": "rtl"])
		let child = Element("span")
		div.adding(child)
		let divStyle = style(div, resolver: resolver)
		#expect(divStyle.direction == .rtl)
		let childStyle = resolver.style(for: child, inheriting: divStyle, rootFontSize: 16)
		#expect(childStyle.direction == .rtl) // inherited

		// CSS direction property too.
		let authored = StyleResolver(authorStyleSheets: ["p { direction: rtl }"])
		#expect(style(Element("p"), resolver: authored).direction == .rtl)
		#expect(style(Element("p"), resolver: StyleResolver()).direction == .ltr) // default
	}

	@Test("text-decoration from UA and author rules")
	func textDecoration() {
		// Links are underlined by the user-agent stylesheet.
		#expect(style(Element("a"), resolver: StyleResolver()).underline)

		let resolver = StyleResolver(authorStyleSheets: ["span { text-decoration: line-through }"])
		let span = style(Element("span"), resolver: resolver)
		#expect(span.lineThrough)
		#expect(span.underline == false)
	}

	@Test("inherit and initial keywords")
	func globalKeywords() {
		let resolver = StyleResolver(authorStyleSheets: [
			"div { color: red } span { color: initial }"
		])
		let parent = Element("div")
		let child = Element("span")
		parent.adding(child)
		let parentStyle = style(parent, resolver: resolver)
		let childStyle = resolver.style(for: child, inheriting: parentStyle, rootFontSize: 16)
		// `initial` resets color to black even though the parent is red.
		#expect(childStyle.color == RGBA(0, 0, 0, 1))
	}

	@Test("font-variant sets the caps, inherits, and resets them without a caps value")
	func fontVariantCaps() {
		let resolver = StyleResolver(authorStyleSheets: [
			".label { font-variant: small-caps } .all { font-variant-caps: all-small-caps } .reset { font-variant: tabular-nums }"
		])
		let label = Element("span", ["class": "label"])
		let child = Element("em")
		label.adding(child)
		let labelStyle = style(label, resolver: resolver)
		#expect(labelStyle.fontVariantCaps == .smallCaps)
		#expect(resolver.style(for: child, inheriting: labelStyle, rootFontSize: 16).fontVariantCaps == .smallCaps)
		#expect(style(Element("span", ["class": "all"]), resolver: resolver).fontVariantCaps == .allSmallCaps)
		#expect(style(Element("span", ["class": "reset"]), resolver: resolver, parent: labelStyle).fontVariantCaps == .normal)
		#expect(style(Element("span"), resolver: resolver).fontVariantCaps == .normal)
	}
}
