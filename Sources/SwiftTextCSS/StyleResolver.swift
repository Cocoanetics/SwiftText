//  StyleResolver.swift
//  SwiftTextCSS
//
//  The cascade: collect matching declarations from the user-agent and author
//  origins plus inline styles, resolve them by origin/importance/specificity/
//  order, and compute a typed `ComputedStyle`. Shorthands are expanded to
//  longhands before cascading, matching the CSS model.

import Foundation

/// A cascade origin (the user origin is not modeled).
public enum Origin: Sendable {
	case userAgent
	case author
}

/// A single selector paired with the declarations to apply when it matches.
struct CompiledRule {
	let selector: ComplexSelector
	let declarations: [Declaration]
	let origin: Origin
}

/// Compile a CSS string into matchable rules, skipping anything unparseable.
func compileRules(_ css: String, origin: Origin) -> [CompiledRule] {
	var rules: [CompiledRule] = []
	func append(_ nodes: [CSSNode]) {
		for node in nodes {
			switch node {
			case .qualifiedRule(let qualified):
				guard let selectors = parseSelectorList(qualified.prelude) else { continue }
				let declarations = parseDeclarations(qualified.content)
				guard !declarations.isEmpty else { continue }
				for selector in selectors {
					rules.append(CompiledRule(selector: selector, declarations: declarations, origin: origin))
				}
			case .atRule(let atRule) where atRule.lowerAtKeyword == "media":
				guard matchesPrintMedium(atRule.prelude), let content = atRule.content else { continue }
				append(parseBlocksContents(content, skipComments: true, skipWhitespace: true))
			default:
				continue
			}
		}
	}
	append(parseStylesheet(css, skipComments: true, skipWhitespace: true))
	return rules
}

/// Whether a comma-separated media query list contains a query matching print.
/// Media features are intentionally unsupported for now and therefore do not
/// match, rather than being applied in an unknown environment.
private func matchesPrintMedium(_ prelude: [ComponentValue]) -> Bool {
	var queries: [[ComponentValue]] = [[]]
	for token in prelude where !token.isWhitespaceOrComment {
		if token.isLiteral(",") {
			queries.append([])
		} else {
			queries[queries.count - 1].append(token)
		}
	}

	return queries.contains { query in
		let words = query.compactMap(\.identLowerValue)
		guard words.count == query.count else { return false }

		let negated: Bool
		let medium: String
		switch words.count {
		case 1:
			negated = false
			medium = words[0]
		case 2 where words[0] == "only" || words[0] == "not":
			negated = words[0] == "not"
			medium = words[1]
		default:
			return false
		}

		guard medium == "print" || medium == "screen" || medium == "all" else { return false }
		let matches = medium == "print" || medium == "all"
		return negated ? !matches : matches
	}
}

/// Resolves computed styles for elements given author stylesheets.
public final class StyleResolver {
	private let uaRules: [CompiledRule]
	private let authorRules: [CompiledRule]

	public init(authorStyleSheets: [String] = []) {
		uaRules = compileRules(userAgentCSS, origin: .userAgent)
		authorRules = authorStyleSheets.flatMap { compileRules($0, origin: .author) }
	}

	/// Compute the style of `element`, inheriting from `parent`.
	public func style(for element: SelectorElement, inheriting parent: ComputedStyle, rootFontSize: Double) -> ComputedStyle {
		var style = ComputedStyle.inheriting(from: parent)
		let (winners, winnerKeys) = cascade(for: element)

		// font-size first: em/ex units in other properties resolve against it.
		if let value = winners["font-size"] {
			applyLonghand("font-size", value, to: &style, parent: parent, rootFontSize: rootFontSize)
		}
		// color next: `currentColor` in other properties resolves to it.
		if let value = winners["color"] {
			applyLonghand("color", value, to: &style, parent: parent, rootFontSize: rootFontSize)
		}
		// Initial border color is the element's own `currentColor`.
		style.borderColor = Edges(style.color)

		for (name, value) in winners where name != "font-size" && name != "color" {
			applyLonghand(name, value, to: &style, parent: parent, rootFontSize: rootFontSize)
		}
		// Logical inline padding/margin map to physical edges only now, against the
		// element's final `direction` (block flow is horizontal, so the inline axis
		// is left↔right): inline-start is left in LTR, right in RTL.
		applyLogicalInline(winners, keys: winnerKeys, to: &style, rootFontSize: rootFontSize)
		adjustStyle(&style, for: element)
		// A decoration does not reach into an inline-block (CSS 2.1 §16.3.1): the
		// button inside a link is not underlined unless it asks for that itself.
		if style.display == .inlineBlock, winners["text-decoration"] == nil, winners["text-decoration-line"] == nil {
			style.underline = false
			style.lineThrough = false
		}
		return style
	}

