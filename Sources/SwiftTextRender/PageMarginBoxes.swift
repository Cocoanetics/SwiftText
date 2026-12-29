//  PageMarginBoxes.swift
//  SwiftTextRender
//
//  CSS Paged Media margin boxes: `@page { @top-center { content: ... } }` and
//  friends, for running headers/footers and `counter(page)`/`counter(pages)`
//  page numbers. Parsing collects the six side (non-corner) margin boxes;
//  resolution turns them into plain text + style, ready for `Painter` to draw
//  directly in page space once the final page count is known.

import Foundation
import SwiftTextCSS

/// The CSS Paged Media margin boxes this engine supports (the three per edge
/// on the top and bottom edges; corners and the left/right edges are not).
package enum MarginBoxArea: String, CaseIterable {
	case topLeft = "top-left"
	case topCenter = "top-center"
	case topRight = "top-right"
	case bottomLeft = "bottom-left"
	case bottomCenter = "bottom-center"
	case bottomRight = "bottom-right"

	package var isTop: Bool {
		switch self {
		case .topLeft, .topCenter, .topRight: return true
		case .bottomLeft, .bottomCenter, .bottomRight: return false
		}
	}

	/// The alignment implied by the box's position, absent an explicit
	/// `text-align` in the rule.
	var impliedTextAlign: TextAlign {
		switch self {
		case .topLeft, .bottomLeft: return .left
		case .topCenter, .bottomCenter: return .center
		case .topRight, .bottomRight: return .right
		}
	}
}

/// A `@page` selector: an optional page name plus the pseudo-classes `:first`,
/// `:left`, `:right`. Anything else (`:blank`) is recognized but never matches —
/// safer than silently applying an unsupported rule to every page.
struct PageSelector {
	var name: String?
	var first = false
	var side: String? // "left" or "right"
	var unsupported = false

	/// A bare `@page` rule, the only kind that sets the document's page box.
	var isBare: Bool { name == nil && !first && side == nil && !unsupported }

	/// Page-selector specificity: a name outranks `:first`, which outranks `:left` / `:right`.
	var specificity: Int { (name == nil ? 0 : 100) + (first ? 10 : 0) + (side == nil ? 0 : 1) }

	/// Whether the rule applies to page `pageIndex`, which sits on the named
	/// page `pageName` (`nil` for the default page).
	func matches(pageIndex: Int, pageName: String? = nil) -> Bool {
		if unsupported { return false }
		if let name, name != pageName { return false }
		if first, pageIndex != 0 { return false }
		if let side {
			let isRightPage = pageIndex.isMultiple(of: 2) // page 1 (index 0) is recto/right
			if (side == "right") != isRightPage { return false }
		}
		return true
	}
}

/// One `@page` rule's margin-box declarations, keyed by box name, plus the
/// selector that decides which pages it applies to.
struct PageRule {
	let selector: PageSelector
	let marginBoxes: [MarginBoxArea: [Declaration]]
}

/// A margin box resolved for a specific page: literal display text (counters
/// already substituted) and the style to paint it with.
struct ResolvedMarginBox {
	let area: MarginBoxArea
	let text: String
	let style: ComputedStyle
}

// MARK: - Parsing

/// Collect every `@page` rule's margin-box declarations across `sheets`.
/// Rules with no margin boxes (only `size`/`margin`) are skipped — those are
/// handled separately for page geometry.
func parsePageRules(_ sheets: [String], matchesGroup: ((String, String) -> Bool)? = nil) -> [PageRule] {
	var rules: [PageRule] = []
	func visit(_ nodes: [CSSNode]) {
		for node in nodes {
			guard case .atRule(let atRule) = node, let content = atRule.content else { continue }
			if ["media", "supports"].contains(atRule.lowerAtKeyword) {
				if matchesGroup?(atRule.lowerAtKeyword, marginBoxConditionText(atRule.prelude)) == true {
					visit(parseBlocksContents(content, skipComments: true, skipWhitespace: true))
				}
				continue
			}
			guard atRule.lowerAtKeyword == "page" else { continue }
			var marginBoxes: [MarginBoxArea: [Declaration]] = [:]
			for child in parseBlocksContents(content, skipComments: true, skipWhitespace: true) {
				guard case .atRule(let nested) = child,
				      let area = MarginBoxArea(rawValue: nested.lowerAtKeyword),
				      let nestedContent = nested.content else { continue }
				marginBoxes[area, default: []].append(contentsOf: parseDeclarations(nestedContent))
			}
			guard !marginBoxes.isEmpty else { continue }
			rules.append(PageRule(selector: parsePageSelector(atRule.prelude), marginBoxes: marginBoxes))
		}
	}
	for sheet in sheets { visit(parseStylesheet(sheet, skipComments: true, skipWhitespace: true)) }
	return rules
}

