//  ComputedStyle.swift
//  SwiftTextCSS
//
//  The typed result of the cascade: every property the layout engine needs,
//  resolved to absolute units where possible. Mirrors the subset of
//  WeasyPrint's computed values required for block and inline layout.

import Foundation

/// A CSS length, with absolute units already resolved to CSS pixels.
public enum Length: Equatable, Sendable {
	case px(Double)
	case percent(Double)
	case auto

	/// Resolve to pixels given a percentage basis, or `nil` for `auto`.
	public func resolved(percentageBasis: Double) -> Double? {
		switch self {
		case .px(let value): return value
		case .percent(let value): return value / 100 * percentageBasis
		case .auto: return nil
		}
	}
}

/// The four edges of a box.
public struct Edges<Value: Equatable & Sendable>: Equatable, Sendable {
	public var top: Value
	public var right: Value
	public var bottom: Value
	public var left: Value

	public init(top: Value, right: Value, bottom: Value, left: Value) {
		self.top = top
		self.right = right
		self.bottom = bottom
		self.left = left
	}

	public init(_ all: Value) {
		self.init(top: all, right: all, bottom: all, left: all)
	}
}

public enum Display: Equatable, Sendable {
	case none, inline, block, inlineBlock, listItem
	case table, tableRow, tableCell, tableRowGroup, tableHeaderGroup, tableFooterGroup
	case tableColumn, tableColumnGroup, tableCaption
	case flex, inlineFlex, grid, inlineGrid
	case other(String)

	/// Whether this display generates a block-level box.
	public var isBlockLevel: Bool {
		switch self {
		case .block, .listItem, .table, .flex, .grid: return true
		default: return false
		}
	}
}

public enum FontStyle: String, Equatable, Sendable {
	case normal, italic, oblique
}

public enum TextAlign: String, Equatable, Sendable {
	case start, end, left, right, center, justify
	/// The legacy alignments of HTML's `<center>` and `align` attributes: text
	/// aligns as `left`/`right`/`center` would, and so does any block-level
	/// child narrower than the box. Tables do not inherit them.
	case webkitLeft = "-webkit-left"
	case webkitRight = "-webkit-right"
	case webkitCenter = "-webkit-center"

	/// Whether this is one of the legacy `-webkit-*` alignments.
	public var isLegacy: Bool {
		self == .webkitLeft || self == .webkitRight || self == .webkitCenter
	}
}

public enum Direction: String, Equatable, Sendable {
	case ltr, rtl
	public var isRTL: Bool { self == .rtl }
}

public enum VerticalAlign: String, Equatable, Sendable {
	case baseline, top, middle, bottom, sub
	case textTop = "text-top"
	case textBottom = "text-bottom"
}

public enum WhiteSpace: Equatable, Sendable {
	case normal, pre, nowrap, preWrap, preLine

	/// Whether runs of whitespace collapse to a single space.
	public var collapsesWhitespace: Bool {
		switch self {
		case .normal, .nowrap: return true
		case .pre, .preWrap, .preLine: return false
		}
	}

	/// Whether lines may wrap at soft break opportunities.
	public var wraps: Bool {
		switch self {
		case .normal, .preWrap, .preLine: return true
		case .pre, .nowrap: return false
		}
	}
}

/// Whether otherwise-unbreakable text may wrap to avoid overflowing its line.
public enum OverflowWrap: String, Equatable, Sendable {
	case normal
	case breakWord = "break-word"
	case anywhere
}

/// How lowercase and uppercase letters are drawn (`font-variant-caps`, or the
/// caps part of the `font-variant` shorthand).
public enum FontVariantCaps: String, Equatable, Sendable {
	case normal
	/// Lowercase letters as small capitals; capitals stay as they are.
	case smallCaps = "small-caps"
	/// Every letter as a small capital.
	case allSmallCaps = "all-small-caps"
}

/// Whether words may be hyphenated at a line break (`hyphens`).
public enum Hyphens: String, Equatable, Sendable {
	case none
	case manual
	case auto
}

/// Additional soft wrap opportunities permitted within words.
public enum WordBreak: String, Equatable, Sendable {
	case normal
	case breakAll = "break-all"
	case keepAll = "keep-all"
	case breakWord = "break-word"
}

public enum ListStyleType: String, Equatable, Sendable {
	case disc, circle, square, none
	case decimal
	case lowerAlpha = "lower-alpha"
	case upperAlpha = "upper-alpha"
	case lowerRoman = "lower-roman"
	case upperRoman = "upper-roman"
	/// Arabic-Indic digits (٠١٢…), as used by `list-style-type: arabic-indic`.
	case arabicIndic = "arabic-indic"