	/// Resolve `padding/margin-inline-start/-end` to physical left/right edges.
	/// A logical property and the physical one it maps to set the same edge, so
	/// whichever the cascade ranks later wins.
	private func applyLogicalInline(_ winners: [String: [ComponentValue]], keys: [String: CascadeKey],
	                                to style: inout ComputedStyle, rootFontSize: Double) {
		let rtl = style.direction == .rtl
		let startEdge = rtl ? "right" : "left"
		let endEdge = rtl ? "left" : "right"
		func winning(_ logical: String, over physical: String) -> Length? {
			guard let value = winners[logical], let key = keys[logical] else { return nil }
			if let physicalKey = keys[physical], key.precedes(physicalKey) { return nil }
			return parseLength(value, fontSize: style.fontSize, rootFontSize: rootFontSize)
		}
		if let l = winning("padding-inline-start", over: "padding-\(startEdge)"), l != .auto {
			setEdge(&style.padding, "padding-\(startEdge)", l)
		}
		if let l = winning("padding-inline-end", over: "padding-\(endEdge)"), l != .auto {
			setEdge(&style.padding, "padding-\(endEdge)", l)
		}
		if let l = winning("margin-inline-start", over: "margin-\(startEdge)") {
			setEdge(&style.margin, "margin-\(startEdge)", l)
		}
		if let l = winning("margin-inline-end", over: "margin-\(endEdge)") {
			setEdge(&style.margin, "margin-\(endEdge)", l)
		}
	}

	// MARK: - Cascade

	/// Where a declaration ranks in the cascade: a later key wins.
	struct CascadeKey {
		let level: Int
		let specificity: Specificity
		let order: Int

		func precedes(_ other: CascadeKey) -> Bool {
			level < other.level || (level == other.level
				&& (specificity < other.specificity || (specificity == other.specificity && order < other.order)))
		}
	}

	/// The winning value of every property, and where each winner ranks.
	private func cascade(for element: SelectorElement) -> ([String: [ComponentValue]], [String: CascadeKey]) {
		var winnerKey: [String: CascadeKey] = [:]
		var winnerValue: [String: [ComponentValue]] = [:]
		var order = 0

		func consider(name: String, value: [ComponentValue], level: Int, specificity: Specificity) {
			let key = CascadeKey(level: level, specificity: specificity, order: order)
			order += 1
			if let existing = winnerKey[name] {
				if !key.precedes(existing) {
					winnerKey[name] = key
					winnerValue[name] = value
				}
			} else {
				winnerKey[name] = key
				winnerValue[name] = value
			}
		}

		func considerRules(_ rules: [CompiledRule]) {
			for rule in rules where rule.selector.matches(element) {
				for declaration in rule.declarations {
					for longhand in expand(declaration) {
						consider(name: longhand.name, value: longhand.value,
						         level: cascadeLevel(rule.origin, important: declaration.important, inline: false),
						         specificity: rule.selector.specificity)
					}
				}
			}
		}

		considerRules(uaRules)
		// Presentational hints count as author rules of zero specificity that
		// precede the style sheets, so CSS for the same property beats them.
		for declaration in presentationalHints(for: element) {
			for longhand in expand(declaration) {
				consider(name: longhand.name, value: longhand.value,
				         level: cascadeLevel(.author, important: false, inline: false),
				         specificity: .zero)
			}
		}
		considerRules(authorRules)

		if let inlineStyle = element.attributeValue("style") {
			for declaration in parseDeclarations(inlineStyle: inlineStyle) {
				for longhand in expand(declaration) {
					consider(name: longhand.name, value: longhand.value,
					         level: cascadeLevel(.author, important: declaration.important, inline: true),
					         specificity: .zero)
				}
			}
		}

		return (winnerValue, winnerKey)
	}

	private func cascadeLevel(_ origin: Origin, important: Bool, inline: Bool) -> Int {
		if inline { return important ? 4 : 2 }
		switch (origin, important) {
		case (.userAgent, false): return 0
		case (.author, false): return 1
		case (.author, true): return 3
		case (.userAgent, true): return 5
		}
	}
}

/// Resolve a flat declaration list (no selector cascade — the last declared
/// longhand wins) against a `ComputedStyle` that inherits from `parent`.
///
/// Used where a style is needed without an element to cascade for, e.g. CSS
/// Paged Media `@page` margin boxes (running headers/footers, page numbers).
public func applyDeclarations(_ declarations: [Declaration], inheriting parent: ComputedStyle, rootFontSize: Double) -> ComputedStyle {
	var style = ComputedStyle.inheriting(from: parent)
	var winners: [String: [ComponentValue]] = [:]
	for declaration in declarations {
		for longhand in expand(declaration) {
			winners[longhand.name] = longhand.value
		}
	}

	// font-size first: em/ex units in other properties resolve against it.
	if let value = winners["font-size"] {
		applyLonghand("font-size", value, to: &style, parent: parent, rootFontSize: rootFontSize)
	}
	// color next: `currentColor` in other properties resolves to it.
	if let value = winners["color"] {
		applyLonghand("color", value, to: &style, parent: parent, rootFontSize: rootFontSize)
	}
	style.borderColor = Edges(style.color)

	for (name, value) in winners where name != "font-size" && name != "color" {
		applyLonghand(name, value, to: &style, parent: parent, rootFontSize: rootFontSize)
	}
	return style
}

// MARK: - Shorthand expansion

private func significant(_ value: [ComponentValue]) -> [ComponentValue] {
	value.filter { !$0.isWhitespaceOrComment }
}