/// Serialize grouping conditions for evaluation by the browser. Escaping each
/// scalar in unsafe names and strings preserves token boundaries and quoted values.
private func marginBoxConditionText(_ values: [ComponentValue]) -> String {
	func escaped(_ value: String) -> String {
		value.unicodeScalars.map { "\\" + String($0.value, radix: 16) + " " }.joined()
	}
	return values.map { value in
		switch value.token {
		case .whitespace: return " "
		case .comment: return "/**/"
		case .literal(let text): return text
		case .ident(let text):
			return text.unicodeScalars.allSatisfy { (97...122).contains($0.value) || (65...90).contains($0.value) || $0 == "-" } ? text : escaped(text)
		case .atKeyword(let text): return "@" + escaped(text)
		case .hash(let text, _): return "#" + escaped(text)
		case .string(let text): return "\"" + escaped(text) + "\""
		case .url(let text): return "url(\"" + escaped(text) + "\")"
		case .number(_, _, let text): return text
		case .percentage(_, _, let text): return text + "%"
		case .dimension(_, _, let text, let unit): return text + escaped(unit)
		case .parentheses(let content): return "(" + marginBoxConditionText(content) + ")"
		case .squareBrackets(let content): return "[" + marginBoxConditionText(content) + "]"
		case .curlyBrackets(let content): return "{" + marginBoxConditionText(content) + "}"
		case .function(let name, let arguments): return escaped(name) + "(" + marginBoxConditionText(arguments) + ")"
		case .unicodeRange(let start, let end): return "U+" + String(start, radix: 16) + "-" + String(end, radix: 16)
		case .error: return "\u{FFFD}"
		}
	}.joined()
}

func parsePageSelector(_ prelude: [ComponentValue]) -> PageSelector {
	var selector = PageSelector()
	let tokens = prelude.filter { !$0.isWhitespaceOrComment }
	var index = 0
	while index < tokens.count {
		if tokens[index].isLiteral(":"), index + 1 < tokens.count, case .ident(let ident) = tokens[index + 1].token {
			switch ident.lowercased() {
			case "first": selector.first = true
			case "left", "right": selector.side = ident.lowercased()
			default: selector.unsupported = true // e.g. :blank
			}
			index += 2
		} else if index == 0, case .ident(let ident) = tokens[index].token {
			selector.name = ident
			index += 1
		} else {
			selector.unsupported = true
			index += 1
		}
	}
	return selector
}

/// One piece of a margin box's `content` value.
private enum ContentPart {
	case literal(String)
	case pageCounter(style: ListStyleType)
	case pagesCounter(style: ListStyleType)
	case runningString(name: String)
}

/// Parse a `content` value into literal/counter parts. `normal`/`none` (the
/// default — no box is generated) and unparseable values both yield `[]`.
private func parseContentValue(_ value: [ComponentValue]) -> [ContentPart] {
	let tokens = value.filter { !$0.isWhitespaceOrComment }
	guard !tokens.isEmpty else { return [] }
	if tokens.count == 1, case .ident(let ident) = tokens[0].token, ["normal", "none"].contains(ident.lowercased()) {
		return []
	}

	var parts: [ContentPart] = []
	for token in tokens {
		switch token.token {
		case .string(let string):
			parts.append(.literal(string))
		case .function(let name, let arguments) where name.lowercased() == "string":
			// `string(name)`: the caller-supplied running string for the page (`RenderOptions.pageStrings`).
			guard let first = arguments.first(where: { !$0.isWhitespaceOrComment }), case .ident(let stringName) = first.token else { continue }
			parts.append(.runningString(name: stringName))
		case .function(let name, let arguments) where name.lowercased() == "counter":
			let args = arguments.filter { !$0.isWhitespaceOrComment && !$0.isLiteral(",") }
			guard let first = args.first, case .ident(let counterName) = first.token else { continue }
			var style = ListStyleType.decimal
			if args.count > 1, case .ident(let styleName) = args[1].token, let parsed = ListStyleType(rawValue: styleName.lowercased()) {
				style = parsed
			}
			switch counterName.lowercased() {
			case "page": parts.append(.pageCounter(style: style))
			case "pages": parts.append(.pagesCounter(style: style))
			default: break // other named counters aren't tracked by this engine
			}
		default:
			break // attr(), url(), quotes, etc. — not supported
		}
	}
	return parts
}

private func renderedText(_ parts: [ContentPart], pageIndex: Int, totalPages: Int, strings: [String: [String]]) -> String {
	parts.map { part in
		switch part {
		case .literal(let string): return string
		case .pageCounter(let style): return BoxTreeBuilder.formatOrdinal(pageIndex + 1, as: style)
		case .pagesCounter(let style): return BoxTreeBuilder.formatOrdinal(totalPages, as: style)
		case .runningString(let name):
			// Pages past the end of the list keep the last entry.
			guard let values = strings[name], !values.isEmpty else { return "" }
			return values[min(pageIndex, values.count - 1)]
		}
	}.joined()
}

// MARK: - Resolution

