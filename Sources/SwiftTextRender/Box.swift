//  Box.swift
//  SwiftTextRender
//
//  The box tree: the intermediate representation between styled DOM and layout,
//  following CSS's block/inline box model (a simplified version of WeasyPrint's
//  formatting_structure).

import Foundation
import SwiftTextCSS

/// The border selected for an edge by the collapsed-table conflict algorithm.
struct CollapsedBorder: Equatable {
	let width: Double
	let style: BorderStyle
	let color: RGBA
}

/// Base class for all boxes. Geometry fields are filled during layout and refer
/// to the border-box top-left corner in absolute page coordinates.
public class Box {
	/// The computed style governing this box.
	public let style: ComputedStyle
	/// The source element this box came from, if any (nil for anonymous/text).
	/// A strong reference: the box tree keeps its styled elements alive (elements
	/// do not reference boxes, so there is no cycle).
	public internal(set) var element: StyledElement?

	// Layout results (border-box geometry).
	public var x: Double = 0
	public var y: Double = 0
	public var width: Double = 0
	public var height: Double = 0
	/// Resolved collapsed borders. A non-nil outer optional means the box
	/// participates in a collapsed table; nil edges do not reserve or paint space.
	var resolvedCollapsedBorders: Edges<CollapsedBorder?>?

	init(style: ComputedStyle) {
		self.style = style
	}

	/// Used (drawn) border widths, accounting for `border-style: none`.
	public var usedBorder: Edges<Double> {
		if let resolved = resolvedCollapsedBorders {
			return Edges(
				top: resolved.top?.width ?? 0,
				right: resolved.right?.width ?? 0,
				bottom: resolved.bottom?.width ?? 0,
				left: resolved.left?.width ?? 0)
		}
		return Edges(
			top: style.borderStyle.top.isVisible ? style.borderWidth.top : 0,
			right: style.borderStyle.right.isVisible ? style.borderWidth.right : 0,
			bottom: style.borderStyle.bottom.isVisible ? style.borderWidth.bottom : 0,
			left: style.borderStyle.left.isVisible ? style.borderWidth.left : 0)
	}
}

/// A block-level box that contains either block-level children or an inline
/// formatting context (a run of inline-level children).
public final class BlockBox: Box {
	public var children: [Box] = []
	/// Whether this box was generated to wrap inline content (no element).
	public let isAnonymous: Bool
	/// Line boxes produced by inline layout, when this box establishes an inline
	/// formatting context.
	public var lines: [LineBox] = []
	/// For `display: list-item` boxes, the marker text (e.g. "•" or "3.").
	public var marker: String?
	/// For replaced `<img>` boxes, the decoded image to draw.
	public var image: DecodedImage?
	/// The `href` of the link this block belongs to: a block-level `<a href>`,
	/// or the inline one it was split out of. Its text links there, and so
	/// does its image. A nearer link inside it wins, as in inline layout.
	public var linkHref: String?
	/// The vertical margin layout left above this block, collapsed with the
	/// bottom margin of the block before it.
	var marginAbove = 0.0
	/// The bottom margin left below it, when it is the last block in its parent.
	var marginBelow = 0.0
	/// How far the contents hang out below this block, as they do when they are
	/// taller than the height it was given.
	var overflowBelow = 0.0

	init(style: ComputedStyle, isAnonymous: Bool = false) {
		self.isAnonymous = isAnonymous
		super.init(style: style)
	}

	/// Whether this block's children are all inline-level (an inline context).
	public var establishesInlineContext: Bool {
		!children.isEmpty && children.allSatisfy { $0 is InlineBox || $0 is TextBox }
	}
}

/// An inline-level container (e.g. `<span>`, `<em>`), or an inline replaced
/// image, which sits in the line as a single unbreakable box.
public final class InlineBox: Box {
	public var children: [Box] = []
	/// For an inline `<img>`, the decoded image to draw.
	public var image: DecodedImage?
	/// For `display: inline-block`, the block that holds the element's
	/// content. It is laid out on its own and sits in the line as one
	/// unbreakable box, the way an image does; `children` is then empty.
	public var atomicBlock: BlockBox?

	init(style: ComputedStyle, children: [Box] = []) {
		self.children = children
		super.init(style: style)
	}
}

/// A run of text with a single style.
public final class TextBox: Box {
	public var text: String