/// Expand a declaration into longhand `(name, value)` pairs.
private func expand(_ declaration: Declaration) -> [(name: String, value: [ComponentValue])] {
	let name = declaration.lowerName
	let value = declaration.value
	switch name {
	case "list-style":
		return expandListStyle(value)
	case "margin", "padding":
		return expandBox(prefix: name, value: value)
	case "padding-inline", "margin-inline":
		// One value sets both edges, two set start then end.
		let values = significant(value).map { [$0] }
		guard values.count == 1 || values.count == 2 else { return [] }
		return [("\(name)-start", values[0]), ("\(name)-end", values[values.count - 1])]
	case "border-radius":
		// One radius for all corners: the first value. Per-corner and elliptical
		// radii (`a b c d`, `a / b`) round every corner by that first value.
		guard let first = significant(value).first else { return [] }
		return [("border-radius", [first])]
	case "border-width", "border-style", "border-color":
		let suffix = String(name.dropFirst("border-".count)) // width/style/color
		return expandBox(prefix: "border", suffix: "-" + suffix, value: value)
	case "border", "border-top", "border-right", "border-bottom", "border-left":
		return expandBorder(name: name, value: value)
	case "page-break-before", "page-break-after", "page-break-inside":
		// Fold the legacy spelling onto the modern property so both compete for a
		// single cascade slot. Keyed separately they would each survive as a
		// winner and be applied in dictionary order, letting a lower-priority
		// declaration overwrite a higher-priority one at random. This is a pure
		// rename — `parseBreak` accepts the legacy `always` keyword too.
		return [(String(name.dropFirst("page-".count)), value)]
	case "font-variant":
		// Of the shorthand only the caps part is used; like any shorthand it
		// resets that longhand to `normal` when it names no caps value.
		let caps = significant(value).first { token in
			if case .ident(let ident) = token.token { return parseFontVariantCaps(ident) != nil }
			return false
		}
		if let caps { return [("font-variant-caps", [caps])] }
		return [("font-variant-caps", globalKeyword(value) != nil ? value : [keyword("normal")])]
	case "-webkit-hyphens":
		// Share the cascade slot of the unprefixed `hyphens`.
		return [("hyphens", value)]
	case "word-wrap":
		// `word-wrap` is the legacy alias of `overflow-wrap`; fold both spellings
		// into one cascade slot so specificity and source order decide normally.
		return [("overflow-wrap", value)]
	case "background":
		// Minimal: only the color longhand is supported. Like every shorthand,
		// `background` resets the longhands it omits, so `background: none`
		// clears an earlier color (e.g. the UA's inline-code chip) to transparent.
		if globalKeyword(value) != nil {
			return [("background-color", value)]
		}
		let tokens = significant(value)
		if let color = tokens.first(where: { parseColor($0) != nil }) {
			return [("background-color", [color])]
		}
		// Reset only when every token is a recognised non-color component. A
		// color syntax `parseColor` lacks (`rgb(0 0 0 / 50%)`, `oklch()`, `var()`)
		// drops the declaration instead, keeping an earlier fallback color.
		guard !tokens.isEmpty, tokens.allSatisfy(isNonColorBackgroundToken) else { return [] }
		return [("background-color", [keyword("transparent")])]
	default:
		return [(name, value)]
	}
}

/// Expand all list longhands before cascading, including resets for omitted
/// components. Position and image are retained even though layout only uses type.
func expandListStyle(_ value: [ComponentValue]) -> [(name: String, value: [ComponentValue])] {
	let names = ["list-style-type", "list-style-position", "list-style-image"]
	if globalKeyword(value) != nil { return names.map { ($0, value) } }
	let tokens = significant(value)
	guard !tokens.isEmpty else { return [] }
	var type: ComponentValue?
	var position: ComponentValue?
	var image: ComponentValue?
	var noneCount = 0
	for token in tokens {
		switch token.token {
		case .ident(let ident):
			let name = ident.asciiLowercased
			if name == "none" {
				noneCount += 1
			} else if name == "inside" || name == "outside" {
				guard position == nil else { return [] }
				position = token
			} else {
				guard type == nil, parseListStyleType(name) != nil else { return [] }
				type = token
			}
		case .url:
			guard image == nil else { return [] }
			image = token
		case .function(let name, _) where backgroundImageFunctions.contains(name.asciiLowercased):
			guard image == nil else { return [] }
			image = token
		default: return []
		}
	}
	// A lone `none` sets both type and image; alongside either component it
	// supplies only the other one. Two `none`s explicitly supply both.
	if noneCount > 0 {
		guard noneCount <= 2, type == nil || image == nil,
		      noneCount == 1 || (type == nil && image == nil) else { return [] }
		if type == nil { type = keyword("none") }
		if image == nil { image = keyword("none") }
	}
	return [(names[0], [type ?? keyword("disc")]),
	        (names[1], [position ?? keyword("outside")]),
	        (names[2], [image ?? keyword("none")])]
}