/// The rules that apply to page `pageIndex` (0-based) on the named page `pageName`, in cascade order.
private func matchingRules(_ rules: [PageRule], pageIndex: Int, pageName: String?) -> [PageRule] {
	// Stable sort: ascending specificity, source order within equal specificity, so later wins.
	rules.filter { $0.selector.matches(pageIndex: pageIndex, pageName: pageName) }
		.enumerated().sorted { ($0.element.selector.specificity, $0.offset) < ($1.element.selector.specificity, $1.offset) }
		.map(\.element)
}

/// Resolve every margin box that applies to page `pageIndex` (0-based), given
/// the final page count. Declarations from every matching rule are merged per
/// box, in source order, so an unqualified base rule and a later `:first`
/// override can each set only the properties they care about (e.g. `:first`
/// clearing `content` while the base rule's `font-size` still applies).
func resolveMarginBoxes(_ rules: [PageRule], pageIndex: Int, totalPages: Int, rootStyle: ComputedStyle, rootFontSize: Double,
                        pageName: String? = nil, strings: [String: [String]] = [:], defaults: [PageRule] = []) -> [ResolvedMarginBox] {
	// Generated defaults are a lower-priority source, even with side selectors.
	let matching = matchingRules(defaults, pageIndex: pageIndex, pageName: pageName)
		+ matchingRules(rules, pageIndex: pageIndex, pageName: pageName)
	guard !matching.isEmpty else { return [] }

	var result: [ResolvedMarginBox] = []
	for area in MarginBoxArea.allCases {
		let ordered = matching.flatMap { $0.marginBoxes[area] ?? [] }
		// Importance outranks specificity; retain the stable rule/declaration
		// order within each group, including before shorthand expansion.
		let declarations = ordered.filter { !$0.important } + ordered.filter(\.important)
		guard let contentDeclaration = declarations.last(where: { $0.lowerName == "content" }) else { continue }
		let parts = parseContentValue(contentDeclaration.value)
		guard !parts.isEmpty else { continue }
		let text = renderedText(parts, pageIndex: pageIndex, totalPages: totalPages, strings: strings)
		guard !text.isEmpty else { continue }

		// The box's own parent for inheritance: the document root's style (per
		// spec, margin boxes inherit from the page context, not the element
		// under the cursor), with its position's implied alignment as the
		// default `text-align` — an explicit `text-align` in the rule still wins.
		var parent = rootStyle
		parent.textAlign = area.impliedTextAlign
		let style = applyDeclarations(declarations.filter { $0.lowerName != "content" }, inheriting: parent, rootFontSize: rootFontSize)
		result.append(ResolvedMarginBox(area: area, text: text, style: style))
	}
	return result
}

// MARK: - Typography for other renderers

/// The font and color an author's `@page` margin boxes ask for, for a renderer that
/// draws its own running heads and page numbers (the CLI's WebKit engine).
package struct MarginBoxTypography {
	package struct Style: Equatable {
		/// The `font-family` list, empty when the author set none.
		package var families: [String] = []
		package var pointSize = 9.0
		package var isItalic = false
		package var isBold = false
		/// sRGB components, `nil` when the author set no color.
		package var color: RGBA?

		package init() {}
	}

	private let rules: [PageRule]
	private let rootFontSize: Double

	/// The grouping conditions in source order, including nested groups.
	/// The caller evaluates these with WebKit's print media and CSS.supports.
	package static func groupingConditions(css: String) -> [[String]] {
		var conditions: [[String]] = []
		_ = parsePageRules([css]) { kind, text in
			conditions.append([kind, text])
			return true
		}
		return conditions
	}

	package init(css: String? = nil, rootFontSize: Double = ComputedStyle.initial.fontSize, matchingGroups: [[String]] = []) {
		rules = css.map { sheet in
			parsePageRules([sheet]) { kind, text in matchingGroups.contains([kind, text]) }
		} ?? []
		self.rootFontSize = rootFontSize
	}

	/// The style of `area` on page `pageIndex` (0-based); what the author left out keeps `Style`'s defaults.
	package func style(for area: MarginBoxArea, pageIndex: Int, pageName: String? = nil) -> Style {
		var style = Style()
		let declarations = matchingRules(rules, pageIndex: pageIndex, pageName: pageName).flatMap { $0.marginBoxes[area] ?? [] }
		guard !declarations.isEmpty else { return style }
		let pointsPerPixel = 0.75
		var parent = ComputedStyle.initial
		parent.fontFamily = []
		parent.fontSize = style.pointSize / pointsPerPixel
		// No CSS color has a negative component, so an unchanged value means none was set.
		let unset = RGBA(-1, -1, -1, 1)
		parent.color = unset
		let ranked = declarations.filter { !$0.important } + declarations.filter(\.important)
		let computed = applyDeclarations(ranked, inheriting: parent, rootFontSize: rootFontSize)
		style.families = computed.fontFamily
		style.pointSize = computed.fontSize * pointsPerPixel
		style.isItalic = computed.fontStyle != .normal
		style.isBold = computed.fontWeight > 500
		style.color = computed.color == unset ? nil : computed.color
		return style
	}
}