	/// Whether the marker is an ordinal counter rather than a bullet.
	public var isOrdered: Bool {
		switch self {
		case .decimal, .lowerAlpha, .upperAlpha, .lowerRoman, .upperRoman, .arabicIndic: return true
		default: return false
		}
	}
}

public enum BorderStyle: String, Equatable, Sendable {
	case none, hidden, solid, dashed, dotted, double, groove, ridge, inset, outset

	/// Whether a border with this style is actually drawn (and reserves width).
	public var isVisible: Bool {
		self != .none && self != .hidden
	}
}

/// Which CSS table border model is used.
public enum BorderCollapse: String, Equatable, Sendable {
	case separate, collapse
}

/// The horizontal and vertical distance between adjacent table-cell borders.
public struct BorderSpacing: Equatable, Sendable {
	public var horizontal: Double
	public var vertical: Double

	public init(horizontal: Double, vertical: Double) {
		self.horizontal = horizontal
		self.vertical = vertical
	}
}

/// Line height: a multiplier of font-size, an absolute length, or `normal`.
public enum LineHeight: Equatable, Sendable {
	case normal
	case number(Double)
	case length(Double)

	/// Resolve to pixels for the given font size (`normal` ≈ 1.2).
	public func resolved(fontSize: Double) -> Double {
		switch self {
		case .normal: return fontSize * 1.2
		case .number(let factor): return fontSize * factor
		case .length(let value): return value
		}
	}
}

/// A CSS Fragmentation break preference (`break-before`, `break-after`,
/// `break-inside`, and their legacy `page-break-*` aliases).
///
/// Column and region fragmentation are not modelled — this renderer only
/// paginates — so `avoid-column` and friends collapse onto the page values.
public enum Break: Equatable, Sendable {
	/// No preference; the paginator may break here if it needs to.
	case auto
	/// A break is mandatory at this edge.
	case page
	/// A mandatory break after which the next page must be a left-hand (even)
	/// page (`break-before: left` / `verso`); a blank page is inserted if needed.
	case left
	/// Like ``left``, for a right-hand (odd) page (`right` / `recto`).
	case right
	/// A break here (or, for `break-inside`, anywhere within) is undesirable.
	/// Honoured only when an alternative exists — a block taller than the page
	/// must still be split.
	case avoid
}

/// The fully resolved style of one element.
public struct ComputedStyle: Equatable, Sendable {
	// Inherited properties.
	public var color: RGBA
	public var fontFamily: [String]
	public var fontSize: Double
	public var fontStyle: FontStyle
	public var fontWeight: Int
	/// Whether letters are set as small capitals (`font-variant-caps`).
	public var fontVariantCaps: FontVariantCaps = .normal
	public var lineHeight: LineHeight
	public var textAlign: TextAlign
	public var whiteSpace: WhiteSpace
	/// Whether otherwise-unbreakable text may break to avoid overflow (`overflow-wrap`).
	public var overflowWrap: OverflowWrap
	/// Additional break opportunities within words (`word-break`).
	public var wordBreak: WordBreak
	/// Whether text is underlined (`text-decoration: underline`).
	public var underline: Bool
	/// Whether text has a line through it (`text-decoration: line-through`).
	public var lineThrough: Bool
	/// Extra space between characters in pixels (`letter-spacing`).
	public var letterSpacing: Double
	/// Extra space added to each space character in pixels (`word-spacing`).
	public var wordSpacing: Double
	/// The list marker style (`list-style-type`).
	public var listStyleType: ListStyleType
	/// First-line indentation in pixels (`text-indent`).
	public var textIndent: Double
	/// Base writing direction (`direction`; also set by the `dir` attribute).
	public var direction: Direction
	/// Whether words may be hyphenated at a line break (`hyphens`).
	public var hyphens: Hyphens = .manual
	/// The content language (BCP 47), from the nearest `lang` attribute.
	public var language: String?