/// Expand a 1–4 value box shorthand (margin/padding/border-*) into edges.
private func expandBox(prefix: String, suffix: String = "", value: [ComponentValue]) -> [(name: String, value: [ComponentValue])] {
	let values = significant(value).map { [$0] }
	guard !values.isEmpty, values.count <= 4 else { return [] }
	let top: [ComponentValue], right: [ComponentValue], bottom: [ComponentValue], left: [ComponentValue]
	switch values.count {
	case 1: top = values[0]; right = values[0]; bottom = values[0]; left = values[0]
	case 2: top = values[0]; bottom = values[0]; right = values[1]; left = values[1]
	case 3: top = values[0]; right = values[1]; left = values[1]; bottom = values[2]
	default: top = values[0]; right = values[1]; bottom = values[2]; left = values[3]
	}
	return [
		("\(prefix)-top\(suffix)", top),
		("\(prefix)-right\(suffix)", right),
		("\(prefix)-bottom\(suffix)", bottom),
		("\(prefix)-left\(suffix)", left)
	]
}

/// Expand `border`/`border-<side>` into per-edge width/style/color longhands.
private func expandBorder(name: String, value: [ComponentValue]) -> [(name: String, value: [ComponentValue])] {
	let sides: [String]
	if name == "border" {
		sides = ["top", "right", "bottom", "left"]
	} else {
		sides = [String(name.dropFirst("border-".count))]
	}

	var width: ComponentValue?
	var style: ComponentValue?
	var color: ComponentValue?
	for token in significant(value) {
		if case .ident(let ident) = token.token, BorderStyle(rawValue: ident.asciiLowercased) != nil {
			style = token
		} else if isBorderWidthToken(token) {
			width = token
		} else if parseColor(token) != nil {
			color = token
		}
	}

	var result: [(name: String, value: [ComponentValue])] = []
	for side in sides {
		// A border shorthand resets all three longhands, even when a subvalue is
		// omitted: width → medium, style → none, color → currentColor. Emitting
		// the omitted color is essential so a prior `border-color` winner does not
		// survive (e.g. `border-color: red; border: 1px solid` is the element color).
		result.append(("border-\(side)-width", width.map { [$0] } ?? [keyword("medium")]))
		result.append(("border-\(side)-style", style.map { [$0] } ?? [keyword("none")]))
		result.append(("border-\(side)-color", color.map { [$0] } ?? [keyword("currentcolor")]))
	}
	return result
}

private func isBorderWidthToken(_ token: ComponentValue) -> Bool {
	switch token.token {
	case .dimension, .number:
		return true
	case .ident(let name):
		return ["thin", "medium", "thick"].contains(name.asciiLowercased)
	default:
		return false
	}
}

private let backgroundKeywords: Set<String> = [
	"none", "auto", "cover", "contain",
	"repeat", "repeat-x", "repeat-y", "no-repeat", "space", "round",
	"left", "right", "top", "bottom", "center",
	"scroll", "fixed", "local",
	"border-box", "padding-box", "content-box", "text"
]

private let backgroundImageFunctions: Set<String> = [
	"url", "image", "image-set", "-webkit-image-set", "cross-fade", "element",
	"linear-gradient", "radial-gradient", "conic-gradient",
	"repeating-linear-gradient", "repeating-radial-gradient", "repeating-conic-gradient"
]

/// Whether `token` is a `background` shorthand component other than a color:
/// an image, a position/size length, or a repeat/attachment/box keyword.
private func isNonColorBackgroundToken(_ token: ComponentValue) -> Bool {
	switch token.token {
	case .ident(let name):
		return backgroundKeywords.contains(name.asciiLowercased)
	case .function(let name, _):
		return backgroundImageFunctions.contains(name.asciiLowercased)
	case .url, .number, .percentage, .dimension:
		return true
	case .literal(let literal):
		return literal == "/" || literal == ","
	default:
		return false
	}
}

private func keyword(_ name: String) -> ComponentValue {
	ComponentValue(position: SourcePosition(line: 1, column: 1), token: .ident(name))
}

// MARK: - Longhand application

