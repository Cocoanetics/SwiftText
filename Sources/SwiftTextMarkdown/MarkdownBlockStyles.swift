import Foundation

/// The layout a stylesheet gives blocks through their classes (`::: centre`,
/// `# Title {.title}`), for the writers that don't read CSS (Pages): `text-align`, the
/// space above (`margin-top`, `padding-top`, also from the shorthands), `color` and
/// `font-weight` (normal/bold). The same `--css` file and Markdown attributes therefore lay out a block in every format.
///
/// Selectors are type and class selectors, alone or combined (`.centre`, `div.book.centre`),
/// and descendants of them (`.titlepage .subtitle`). Selectors with other combinators, ids,
/// attributes or pseudo-classes are ignored, as are rules in `@media` and other at-rules.
/// Between declarations `!important` wins first, then specificity, then order. Colours are
/// written as in ``MarkdownAlertColors``: hexadecimal, `rgb()` or `rgba()`.
public struct MarkdownBlockStyles: Sendable, Equatable {
	/// The supported CSS font weights.
	public enum FontWeight: String, Sendable, Equatable {
		case normal, bold
	}

	/// What a class sets; `nil` leaves the writer's default.
	public struct Style: Sendable, Equatable {
		public var textAlign: MarkdownTextAlignment.Alignment?
		public var marginTop: MarkdownLength?
		public var paddingTop: MarkdownLength?
		/// A colour such as `#1A5276`.
		public var color: String?
		public var fontWeight: FontWeight?

		public init(textAlign: MarkdownTextAlignment.Alignment? = nil, marginTop: MarkdownLength? = nil,
		            paddingTop: MarkdownLength? = nil, color: String? = nil, fontWeight: FontWeight? = nil) {
			self.textAlign = textAlign
			self.marginTop = marginTop
			self.paddingTop = paddingTop
			self.color = color
			self.fontWeight = fontWeight
		}
	}

	/// An element of the HTML a block stands for, as selectors see it.
	public struct Element: Sendable, Equatable {
		public var tag: String
		public var classes: [String]

		public init(tag: String, classes: [String] = []) {
			self.tag = tag
			self.classes = classes
		}
	}

	/// The value that wins for an element, and whether its selector names a class. A rule
	/// for a bare type (`p`) styles the whole document, not a single block.
	public struct Declared<Value: Sendable>: Sendable {
		public var value: Value
		public var namesClass: Bool
	}

	/// The declarations that apply to one element; nothing here is inherited.
	public struct Resolved: Sendable {
		public var textAlign: Declared<MarkdownTextAlignment.Alignment>?
		public var marginTop: Declared<MarkdownLength>?
		public var paddingTop: Declared<MarkdownLength>?
		/// `RRGGBB`.
		public var color: Declared<String>?
		public var fontWeight: Declared<FontWeight>?
	}

	private enum Value: Sendable, Equatable {
		case textAlign(MarkdownTextAlignment.Alignment)
		case marginTop(MarkdownLength)
		case paddingTop(MarkdownLength)
		case color(String)
		case fontWeight(FontWeight)
	}

	private struct Declaration: Sendable, Equatable {
		var value: Value
		var important: Bool
	}

	private struct Rule: Sendable, Equatable {
		/// Outermost first, joined by descendant combinators.
		var selector: [Element]
		var declarations: [Declaration]

		var classCount: Int { selector.reduce(0) { $0 + $1.classes.count } }
		var typeCount: Int { selector.filter { !$0.tag.isEmpty }.count }
	}

	private var rules: [Rule] = []

	/// No styles: every block keeps the writer's default.
	public static let none = MarkdownBlockStyles()

	private init() {}

	/// The styles of the given classes, for callers without a stylesheet.
	public init(classes: [String: Style]) {
		for (name, style) in classes.sorted(by: { $0.key < $1.key }) {
			let values: [Value?] = [
				style.textAlign.map(Value.textAlign), style.marginTop.map(Value.marginTop), style.paddingTop.map(Value.paddingTop),
				style.color.flatMap(MarkdownAlertColors.hexColor(in:)).map(Value.color), style.fontWeight.map(Value.fontWeight)
			]
			rules.append(Rule(selector: [Element(tag: "", classes: [name])],
			                  declarations: values.compactMap { $0 }.map { Declaration(value: $0, important: false) }))
		}
	}

