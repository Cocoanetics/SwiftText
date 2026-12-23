//  PageBreaks.swift
//  SwiftTextRender
//
//  Where the laid-out column can, should and must break into pages, gathered
//  from the box tree. `HTMLRenderer.paginate` chooses the breaks from these.

import SwiftTextCSS

/// Page-break information gathered from the laid-out box tree, in column
/// coordinates.
struct BreakPoints {
	/// Where a break is mandatory (`break-before` / `break-after: page`),
	/// with the page it asks for: `.page` for any, `.left` / `.right` for a
	/// specific side.
	var forced: [Double: Break] = [:]
	/// Where a break is possible without splitting a line: block and line edges.
	var candidates: Set<Double> = []
	/// Candidates the author asked us to steer clear of
	/// (`break-before` / `break-after: avoid`).
	var discouraged: Set<Double> = []
	/// Ranges that should not be split (`break-inside: avoid`, block images).
	var atomic: [(top: Double, bottom: Double)] = []
	/// Top of the first thing that actually paints — a non-empty line box or a
	/// replaced image. Used to recognise a forced break that has nothing above
	/// it. `.infinity` when the document renders nothing at all.
	var firstContentY: Double = .infinity
	/// Bottom of the last thing that actually paints. Used to recognise a
	/// forced break with nothing below it.
	var lastContentY: Double = -.infinity
	/// The vertical margins between the blocks in normal flow, as ranges of the
	/// column from top to bottom. Margins that touch — a last child's and its
	/// parent's — are one range. See `restrict`.
	var margins: [(top: Double, bottom: Double)] = []
	/// Complete painted fragments that pagination must not clip. Repeated table
	/// headers are used only when the next such fragment still fits below them.
	var contentFragments: [(top: Double, bottom: Double)] = []

	/// Record a mandatory break; a side request outranks a plain page break
	/// at the same position.
	mutating func addForced(_ y: Double, _ kind: Break) {
		if forced[y] == nil || kind != .page { forced[y] = kind }
	}

	/// Keep only what lies within the column range `from ... to`, so one page
	/// run is paginated on its own.
	mutating func restrict(from: Double, to: Double, epsilon: Double) {
		func inside(_ y: Double) -> Bool { y >= from - epsilon && y <= to + epsilon }
		forced = forced.filter { inside($0.key) }
		candidates = candidates.filter(inside)
		candidates.insert(from)
		candidates.insert(to)
		discouraged = discouraged.filter(inside)
		atomic = atomic.filter { inside($0.top) && inside($0.bottom) }
		contentFragments = contentFragments.filter { inside($0.top) && inside($0.bottom) }
		margins = margins.sorted { $0.top < $1.top }.reduce(into: []) { merged, margin in
			let (top, bottom) = (max(margin.top, from), min(margin.bottom, to))
			guard bottom > top else { return }
			if let last = merged.last, top <= last.bottom + 0.01 {
				merged[merged.count - 1].bottom = max(last.bottom, bottom)
			} else {
				merged.append((top, bottom))
			}
		}
		firstContentY = contentFragments.map(\.top).min() ?? .infinity
		lastContentY = contentFragments.map(\.bottom).max() ?? -.infinity
	}

	mutating func noteContent(top: Double, bottom: Double) {
		firstContentY = min(firstContentY, top)
		lastContentY = max(lastContentY, bottom)
		contentFragments.append((top, bottom))
	}

	/// Whether this box draws anything of its own — a background or a visible
	/// border — independently of its contents.
	private static func paintsDecoration(_ block: BlockBox) -> Bool {
		if let background = block.style.backgroundColor, background.alpha > 0 { return true }
		let border = block.usedBorder
		return border.top > 0 || border.right > 0 || border.bottom > 0 || border.left > 0
	}

	/// Walk the laid-out tree collecting break candidates and the fragmentation
	/// preferences declared on each block.
	mutating func collect(from box: Box, inTable: Bool = false) {
		guard let block = box as? BlockBox else { return }
		let top = block.y
		let bottom = block.y + block.height
		candidates.insert(top)
		candidates.insert(bottom)
		// What is a margin in one cell stands beside the text of the next.
		if !inTable {
			margins.append((top - block.marginAbove, top))
			margins.append((bottom, bottom + block.marginBelow))
		}

		switch block.style.breakBefore {
		case .page, .left, .right: addForced(top, block.style.breakBefore)
		case .avoid: discouraged.insert(top)
		case .auto: break
		}
		switch block.style.breakAfter {
		case .page, .left, .right: addForced(bottom, block.style.breakAfter)
		case .avoid: discouraged.insert(bottom)
		case .auto: break
		}
		if block.style.breakInside == .avoid, block.height > 0 {
			atomic.append((top, bottom))
		}

		if block.image != nil {
			noteContent(top: top, bottom: bottom)
			// A replaced image is monolithic: it moves to the next page whole
			// rather than being cut where a box beside it — another cell of the
			// row — offers a break.
			if block.height > 0 { atomic.append((top, bottom)) }
		} else if block.children.isEmpty, block.lines.isEmpty, block.height > 0, Self.paintsDecoration(block) {
			// A box with nothing in it but a background or border still fills its
			// page, so a break after it is not a blank-page break. The emptiness
			// test matters: a background on a box that *contains* the content is
			// decoration around it, not content itself, and counting it would let
			// any `body { background: … }` defeat blank-page suppression.
			noteContent(top: top, bottom: bottom)
		}

		if block.establishesInlineContext {
			for line in block.lines {
				candidates.insert(line.y)
				candidates.insert(line.y + line.height)
				if !line.fragments.isEmpty {
					noteContent(top: line.y, bottom: line.y + line.height)
				}
			}
		} else {
			var keepWithNext = false
			for child in block.children {
				if keepWithNext, let next = child as? BlockBox {
					// A `break-after: avoid` box (every heading) stays with the start of
					// whatever follows — list, table, quote, code, image — so the edges
					// at the top of that block and of its first descendants are
					// discouraged too, not only the heading's own bottom edge.
					discourageLeadingEdges(of: next)
				}
				collect(from: child, inTable: inTable || block.style.display == .table)
				keepWithNext = (child as? BlockBox)?.style.breakAfter == .avoid
			}
		}
	}

	/// Discourage a break at the top of `block` and of each first child below it,
	/// which all share (or nearly share) the edge that follows a kept-with-next box.
	private mutating func discourageLeadingEdges(of block: BlockBox) {
		discouraged.insert(block.y)
		// Padding or a border can put the first line's edge below the block's own.
		if block.establishesInlineContext, let line = block.lines.first {
			discouraged.insert(line.y)
		}
		guard !block.establishesInlineContext,
		      let first = block.children.compactMap({ $0 as? BlockBox }).first else { return }
		discourageLeadingEdges(of: first)
	}
}