// One branch per CSS longhand property — an inherently wide but linear dispatcher.
// swiftlint:disable:next cyclomatic_complexity
private func applyLonghand(_ name: String, _ value: [ComponentValue], to style: inout ComputedStyle, parent: ComputedStyle, rootFontSize: Double) {
	if let global = globalKeyword(value) {
		applyGlobal(name, global, to: &style, parent: parent)
		return
	}
	let fontSize = style.fontSize

	switch name {
	case "display":
		if let display = parseDisplay(value) { style.display = display }
	case "color":
		if let color = resolveColor(value, current: parent.color) { style.color = color }
	case "background-color":
		if let token = significant(value).first {
			switch parseColor(token) {
			case .rgba(let rgba): style.backgroundColor = rgba.alpha == 0 ? nil : rgba
			case .currentColor: style.backgroundColor = style.color
			case nil: break
			}
		}
	case "font-family":
		if let families = parseFontFamily(value) { style.fontFamily = families }
	case "font-size":
		if let size = parseFontSize(value, parentFontSize: parent.fontSize, rootFontSize: rootFontSize) { style.fontSize = size }
	case "font-style":
		if let token = significant(value).first, case .ident(let ident) = token.token, let fontStyle = FontStyle(rawValue: ident.asciiLowercased) {
			style.fontStyle = fontStyle
		}
	case "font-weight":
		if let weight = parseFontWeight(value, parent: parent) { style.fontWeight = weight }
	case "font-variant-caps":
		if let token = significant(value).first, case .ident(let ident) = token.token,
		   let caps = parseFontVariantCaps(ident) { style.fontVariantCaps = caps }
	case "border-radius":
		if let radius = parseLength(value, fontSize: fontSize, rootFontSize: rootFontSize), radius != .auto {
			style.borderRadius = radius
		}
	case "line-height":
		if let lineHeight = parseLineHeight(value, fontSize: fontSize, rootFontSize: rootFontSize) { style.lineHeight = lineHeight }
	case "text-align":
		if let token = significant(value).first, case .ident(let ident) = token.token, let align = TextAlign(rawValue: ident.asciiLowercased) {
			style.textAlign = align
		}
	case "white-space":
		if let whiteSpace = parseWhiteSpace(value) { style.whiteSpace = whiteSpace }
	case "overflow-wrap":
		if let wrap = parseOverflowWrap(value) { style.overflowWrap = wrap }
	case "hyphens":
		if let token = significant(value).first, case .ident(let ident) = token.token,
		   let hyphens = Hyphens(rawValue: ident.asciiLowercased) { style.hyphens = hyphens }
	case "word-break":
		if let wordBreak = parseWordBreak(value) { style.wordBreak = wordBreak }
	case "text-decoration", "text-decoration-line":
		var underline = false
		var lineThrough = false
		for token in significant(value) {
			if case .ident(let ident) = token.token {
				switch ident.asciiLowercased {
				case "underline": underline = true
				case "line-through": lineThrough = true
				default: break // none, overline, blink, or color/style — ignored
				}
			}
		}
		style.underline = underline
		style.lineThrough = lineThrough
	case "letter-spacing":
		if let token = significant(value).first {
			if case .ident(let ident) = token.token, ident.asciiLowercased == "normal" {
				style.letterSpacing = 0
			} else if let length = parseLength([token], fontSize: fontSize, rootFontSize: rootFontSize), case .px(let pixels) = length {
				style.letterSpacing = pixels
			}
		}
	case "word-spacing":
		if let token = significant(value).first {
			if case .ident(let ident) = token.token, ident.asciiLowercased == "normal" {
				style.wordSpacing = 0
			} else if let length = parseLength([token], fontSize: fontSize, rootFontSize: rootFontSize), case .px(let pixels) = length {
				style.wordSpacing = pixels
			}
		}
	// The `page-break-*` aliases are folded onto these names during expansion.
	case "break-before":
		if let value = parseBreak(value, inside: false) { style.breakBefore = value }
	case "break-after":
		if let value = parseBreak(value, inside: false) { style.breakAfter = value }
	case "break-inside":
		if let value = parseBreak(value, inside: true) { style.breakInside = value }
	case "page":
		if let token = significant(value).first, case .ident(let ident) = token.token {
			style.page = ident.asciiLowercased == "auto" ? nil : ident
		}
	case "list-style-type":
		if let token = significant(value).first, case .ident(let ident) = token.token,
		   let type = parseListStyleType(ident.asciiLowercased) {
			style.listStyleType = type
		}
	case "text-indent":
		if let length = parseLength(value, fontSize: fontSize, rootFontSize: rootFontSize), case .px(let pixels) = length {
			style.textIndent = pixels
		}
	case "vertical-align":
		if let token = significant(value).first, case .ident(let ident) = token.token,
		   let align = VerticalAlign(rawValue: ident.asciiLowercased) {
			style.verticalAlign = align
		}
	case "border-collapse":
		if let token = significant(value).first, case .ident(let ident) = token.token,
		   let collapse = BorderCollapse(rawValue: ident.asciiLowercased) {
			style.borderCollapse = collapse
		}
	case "border-spacing":
		if let spacing = parseBorderSpacing(value, fontSize: fontSize, rootFontSize: rootFontSize) {
			style.borderSpacing = spacing
		}
	case "direction":
		if let token = significant(value).first, case .ident(let ident) = token.token,
		   let direction = Direction(rawValue: ident.asciiLowercased) {
			style.direction = direction
		}
	case "width":
		if let length = parseLength(value, fontSize: fontSize, rootFontSize: rootFontSize) { style.width = length }
	case "min-width":
		if let length = parseLength(value, fontSize: fontSize, rootFontSize: rootFontSize) { style.minWidth = length }
	case "max-width":
		if let token = significant(value).first, case .ident(let ident) = token.token,
		   ident.asciiLowercased == "none" {
			style.maxWidth = nil
		} else if let length = parseLength(value, fontSize: fontSize, rootFontSize: rootFontSize), length != .auto {
			style.maxWidth = length
		}
	case "height":
		if let length = parseLength(value, fontSize: fontSize, rootFontSize: rootFontSize) { style.height = length }
	case "margin-top", "margin-right", "margin-bottom", "margin-left":
		if let length = parseLength(value, fontSize: fontSize, rootFontSize: rootFontSize) { setEdge(&style.margin, name, length) }
	case "padding-top", "padding-right", "padding-bottom", "padding-left":
		// padding cannot be `auto`; ignore that case.
		if let length = parseLength(value, fontSize: fontSize, rootFontSize: rootFontSize), length != .auto {
			setEdge(&style.padding, name, length)
		}
	case "border-top-width", "border-right-width", "border-bottom-width", "border-left-width":
		if let pixels = parseBorderWidth(value, fontSize: fontSize, rootFontSize: rootFontSize) { setEdge(&style.borderWidth, name, pixels) }
	case "border-top-style", "border-right-style", "border-bottom-style", "border-left-style":
		if let token = significant(value).first, case .ident(let ident) = token.token, let borderStyle = BorderStyle(rawValue: ident.asciiLowercased) {
			setEdge(&style.borderStyle, name, borderStyle)
		}
	case "border-top-color", "border-right-color", "border-bottom-color", "border-left-color":
		if let token = significant(value).first {
			switch parseColor(token) {
			case .rgba(let rgba): setEdge(&style.borderColor, name, rgba)
			case .currentColor: setEdge(&style.borderColor, name, style.color)
			case nil: break
			}
		}
	default:
		break
	}
}