	// Non-inherited properties.
	public var display: Display
	/// Vertical alignment (applied to table cells; `super` is omitted).
	public var verticalAlign: VerticalAlign
	public var backgroundColor: RGBA?
	public var margin: Edges<Length>
	public var padding: Edges<Length>
	public var borderWidth: Edges<Double>
	public var borderStyle: Edges<BorderStyle>
	public var borderColor: Edges<RGBA>
	/// The radius of all four corners (`border-radius`): a percentage is of the
	/// border box's shorter side.
	public var borderRadius: Length = .px(0)
	/// The table border model (`border-collapse`; inherited by table descendants).
	public var borderCollapse: BorderCollapse
	/// Horizontal and vertical table-cell spacing (`border-spacing`; inherited).
	public var borderSpacing: BorderSpacing
	public var width: Length
	/// The minimum content width (`auto` for the initial value).
	public var minWidth: Length
	/// The maximum content width, or `nil` for the initial `none` value.
	public var maxWidth: Length?
	public var height: Length
	/// Page-break preference immediately before this box (`break-before`).
	public var breakBefore: Break
	/// Page-break preference immediately after this box (`break-after`).
	public var breakAfter: Break
	/// Whether this box may be split across pages (`break-inside`).
	public var breakInside: Break
	/// The named page this box asks to be laid out on (`page`); `nil` is `auto`.
	public var page: String?

	/// The corner radius of a border box of the given size, capped at half its
	/// shorter side, where the curves of neighbouring corners meet.
	public func usedBorderRadius(width: Double, height: Double) -> Double {
		let shorter = min(width, height)
		let radius: Double
		switch borderRadius {
		case .px(let value): radius = value
		case .percent(let percent): radius = percent / 100 * shorter
		case .auto: radius = 0
		}
		return max(0, min(radius, shorter / 2))
	}

	/// Pixel line height for this style's font size.
	public func resolvedLineHeight() -> Double {
		lineHeight.resolved(fontSize: fontSize)
	}

	/// The used border width of an edge: zero unless the edge's style is visible.
	public func usedBorderWidth(_ edge: WritableKeyPath<Edges<Double>, Double>, style edgeStyle: KeyPath<Edges<BorderStyle>, BorderStyle>) -> Double {
		borderStyle[keyPath: edgeStyle].isVisible ? borderWidth[keyPath: edge] : 0
	}

	/// The initial style — the root of inheritance (CSS initial values).
	public static let initial = ComputedStyle(
		color: RGBA(0, 0, 0, 1),
		fontFamily: ["serif"],
		fontSize: 16,
		fontStyle: .normal,
		fontWeight: 400,
		lineHeight: .normal,
		textAlign: .start,
		whiteSpace: .normal,
		overflowWrap: .normal,
		wordBreak: .normal,
		underline: false,
		lineThrough: false,
		letterSpacing: 0,
		wordSpacing: 0,
		listStyleType: .disc,
		textIndent: 0,
		direction: .ltr,
		display: .inline,
		verticalAlign: .baseline,
		backgroundColor: nil,
		margin: Edges(.px(0)),
		padding: Edges(.px(0)),
		borderWidth: Edges(0),
		borderStyle: Edges(.none),
		borderColor: Edges(RGBA(0, 0, 0, 1)),
		borderCollapse: .separate,
		borderSpacing: BorderSpacing(horizontal: 0, vertical: 0),
		width: .auto,
		minWidth: .auto,
		maxWidth: nil,
		height: .auto,
		breakBefore: .auto,
		breakAfter: .auto,
		breakInside: .auto)

	/// A fresh style for a child: inherited properties copied from `parent`,
	/// non-inherited properties reset to their initial values.
	public static func inheriting(from parent: ComputedStyle) -> ComputedStyle {
		var style = ComputedStyle.initial
		style.color = parent.color
		style.fontFamily = parent.fontFamily
		style.fontSize = parent.fontSize
		style.fontStyle = parent.fontStyle
		style.fontWeight = parent.fontWeight
		style.fontVariantCaps = parent.fontVariantCaps
		style.lineHeight = parent.lineHeight
		style.textAlign = parent.textAlign
		style.whiteSpace = parent.whiteSpace
		style.overflowWrap = parent.overflowWrap
		style.wordBreak = parent.wordBreak
		style.hyphens = parent.hyphens
		style.language = parent.language
		// text-decoration is not formally inherited, but an ancestor's decoration
		// visually spans descendants; propagating it approximates that.
		style.underline = parent.underline
		style.lineThrough = parent.lineThrough
		style.letterSpacing = parent.letterSpacing
		style.wordSpacing = parent.wordSpacing
		style.listStyleType = parent.listStyleType
		style.textIndent = parent.textIndent
		style.direction = parent.direction
		style.borderCollapse = parent.borderCollapse
		style.borderSpacing = parent.borderSpacing
		// Initial border color is `currentColor`, i.e. the (inherited) color.
		style.borderColor = Edges(parent.color)
		return style
	}
}