	init(style: ComputedStyle, text: String) {
		self.text = text
		super.init(style: style)
	}
}

/// One laid-out line within an inline formatting context.
public final class LineBox {
	/// Positioned text fragments on this line, in visual order.
	public var fragments: [TextFragment] = []
	public var x: Double = 0
	public var y: Double = 0
	public var width: Double = 0
	public var height: Double = 0
	/// Distance from the line's top to the text baseline.
	public var baseline: Double = 0

	public init() {}
}

/// The used geometry of a replaced image placed inline: its margin box, and
/// where its content box sits inside it.
struct ReplacedBoxMetrics {
	/// Margin-box size.
	let width: Double
	let height: Double
	/// The content box, relative to the margin box's top-left corner.
	let contentX: Double
	let contentY: Double
	let contentWidth: Double
	let contentHeight: Double
	/// The border box, relative to the margin box's top-left corner — where
	/// the background and border are painted — and its border widths.
	let borderX: Double
	let borderY: Double
	let borderWidth: Double
	let borderHeight: Double
	let border: Edges<Double>
}

/// The used geometry of an inline-block placed in a line: its margin box, and
/// how far below that box's top its baseline lies.
struct AtomicBlockMetrics {
	/// Margin-box size.
	let width: Double
	let height: Double
	/// The baseline of the block's last line, or the bottom margin edge when
	/// it has no line (CSS 2.1 §10.8.1), measured from the margin box's top.
	let baseline: Double
}

/// The element that established a propagated text decoration and the style
/// whose metrics and color should paint it.
struct TextDecorationRun: Equatable {
	let source: ObjectIdentifier
	let style: ComputedStyle
}

struct TextDecorationRuns: Equatable {
	var underline: TextDecorationRun?
	var lineThrough: TextDecorationRun?
}

/// A shaped run of text positioned on a line.
public struct TextFragment {
	enum InlineControl {
		case checkbox(isChecked: Bool, size: Double, leadingMargin: Double)
		/// An inline image. `top` is its margin box's offset below the line's
		/// top, which only `vertical-align` against the finished line decides.
		case image(DecodedImage, ReplacedBoxMetrics, top: Double)
		/// An inline-block: a block laid out on its own, then moved to where
		/// the line puts it. `top` is as for an image.
		case block(BlockBox, AtomicBlockMetrics, top: Double)
	}

	public var text: String
	/// The source text this fragment stands for, in reading order: before Arabic
	/// shaping and bidi reversal, with the collapsed space or line break that
	/// separates it from its neighbour and without an added hyphen. Nil when it
	/// is `text`.
	var logicalText: String?
	/// Where the fragment comes in its line's reading order. A list marker comes
	/// before the text.
	var logicalIndex = -1
	public let style: ComputedStyle
	public var x: Double
	public var y: Double
	public var width: Double
	/// The line baseline this fragment sits on (absolute, y-down).
	public var baseline: Double
	/// The destination URL if this fragment is inside a link.
	public var href: String?
	/// The resolved bidi embedding level (odd = right-to-left).
	public var bidiLevel: UInt8
	/// The font this run is drawn with. When nil, the painter resolves it from
	/// `style`; font fallback sets it so a fallback face survives to drawing.
	public var font: Font?
	/// A painted inline control occupying this fragment instead of text.
	var inlineControl: InlineControl?
	/// The list item that generated this marker, even on a descendant line.
	var markerOwner: ObjectIdentifier?
	/// The surviving text box, retained through tokenization and line fragmentation.
	var sourceBox: ObjectIdentifier?
	/// Decorations are identified by their originating element so whitespace
	/// gaps within one run can be painted without joining separate runs.
	var decorations: TextDecorationRuns

	/// Whether this fragment is an inline image or inline-block rather than
	/// text: a box the line is fitted around.
	var isReplaced: Bool {
		switch inlineControl {
		case .image, .block: return true
		case .checkbox, nil: return false
		}
	}

	public init(text: String, style: ComputedStyle, x: Double, y: Double, width: Double, baseline: Double, href: String? = nil, bidiLevel: UInt8 = 0, font: Font? = nil) {
		self.text = text
		self.style = style
		self.x = x
		self.y = y
		self.width = width
		self.baseline = baseline
		self.href = href
		self.bidiLevel = bidiLevel
		self.font = font
		self.inlineControl = nil
		self.decorations = TextDecorationRuns()
	}
}