// MARK: - Global keywords

private func globalKeyword(_ value: [ComponentValue]) -> String? {
	let tokens = significant(value)
	guard tokens.count == 1, case .ident(let ident) = tokens[0].token else { return nil }
	let lowered = ident.asciiLowercased
	return ["inherit", "initial", "unset"].contains(lowered) ? lowered : nil
}

private let inheritedProperties: Set<String> = [
	"color", "font-family", "font-size", "font-style", "font-weight", "font-variant-caps",
	"line-height", "text-align", "white-space", "overflow-wrap", "word-break", "hyphens",
	"text-decoration", "text-decoration-line",
	"letter-spacing", "word-spacing",
	"list-style-type", "list-style-position", "list-style-image",
	"text-indent", "direction", "border-collapse", "border-spacing"
]

/// Parse a fragmentation keyword for `break-before` / `break-after` (and their
/// `page-break-*` aliases), or for `break-inside` when `inside` is true.
///
/// The two property families accept different keyword sets, so a value that is
/// only valid for the other one is rejected rather than silently coerced.
/// Column and region variants map onto their page equivalents — this renderer
/// has no columns or regions, and treating `avoid-column` as `avoid` is closer
/// to the author's intent than ignoring it.
private func parseBreak(_ value: [ComponentValue], inside: Bool) -> Break? {
	guard let token = significant(value).first, case .ident(let ident) = token.token else { return nil }
	switch ident.asciiLowercased {
	case "auto": return .auto
	case "avoid", "avoid-page", "avoid-column", "avoid-region": return .avoid
	// Forced-break keywords are meaningless on break-inside.
	case "page", "always", "all", "column":
		return inside ? nil : .page
	// `left`/`right` (and `verso`/`recto`, their left-to-right equivalents)
	// request a *specific* next page; the paginator inserts a blank page when
	// the parity is wrong.
	case "left", "verso": return inside ? nil : .left
	case "right", "recto": return inside ? nil : .right
	default: return nil
	}
}

/// Map a `font-variant-caps` keyword to the caps drawn. Petite capitals fall
/// back to small capitals, as CSS allows when a font has none; `unicase` and
/// `titling-caps` draw as `normal`.
private func parseFontVariantCaps(_ ident: String) -> FontVariantCaps? {
	switch ident.asciiLowercased {
	case "normal", "unicase", "titling-caps": return .normal
	case "small-caps", "petite-caps": return .smallCaps
	case "all-small-caps", "all-petite-caps": return .allSmallCaps
	default: return nil
	}
}

/// Map a CSS `list-style-type` keyword (including latin aliases) to the enum.
private func parseListStyleType(_ name: String) -> ListStyleType? {
	switch name {
	case "lower-latin": return .lowerAlpha
	case "upper-latin": return .upperAlpha
	default: return ListStyleType(rawValue: name)
	}
}

private func applyGlobal(_ name: String, _ keyword: String, to style: inout ComputedStyle, parent: ComputedStyle) {
	let inherits = inheritedProperties.contains(name)
	let source: ComputedStyle
	switch keyword {
	case "inherit": source = parent
	case "initial": source = .initial
	default: source = inherits ? parent : .initial // unset
	}
	copyLonghand(name, from: source, into: &style)
}