	/// The block styles a stylesheet sets.
	public init(css: String) {
		for rule in MarkdownAlertColors.styleRules(in: css) {
			let declarations = Self.declarations(in: rule.declarations)
			guard !declarations.isEmpty else { continue }
			for selector in rule.selectors {
				guard let elements = Self.selector(selector) else { continue }
				rules.append(Rule(selector: elements, declarations: declarations))
			}
		}
	}

	/// Whether no block can be styled.
	public var isEmpty: Bool { rules.isEmpty }

	/// The declarations that win for the last element of `path`, whose ancestors come
	/// first (outermost first, below `body`).
	public func resolve(_ path: [Element]) -> Resolved {
		var resolved = Resolved()
		guard !rules.isEmpty, !path.isEmpty else { return resolved }
		let path = [Element(tag: "html"), Element(tag: "body")] + path
		let matching = rules.enumerated().filter { Self.matches($0.element.selector, path) }
			.sorted { ($0.element.classCount, $0.element.typeCount, $0.offset) < ($1.element.classCount, $1.element.typeCount, $1.offset) }
			.map(\.element)
		// Weakest first, so that each later declaration replaces the earlier ones.
		for important in [false, true] {
			for rule in matching {
				let namesClass = rule.classCount > 0
				for declaration in rule.declarations where declaration.important == important {
					switch declaration.value {
					case .textAlign(let value): resolved.textAlign = Declared(value: value, namesClass: namesClass)
					case .marginTop(let value): resolved.marginTop = Declared(value: value, namesClass: namesClass)
					case .paddingTop(let value): resolved.paddingTop = Declared(value: value, namesClass: namesClass)
					case .color(let value): resolved.color = Declared(value: value, namesClass: namesClass)
					case .fontWeight(let value): resolved.fontWeight = Declared(value: value, namesClass: namesClass)
					}
				}
			}
		}
		return resolved
	}

	// MARK: - Selectors

	private static func matches(_ selector: [Element], _ path: [Element]) -> Bool {
		guard let subject = selector.last, let element = path.last, matches(subject, element) else { return false }
		var ancestors = path.dropLast()
		for compound in selector.dropLast().reversed() {
			guard let index = ancestors.lastIndex(where: { matches(compound, $0) }) else { return false }
			ancestors = ancestors[..<index]
		}
		return true
	}

	private static func matches(_ compound: Element, _ element: Element) -> Bool {
		(compound.tag.isEmpty || compound.tag == element.tag) && compound.classes.allSatisfy(element.classes.contains)
	}

	/// A selector of type and class selectors and descendant combinators, or `nil`.
	private static func selector(_ text: String) -> [Element]? {
		let compounds = text.split(whereSeparator: \.isWhitespace)
		guard !compounds.isEmpty else { return nil }
		var elements = [Element]()
		for compound in compounds {
			guard !compound.contains(where: { "#:[]>+~*()\\".contains($0) }) else { return nil }
			let parts = compound.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
			guard !parts.dropFirst().contains("") else { return nil }
			elements.append(Element(tag: parts[0].lowercased(), classes: Array(parts.dropFirst())))
		}
		return elements
	}

	// MARK: - Declarations

	private static func declarations(in block: String) -> [Declaration] {
		var result = [Declaration]()
		for declaration in block.split(separator: ";") {
			guard let colon = declaration.firstIndex(of: ":") else { continue }
			let name = declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
			var text = String(declaration[declaration.index(after: colon)...])
			let importance = text.range(of: #"!\s*important\s*$"#, options: [.regularExpression, .caseInsensitive])
			if let importance { text.removeSubrange(importance) }
			let value: Value?
			switch name {
			case "text-align": value = MarkdownTextAlignment.Alignment(css: text).map(Value.textAlign)
			case "margin-top": value = MarkdownLength(css: text).map(Value.marginTop)
			case "padding-top": value = MarkdownLength(css: text).map(Value.paddingTop)
			case "margin": value = top(ofShorthand: text).map(Value.marginTop)
			case "padding": value = top(ofShorthand: text).map(Value.paddingTop)
			case "font-weight": value = FontWeight(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).map(Value.fontWeight)
			case "color": value = MarkdownAlertColors.hexColor(in: text).map(Value.color)
			default: value = nil
			}
			if let value { result.append(Declaration(value: value, important: importance != nil)) }
		}
		return result
	}

	/// The top edge of a `margin` or `padding` shorthand: its first value.
	private static func top(ofShorthand text: String) -> MarkdownLength? {
		text.split(whereSeparator: \.isWhitespace).first.flatMap { MarkdownLength(css: String($0)) }
	}
}