private func copyLonghand(_ name: String, from source: ComputedStyle, into style: inout ComputedStyle) {
	switch name {
	case "display": style.display = source.display
	case "color": style.color = source.color
	case "background-color": style.backgroundColor = source.backgroundColor
	case "font-family": style.fontFamily = source.fontFamily
	case "font-size": style.fontSize = source.fontSize
	case "font-style": style.fontStyle = source.fontStyle
	case "font-weight": style.fontWeight = source.fontWeight
	case "font-variant-caps": style.fontVariantCaps = source.fontVariantCaps
	case "line-height": style.lineHeight = source.lineHeight
	case "text-align": style.textAlign = source.textAlign
	case "white-space": style.whiteSpace = source.whiteSpace
	case "overflow-wrap": style.overflowWrap = source.overflowWrap
	case "word-break": style.wordBreak = source.wordBreak
	case "hyphens": style.hyphens = source.hyphens
	case "text-decoration", "text-decoration-line":
		style.underline = source.underline
		style.lineThrough = source.lineThrough
	case "letter-spacing": style.letterSpacing = source.letterSpacing
	case "word-spacing": style.wordSpacing = source.wordSpacing
	case "list-style-type": style.listStyleType = source.listStyleType
	case "text-indent": style.textIndent = source.textIndent
	case "vertical-align": style.verticalAlign = source.verticalAlign
	case "border-collapse": style.borderCollapse = source.borderCollapse
	case "border-spacing": style.borderSpacing = source.borderSpacing
	case "direction": style.direction = source.direction
	case "width": style.width = source.width
	case "min-width": style.minWidth = source.minWidth
	case "max-width": style.maxWidth = source.maxWidth
	case "height": style.height = source.height
	case "break-before": style.breakBefore = source.breakBefore
	case "break-after": style.breakAfter = source.breakAfter
	case "break-inside": style.breakInside = source.breakInside
	case "page": style.page = source.page
	case "margin-top", "margin-right", "margin-bottom", "margin-left": setEdge(&style.margin, name, edgeValue(source.margin, name))
	case "padding-top", "padding-right", "padding-bottom", "padding-left": setEdge(&style.padding, name, edgeValue(source.padding, name))
	case "border-top-width", "border-right-width", "border-bottom-width", "border-left-width": setEdge(&style.borderWidth, name, edgeValue(source.borderWidth, name))
	case "border-top-style", "border-right-style", "border-bottom-style", "border-left-style": setEdge(&style.borderStyle, name, edgeValue(source.borderStyle, name))
	case "border-top-color", "border-right-color", "border-bottom-color", "border-left-color": setEdge(&style.borderColor, name, edgeValue(source.borderColor, name))
	default: break
	}
}

// MARK: - Edge helpers

private func edgeIndex(_ name: String) -> Int {
	if name.contains("-top") { return 0 }
	if name.contains("-right") { return 1 }
	if name.contains("-bottom") { return 2 }
	return 3 // left
}

private func setEdge<Value>(_ edges: inout Edges<Value>, _ name: String, _ value: Value) {
	switch edgeIndex(name) {
	case 0: edges.top = value
	case 1: edges.right = value
	case 2: edges.bottom = value
	default: edges.left = value
	}
}

private func edgeValue<Value>(_ edges: Edges<Value>, _ name: String) -> Value {
	switch edgeIndex(name) {
	case 0: return edges.top
	case 1: return edges.right
	case 2: return edges.bottom
	default: return edges.left
	}
}

// MARK: - Value parsers

private func resolveColor(_ value: [ComponentValue], current: RGBA) -> RGBA? {
	guard let token = significant(value).first else { return nil }
	switch parseColor(token) {
	case .rgba(let rgba): return rgba
	case .currentColor: return current
	case nil: return nil
	}
}

private func parseDisplay(_ value: [ComponentValue]) -> Display? {
	guard let token = significant(value).first, case .ident(let ident) = token.token else { return nil }
	switch ident.asciiLowercased {
	case "none": return Display.none
	case "inline": return .inline
	case "block": return .block
	case "inline-block": return .inlineBlock
	case "list-item": return .listItem
	case "table": return .table
	case "table-row": return .tableRow
	case "table-cell": return .tableCell
	case "table-row-group": return .tableRowGroup
	case "table-header-group": return .tableHeaderGroup
	case "table-footer-group": return .tableFooterGroup
	case "table-column": return .tableColumn
	case "table-column-group": return .tableColumnGroup
	case "table-caption": return .tableCaption
	case "flex": return .flex
	case "inline-flex": return .inlineFlex
	case "grid": return .grid
	case "inline-grid": return .inlineGrid
	default: return .other(ident.asciiLowercased)
	}
}

private func parseWhiteSpace(_ value: [ComponentValue]) -> WhiteSpace? {
	guard let token = significant(value).first, case .ident(let ident) = token.token else { return nil }
	switch ident.asciiLowercased {
	case "normal": return .normal
	case "pre": return .pre
	case "nowrap": return .nowrap
	case "pre-wrap": return .preWrap
	case "pre-line": return .preLine
	default: return nil
	}
}

private func parseOverflowWrap(_ value: [ComponentValue]) -> OverflowWrap? {
	guard let token = significant(value).first, case .ident(let ident) = token.token else { return nil }
	return OverflowWrap(rawValue: ident.asciiLowercased)
}

private func parseWordBreak(_ value: [ComponentValue]) -> WordBreak? {
	guard let token = significant(value).first, case .ident(let ident) = token.token else { return nil }
	return WordBreak(rawValue: ident.asciiLowercased)
}

private func parseBorderSpacing(_ value: [ComponentValue], fontSize: Double, rootFontSize: Double) -> BorderSpacing? {
	let tokens = significant(value)
	guard (1 ... 2).contains(tokens.count) else { return nil }
	let lengths = tokens.compactMap { token -> Double? in
		guard let length = parseLength([token], fontSize: fontSize, rootFontSize: rootFontSize),
		      case .px(let pixels) = length, pixels >= 0 else { return nil }
		return pixels
	}
	guard lengths.count == tokens.count else { return nil }
	return BorderSpacing(horizontal: lengths[0], vertical: lengths.count == 2 ? lengths[1] : lengths[0])
}

private func parseFontFamily(_ value: [ComponentValue]) -> [String]? {
	let tokens = significant(value)
	guard !tokens.isEmpty else { return nil }
	var families: [String] = []
	var current: [String] = []
	func flush() {
		if !current.isEmpty { families.append(current.joined(separator: " ")); current = [] }
	}
	for token in tokens {
		if token.isLiteral(",") {
			flush()
		} else if case .string(let string) = token.token {
			current = [string]
		} else if case .ident(let ident) = token.token {
			current.append(ident)
		}
	}
	flush()
	return families.isEmpty ? nil : families
}

private func parseFontWeight(_ value: [ComponentValue], parent: ComputedStyle) -> Int? {
	guard let token = significant(value).first else { return nil }
	switch token.token {
	case .ident(let ident):
		switch ident.asciiLowercased {
		case "normal": return 400
		case "bold": return 700
		case "bolder": return parent.fontWeight < 400 ? 400 : (parent.fontWeight < 600 ? 700 : 900)
		case "lighter": return parent.fontWeight < 600 ? 100 : (parent.fontWeight < 800 ? 400 : 700)
		default: return nil
		}
	case .number(_, let int, _):
		if let weight = int { return min(1000, max(1, weight)) }
		return nil
	default:
		return nil
	}
}

private func parseFontSize(_ value: [ComponentValue], parentFontSize: Double, rootFontSize: Double) -> Double? {
	guard let token = significant(value).first else { return nil }
	switch token.token {
	case .ident(let ident):
		switch ident.asciiLowercased {
		case "xx-small": return 9
		case "x-small": return 10
		case "small": return 13
		case "medium": return 16
		case "large": return 18
		case "x-large": return 24
		case "xx-large": return 32
		case "larger": return parentFontSize * 1.2
		case "smaller": return parentFontSize / 1.2
		default: return nil
		}
	case .percentage(let percent, _, _):
		return parentFontSize * percent / 100
	case .dimension, .number:
		if let length = parseLength([token], fontSize: parentFontSize, rootFontSize: rootFontSize), case .px(let pixels) = length {
			return pixels
		}
		return nil
	default:
		return nil
	}
}

private func parseLineHeight(_ value: [ComponentValue], fontSize: Double, rootFontSize: Double) -> LineHeight? {
	guard let token = significant(value).first else { return nil }
	switch token.token {
	case .ident(let ident) where ident.asciiLowercased == "normal":
		return .normal
	case .number(let number, _, _):
		return .number(number)
	case .percentage(let percent, _, _):
		return .length(fontSize * percent / 100)
	case .dimension:
		if let length = parseLength([token], fontSize: fontSize, rootFontSize: rootFontSize), case .px(let pixels) = length {
			return .length(pixels)
		}
		return nil
	default:
		return nil
	}
}

private func parseBorderWidth(_ value: [ComponentValue], fontSize: Double, rootFontSize: Double) -> Double? {
	guard let token = significant(value).first else { return nil }
	if case .ident(let ident) = token.token {
		switch ident.asciiLowercased {
		case "thin": return 1
		case "medium": return 3
		case "thick": return 5
		default: return nil
		}
	}
	if let length = parseLength([token], fontSize: fontSize, rootFontSize: rootFontSize), case .px(let pixels) = length {
		return pixels
	}
	return nil
}

/// Parse a single length/percentage/auto value, resolving absolute and
/// font-relative units to pixels.
public func parseLength(_ value: [ComponentValue], fontSize: Double, rootFontSize: Double) -> Length? {
	guard let token = (value.first { !$0.isWhitespaceOrComment }) else { return nil }
	switch token.token {
	case .dimension(let amount, _, _, let unit):
		let lowered = unit.asciiLowercased
		if let factor = absoluteLengthFactor(lowered) {
			return .px(amount * factor)
		}
		switch lowered {
		case "em": return .px(amount * fontSize)
		case "rem": return .px(amount * rootFontSize)
		case "ex": return .px(amount * fontSize * 0.5)
		case "ch": return .px(amount * fontSize * 0.5)
		default: return nil
		}
	case .number(let amount, _, _):
		return amount == 0 ? .px(0) : nil
	case .percentage(let percent, _, _):
		return .percent(percent)
	case .ident(let ident) where ident.asciiLowercased == "auto":
		return .auto
	default:
		return nil
	}
}

/// The pixel-per-unit factor for absolute CSS units (96px == 1in), or `nil`.
public func absoluteLengthFactor(_ unit: String) -> Double? {
	switch unit {
	case "px": return 1
	case "pt": return 96.0 / 72.0
	case "pc": return 16
	case "in": return 96
	case "cm": return 96.0 / 2.54
	case "mm": return 96.0 / 25.4
	case "q": return 96.0 / 25.4 / 4
	default: return nil
	}
}
