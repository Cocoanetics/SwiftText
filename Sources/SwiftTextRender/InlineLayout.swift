//  InlineLayout.swift
//  SwiftTextRender
//
//  Inline layout: the pass that turns a block's inline children into a stream
//  of tokens — words, spaces, breaks — and then packs that stream into line
//  boxes, applying `white-space`, font fallback, bidi reordering and text
//  decoration along the way. Split out of Layout.swift, which owns block and
//  table layout.

import Foundation
import SwiftTextCSS

extension LayoutEngine {

	/// One unit of inline content on its way to a line box. Block layout also
	/// measures a token stream to size a shrink-to-fit box, so this is visible to
	/// Layout.swift.
	enum InlineToken {
		case word(String, ComputedStyle, href: String?, decorations: TextDecorationRuns, source: TextSource? = nil)
		case checkbox(isChecked: Bool, style: ComputedStyle, source: ObjectIdentifier)
		/// A replaced image, placed as one unbreakable box.
		case image(DecodedImage, ComputedStyle, href: String?, source: ObjectIdentifier)
		/// An inline-block, placed as one unbreakable box.
		case block(BlockBox, ComputedStyle)
		/// The left or right margin, border and padding of an inline box: an
		/// advance that stays with the text beside it.
		case spacer(InlineEdge)
		case space(ComputedStyle, source: ObjectIdentifier)
		case forcedBreak(ComputedStyle)
		/// A `<wbr>`: the line may break here, between words that would
		/// otherwise touch. It ends a word group and paints nothing.
		case wrapOpportunity
	}

	/// Where a word came from: its text box, and the text as written when
	/// synthesised small capitals draw other letters.
	struct TextSource {
		let box: ObjectIdentifier
		var original: String?
	}

	/// One side's margin, border and padding of an inline box. Percentages
	/// resolve against the containing block's width, known only at layout.
	struct InlineEdge {
		let margin: Length
		let padding: Length
		let border: Double
		/// The start edge, which moves to the next line with the content after it.
		let isLeading: Bool

		func width(percentageBasis: Double) -> Double {
			max(0, (margin.resolved(percentageBasis: percentageBasis) ?? 0)
				+ (padding.resolved(percentageBasis: percentageBasis) ?? 0) + border)
		}
	}

	/// Lay out the inline content of `box` into lines. Returns the content height.
	// swiftlint:disable:next function_body_length
	func layoutInline(_ box: BlockBox, contentWidth: Double, contentX: Double, contentTop: Double) -> Double {
		var tokens: [InlineToken] = []
		let source = ObjectIdentifier(box)
		let decorations = TextDecorationRuns(
			underline: box.style.underline ? TextDecorationRun(source: source, style: box.style) : nil,
			lineThrough: box.style.lineThrough ? TextDecorationRun(source: source, style: box.style) : nil)
		for child in box.children {
			collectInline(child, into: &tokens, href: box.linkHref, decorations: decorations)
		}

		// Resolve bidi levels over the whole inline content (per paragraph) so each
		// line can be reordered into visual order. Pure-LTR content skips this.
		var bidiScalars: [Unicode.Scalar] = []
		var tokenScalarStart: [Int] = []
		for token in tokens {
			tokenScalarStart.append(bidiScalars.count)
			switch token {
			case .word(let word, _, _, _, _): bidiScalars.append(contentsOf: word.unicodeScalars)
			case .checkbox, .image, .block: bidiScalars.append("\u{FFFC}")
			case .spacer, .wrapOpportunity: bidiScalars.append("\u{200B}")
			case .space: bidiScalars.append(" ")
			case .forcedBreak: bidiScalars.append("\n")
			}
		}
		let baseDirection: BidiDirection = box.style.direction == .rtl ? .rightToLeft : .leftToRight
		let bidiLevels = Bidi.levels(for: bidiScalars, baseDirection: baseDirection)
		let hasRTL = baseDirection == .rightToLeft || bidiLevels.contains { $0 % 2 == 1 }
		func wordLevel(_ tokenIndex: Int) -> UInt8 {
			guard !bidiLevels.isEmpty else { return baseDirection.baseLevel }
			return bidiLevels[min(tokenScalarStart[tokenIndex], bidiLevels.count - 1)]
		}

		var lines: [LineBox] = []
		var fragments: [TextFragment] = []
		var penX = box.style.textIndent // first line indentation (reset to 0 after)
		var pendingSpace: ComputedStyle?
		/// The text box the pending space came from.
		var pendingSpaceSource: ObjectIdentifier?
		/// A space or line break that belongs before the next text on record.
		var leadingSeparator = ""
		/// Leading inline edges advanced past since the last fragment. They belong
		/// to the content after them, so a break before that content carries them
		/// to the next line.
		var leadingEdges = 0.0
		/// Indices of fragments that follow a collapsed space: the line's justification
		/// opportunities, independent of how wide word-spacing left the gap.
		var spaceBoundaries = Set<Int>()
		var lineTop = contentTop

		func spaceWidth(_ style: ComputedStyle) -> Double {
			fonts.font(for: style).width(of: " ", size: style.fontSize) + style.wordSpacing
		}

		// Place a line's fragments in bidi visual order: reorder by level, reverse
		// RTL runs, and resolve start/end alignment against the base direction.
		//
		// The line builder placed the fragments in logical order with the gaps it
		// opened between them: a collapsed space, or none at all where two
		// fragments meet inside a word or preserved whitespace travels inside a
		// fragment. Each gap is reordered along with its neighbours, at their
		// level when they share one and otherwise at the lower of the two — the
		// level of the embedding that separates them.
		func placeBidiLine(_ line: LineBox, _ logical: [TextFragment], baselineFromTop: Double, isFirstLine: Bool) {
			var items: [(fragment: TextFragment?, width: Double)] = []
			var levels: [UInt8] = []
			for (index, fragment) in logical.enumerated() {
				if index > 0 {
					let previous = logical[index - 1]
					let gap = fragment.x - (previous.x + previous.width)
					if gap > 0.001 {
						items.append((nil, gap))
						levels.append(min(previous.bidiLevel, fragment.bidiLevel))
					}
				}
				var visualFragment = fragment
				if fragment.bidiLevel % 2 == 1 {
					visualFragment.text = String(String.UnicodeScalarView(fragment.text.unicodeScalars.reversed()))
				}
				items.append((visualFragment, fragment.width))
				levels.append(fragment.bidiLevel)
			}
			let ordered = Bidi.visualOrder(levels: levels).map { items[$0] }

			let total = ordered.reduce(0) { $0 + $1.width }
			let extra = max(0, contentWidth - total)
			let rtl = box.style.direction == .rtl
			let indent = isFirstLine ? box.style.textIndent : 0
			var x: Double
			switch box.style.textAlign {
			case .center, .webkitCenter: x = extra / 2
			case .left, .webkitLeft: x = indent
			case .right, .webkitRight: x = extra - indent
			case .start: x = rtl ? extra - indent : indent
			case .end: x = rtl ? indent : extra - indent
			case .justify: x = rtl ? extra - indent : indent // RTL justify → start for now
			}

			line.width = total
			for item in ordered {
				if var positioned = item.fragment {
					positioned.x = contentX + x
					positioned.y = lineTop
					positioned.baseline = lineTop + baselineFromTop
					line.fragments.append(positioned)
				}
				x += item.width
			}
		}

		/// Record the pending space with the text on one side of it. It draws
		/// nothing, but without it the words around it would read as one. It goes
		/// with the text before it unless only the text after it, `next`, shares
		/// its source: a space before a link is not part of the link.
		func recordPendingSpace(next: ObjectIdentifier?) {
			guard pendingSpace != nil, let last = fragments.indices.last else { return }
			let followsText = !fragments[last].isReplaced
			if followsText, next == nil || next != pendingSpaceSource || fragments[last].sourceBox == pendingSpaceSource {
				fragments[last].logicalText = (fragments[last].logicalText ?? fragments[last].text) + " "
			} else {
				leadingSeparator = " "
			}
		}

		func finishLine(isLast: Bool) {
			guard !fragments.isEmpty else { pendingSpace = nil; return }
			if !isLast { recordPendingSpace(next: nil) }
			for index in fragments.indices { fragments[index].logicalIndex = index }
			let (lineHeight, baselineFromTop) = lineMetrics(&fragments, strut: box.style)
			// Leading edges with no content after them yet start the next line.
			let carried = leadingEdges
			penX -= carried

			let line = LineBox()
			line.x = contentX
			line.y = lineTop
			line.height = lineHeight
			line.baseline = baselineFromTop

			if hasRTL {
				placeBidiLine(line, fragments, baselineFromTop: baselineFromTop, isFirstLine: lines.isEmpty)
			} else {
				// LTR fast path (unchanged): align and place in logical order.
				let extra = max(0, contentWidth - penX)
				// Justification opportunities: boundaries where the line builder opened a gap
				// (a collapsed space), or next to preserved spaces. Fragments that touch
				// (a style change mid-word, before punctuation) stay touching.
				func isSpaceRun(_ fragment: TextFragment) -> Bool {
					!fragment.text.isEmpty && fragment.text.allSatisfy { $0 == " " || $0 == "\t" }
				}
				var opportunities = Set<Int>()
				for index in fragments.indices.dropFirst() {
					let previous = fragments[index - 1]
					if spaceBoundaries.contains(index)
						|| fragments[index].x - (previous.x + previous.width) > 0.001
						|| isSpaceRun(previous) || isSpaceRun(fragments[index]) {
						opportunities.insert(index)
					}
				}
				let gaps = opportunities.count
				var offset = 0.0
				var perGap = 0.0
				switch box.style.textAlign {
				case .center, .webkitCenter: offset = extra / 2
				case .right, .end, .webkitRight: offset = extra
				case .justify: if !isLast, gaps > 0 { perGap = extra / Double(gaps) }
				default: break // start / left
				}
				line.width = penX + perGap * Double(gaps)
				var shift = 0.0
				line.fragments = fragments.enumerated().map { index, fragment in
					if opportunities.contains(index) { shift += perGap }
					var positioned = fragment
					positioned.x += contentX + offset + shift
					positioned.y = lineTop
					positioned.baseline = lineTop + baselineFromTop
					return positioned
				}
			}
			// An inline-block was laid out at the origin; move it to its place.
			for fragment in line.fragments {
				guard case .block(let block, _, let top) = fragment.inlineControl else { continue }
				translate(block, dx: fragment.x, dy: fragment.y + top)
			}
			lines.append(line)

			lineTop += lineHeight
			fragments = []
			spaceBoundaries = []
			penX = carried
			pendingSpace = nil
		}

		/// Place an unbreakable inline box — a checkbox or an image — moving to a
		/// new line first if it does not fit after the pending space, with the rest
		/// of the phrase it is part of.
		func placeAtomic(_ control: TextFragment.InlineControl, width: Double, style: ComputedStyle, href: String?, tokenIndex: Int,
		                 source: ObjectIdentifier? = nil) {
			let precedingSpaceWidth = pendingSpace.map(spaceWidth) ?? 0
			let mayBreakBefore = style.whiteSpace.wraps || pendingSpace?.whiteSpace.wraps == true
			// The slack lets boxes whose percentage widths add up to the line
			// (two columns of 50%) share it despite rounding.
			if mayBreakBefore, !fragments.isEmpty,
			   penX + precedingSpaceWidth + width + phraseWidth(from: tokenIndex + 1) > contentWidth + 0.01 {
				finishLine(isLast: false)
			} else {
				recordPendingSpace(next: source)
				penX += precedingSpaceWidth
				if pendingSpace != nil { spaceBoundaries.insert(fragments.count) }
				pendingSpace = nil
			}
			var fragment = TextFragment(text: "", style: style, x: penX, y: 0, width: width, baseline: 0, href: href,
			                            bidiLevel: wordLevel(tokenIndex), font: fonts.font(for: style))
			fragment.inlineControl = control
			fragment.sourceBox = source
			// A checkbox reads as a character; anything else is content of its own,
			// which separates the text around it.
			if case .checkbox(let isChecked, _, _) = control {
				fragment.logicalText = leadingSeparator + (isChecked ? "\u{2611}" : "\u{2610}")
			}
			leadingSeparator = ""
			fragments.append(fragment)
			leadingEdges = 0
			penX += width
		}

		/// Move past one side of an inline box. A start edge belongs to the
		/// content after it, so a line that breaks before that content carries it.
		func advance(past edge: InlineEdge, width: Double) {
			penX += width
			if edge.isLeading { leadingEdges += width }
		}

		/// Add measured text to the line, extending the last fragment where it
		/// continues it in the same font and style.
		func append(_ pieces: [TextPiece], of word: MeasuredWord) {
			for piece in pieces {
				leadingEdges = 0
				if let last = fragments.indices.last,
				   fragments[last].inlineControl == nil,
				   !fragments[last].carriesPreservedWhitespace,
				   !spaceBoundaries.contains(fragments.count),
				   !piece.text.allSatisfy({ $0 == " " || $0 == "\t" }),
				   fragments[last].font?.key == piece.font.key,
				   fragments[last].style == word.style,
				   fragments[last].href == word.href,
				   fragments[last].decorations == word.decorations,
				   fragments[last].bidiLevel == word.level,
				   fragments[last].sourceBox == word.source?.box,
				   abs(fragments[last].x + fragments[last].width - penX) < 0.001 {
					fragments[last].logicalText = (fragments[last].logicalText ?? fragments[last].text) + piece.sourceText
					fragments[last].text += piece.text
					fragments[last].width += piece.width
					penX += piece.width
					continue
				}
				var fragment = TextFragment(text: piece.text, style: word.style, x: penX, y: 0,
				                            width: piece.width, baseline: 0, href: word.href,
				                            bidiLevel: word.level, font: piece.font)
				fragment.decorations = word.decorations
				fragment.sourceBox = word.source?.box
				fragment.logicalText = leadingSeparator + piece.sourceText
				leadingSeparator = ""
				fragments.append(fragment)
				penX += piece.width
			}
		}

		/// Break a word group that does not fit. Each line takes as many of its
		/// segments — the stretches between break opportunities — as fit, and a
		/// line that ends at a hyphenation point gets a hyphen. The last segment
		/// needs room for `trailing` as well: the rest of the phrase it is part of.
		func breakWords(_ parts: [WordGroupPart], mayBreakBefore: Bool, trailing: Double) {
			let cut = WordGroupBreaks(parts, hyphenating: true)
			let units = cut.units
			let boundaries = cut.breaks.sorted() + [units.count]
			let segmentStarts = [0] + boundaries.dropLast()
			let segmentWidths = zip(segmentStarts, boundaries).map { start, end in
				units[start ..< end].reduce(0) { $0 + $1.width }
			}
			// The hyphen each hyphenation point adds, set like the word it ends.
			var hyphens: [Int: (piece: TextPiece, word: MeasuredWord)] = [:]
			for (position, part) in cut.hyphenBreaks {
				guard case .word(let word) = parts[part] else { continue }
				hyphens[position] = (addedHyphen(for: word.style), word)
			}
			// Width of the hyphen a line needs when it ends after segment `index`.
			func hyphenWidth(after index: Int) -> Double {
				hyphens[boundaries[index]]?.piece.width ?? 0
			}
			var chunkText = ""
			var chunkSource = ""
			var chunkWidth = 0.0
			var chunkFont: Font?
			var chunkPart = 0
			func flushChunk() {
				guard let font = chunkFont, case .word(let word) = parts[chunkPart] else { return }
				append([TextPiece(text: chunkText, font: font, width: chunkWidth, sources: [chunkSource])], of: word)
				chunkText = ""
				chunkSource = ""
				chunkWidth = 0
				chunkFont = nil
			}
			// Where `overflow-wrap` or `word-break` allow it, a segment too wide
			// for a line of its own breaks anywhere.
			func breaksAnywhere(_ unit: WordGroupBreaks.Unit) -> Bool {
				guard case .word(let word) = parts[unit.part], word.style.whiteSpace.wraps else { return false }
				return word.style.overflowWrap != .normal || word.style.wordBreak == .breakWord
					|| word.style.wordBreak == .breakAll
			}
			func appendUnits(_ slice: ArraySlice<WordGroupBreaks.Unit>) {
				for unit in slice {
					guard let font = unit.font else {
						flushChunk()
						if case .edge(let edge, _) = parts[unit.part] { advance(past: edge, width: unit.width) }
						continue
					}
					if breaksAnywhere(unit),
					   penX + chunkWidth + unit.width > contentWidth,
					   !chunkText.isEmpty || !fragments.isEmpty {
						flushChunk()
						finishLine(isLast: false)
					}
					if let current = chunkFont, current.key != font.key || chunkPart != unit.part {
						flushChunk()
					}
					chunkFont = font
					chunkPart = unit.part
					chunkText += unit.text
					chunkSource += unit.source
					chunkWidth += unit.width
				}
				flushChunk()
			}
			var next = 0
			while next < boundaries.count {
				if next == 0, !fragments.isEmpty, let space = pendingSpace {
					let width = spaceWidth(space)
					let first = segmentWidths[0] + (boundaries.count > 1 ? hyphenWidth(after: 0) : trailing)
					if mayBreakBefore, penX + width + first > contentWidth {
						finishLine(isLast: false)
					} else {
						recordPendingSpace(next: firstSource(parts))
						penX += width
						spaceBoundaries.insert(fragments.count)
						pendingSpace = nil
					}
				}
				// Take as many segments as fit on this line, leaving room for the
				// hyphen when the line then ends inside the group.
				var taken = next
				var width = 0.0
				while taken < boundaries.count {
					width += segmentWidths[taken]
					let tail = taken == boundaries.count - 1 ? trailing : hyphenWidth(after: taken)
					if penX + width + tail > contentWidth { break }
					taken += 1
				}
				if taken == next {
					// Inside the group the line breaks at a break opportunity; before
					// it, only where its first word or the space before it wraps.
					if !fragments.isEmpty, next > 0 || mayBreakBefore {
						if next > 0, let hyphen = hyphens[boundaries[next - 1]] {
							append([hyphen.piece], of: hyphen.word)
						}
						finishLine(isLast: false)
						continue
					}
					taken = next + 1 // too wide for a line of its own: let it overflow
				}
				appendUnits(units[segmentStarts[next] ..< boundaries[taken - 1]])
				next = taken
			}
		}

		/// The text box a word group's first word came from.
		func firstSource(_ parts: [WordGroupPart]) -> ObjectIdentifier? {
			for case .word(let word) in parts { return word.source?.box }
			return nil
		}

		/// Whether a word group's own text lets the line break before it.
		func firstWordWraps(_ parts: [WordGroupPart]) -> Bool {
			for case .word(let word) in parts { return word.style.whiteSpace.wraps }
			return true
		}

		/// The width that has to follow the content before token `start` on its
		/// line: the rest of the phrase it is part of, up to the first place where
		/// that may break. In `white-space: nowrap` and `pre`, neither a space nor
		/// the word or box after it is a break opportunity.
		func phraseWidth(from start: Int) -> Double {
			var width = 0.0
			// A space and a start edge count only with the content after them.
			var space: ComputedStyle?
			var startEdges = 0.0
			func add(_ content: Double) {
				width += (space.map(spaceWidth) ?? 0) + startEdges + content
				space = nil
				startEdges = 0
			}
			var index = start
			while index < tokens.count {
				if let group = Self.wordGroup(in: tokens, from: index) {
					let parts = measuredParts(of: group)
					if firstWordWraps(parts) { return width }
					let cut = WordGroupBreaks(parts, hyphenating: true)
					if let first = cut.breaks.min() {
						add(cut.units[..<first].reduce(0) { $0 + $1.width })
						if let part = cut.hyphenBreaks[first], case .word(let word) = parts[part] {
							width += addedHyphen(for: word.style).width
						}
						return width
					}
					add(parts.reduce(0) { $0 + $1.width })
					index = group.upperBound
					continue
				}
				switch tokens[index] {
				case .space(let style, _):
					if style.whiteSpace.wraps { return width }
					space = style
				case .checkbox(_, let style, _):
					if style.whiteSpace.wraps { return width }
					add(checkboxWidth(style))
				case .image(let image, let style, _, _):
					let metrics = replacedBoxMetrics(of: image, style: style, containingWidth: contentWidth)
					// The line skips an image of no size, so the phrase goes on past it.
					if metrics.width == 0, metrics.height == 0 { break }
					if style.whiteSpace.wraps { return width }
					add(metrics.width)
				case .spacer(let edge):
					let edgeWidth = edge.width(percentageBasis: contentWidth)
					if edge.isLeading { startEdges += edgeWidth } else { width += edgeWidth }
				case .wrapOpportunity:
					break // What follows decides whether it may start a line.
				case .block, .forcedBreak, .word:
					return width
				}
				index += 1
			}
			return width
		}

		func checkboxWidth(_ style: ComputedStyle) -> Double {
			(style.margin.left.resolved(percentageBasis: contentWidth) ?? 0) + style.fontSize
				+ (style.margin.right.resolved(percentageBasis: contentWidth) ?? 0)
		}

		func measuredParts(of group: Range<Int>) -> [WordGroupPart] {
			group.compactMap { index in
				switch tokens[index] {
				case .word(let text, let style, let href, let decorations, let source):
					return .word(measureWord(text, style: style, href: href, decorations: decorations,
					                         level: wordLevel(index), source: source))
				case .spacer(let edge):
					return .edge(edge, width: edge.width(percentageBasis: contentWidth))
				default:
					return nil
				}
			}
		}

		/// Place a word group (see `wordGroup`): whole where it fits after the
		/// pending space, otherwise broken where its joined text may break. The
		/// line may also break at the pending space, where that wraps: a phrase
		/// in `white-space: nowrap` moves to the next line as a whole.
		func placeWords(_ group: Range<Int>) {
			let parts = measuredParts(of: group)
			let mayBreakBefore = firstWordWraps(parts) || pendingSpace?.whiteSpace.wraps == true
			let mayBreakInside = parts.contains { part in
				guard case .word(let word) = part else { return false }
				return word.style.whiteSpace.wraps
			}
			if mayBreakBefore || mayBreakInside {
				let space = pendingSpace.map(spaceWidth) ?? 0
				let trailing = phraseWidth(from: group.upperBound)
				if penX + space + parts.reduce(0, { $0 + $1.width }) + trailing > contentWidth + 0.001 {
					breakWords(parts, mayBreakBefore: mayBreakBefore, trailing: trailing)
					return
				}
			}
			if !fragments.isEmpty, let style = pendingSpace {
				recordPendingSpace(next: firstSource(parts))
				penX += spaceWidth(style)
				spaceBoundaries.insert(fragments.count)
				pendingSpace = nil
			}
			for part in parts {
				switch part {
				case .word(let word): append(word.pieces, of: word)
				case .edge(let edge, let width): advance(past: edge, width: width)
				}
			}
		}

		var groupEnd = 0
		for (tokenIndex, token) in tokens.enumerated() where tokenIndex >= groupEnd {
			switch token {
			case .space(let style, let source):
				// Spaces collapse into one, which still wraps where any of them does.
				if !fragments.isEmpty, style.whiteSpace.wraps || pendingSpace?.whiteSpace.wraps != true {
					if pendingSpace == nil { pendingSpaceSource = source }
					pendingSpace = style
				}
			case .forcedBreak(let style):
				defer { leadingSeparator += "\n" }
				if !fragments.isEmpty {
					// A forced break ends justification just like the paragraph's last line.
					finishLine(isLast: true)
				} else {
					// A break with nothing on the line still consumes a line's height.
					let height = style.resolvedLineHeight()
					let blank = LineBox()
					blank.x = contentX
					blank.y = lineTop
					blank.height = height
					blank.baseline = height
					lines.append(blank)
					lineTop += height
				}
				pendingSpace = nil
			case .checkbox(let isChecked, let style, let source):
				let leadingMargin = style.margin.left.resolved(percentageBasis: contentWidth) ?? 0
				placeAtomic(.checkbox(isChecked: isChecked, size: style.fontSize, leadingMargin: leadingMargin),
				            width: checkboxWidth(style), style: style, href: nil, tokenIndex: tokenIndex, source: source)
			case .image(let image, let style, let href, let source):
				let metrics = replacedBoxMetrics(of: image, style: style, containingWidth: contentWidth)
				if metrics.width == 0, metrics.height == 0 { continue }
				// `finishLine` decides the vertical position.
				placeAtomic(.image(image, metrics, top: 0), width: metrics.width, style: style, href: href, tokenIndex: tokenIndex)
				// Set afterwards: an image reads no text, so no space goes with it.
				fragments[fragments.count - 1].sourceBox = source
			case .block(let block, let style):
				let metrics = layoutAtomicBlock(block, containingWidth: contentWidth)
				// Whether it may move to the next line is the line's `white-space`.
				var lineStyle = style
				lineStyle.whiteSpace = box.style.whiteSpace
				placeAtomic(.block(block, metrics, top: 0), width: metrics.width, style: lineStyle, href: nil, tokenIndex: tokenIndex)
			case .spacer(let edge):
				if let group = Self.wordGroup(in: tokens, from: tokenIndex) {
					placeWords(group)
					groupEnd = group.upperBound
				} else {
					advance(past: edge, width: edge.width(percentageBasis: contentWidth))
				}
			case .word:
				let group = Self.wordGroup(in: tokens, from: tokenIndex) ?? tokenIndex ..< tokenIndex + 1
				placeWords(group)
				groupEnd = group.upperBound
			case .wrapOpportunity:
				break // The word group before it has ended: the next may start a line.
			}
		}
		finishLine(isLast: true)

		box.lines = lines
		return lineTop - contentTop
	}

	/// Measure a word token for the line.
	func measureWord(_ word: String, style: ComputedStyle, href: String? = nil,
	                 decorations: TextDecorationRuns = TextDecorationRuns(), level: UInt8 = 0, source: TextSource? = nil) -> MeasuredWord {
		// Soft hyphens are break opportunities, not glyphs: they leave the
		// text and reappear as a visible hyphen where a line breaks at one.
		let (rawWord, softHyphenBreaks) = removingSoftHyphens(from: word, style: style)
		// Font resolution omits WORD JOINER. Retain its forbidden break offsets
		// in the visible text so a range stays intact without painting the control.
		var joinedOffsets = Set<Int>()
		var visibleOffset = 0
		for character in rawWord {
			if character == "\u{2060}" {
				joinedOffsets.insert(visibleOffset)
			} else {
				visibleOffset += 1
			}
		}
		// Split the word into runs that share one font (font fallback), then
		// shape each Arabic run into presentation forms. Shaping stays in
		// logical order (one glyph per scalar) so the later bidi pass can
		// reverse the run for visual order; only embedded fonts carry the
		// presentation-form glyphs.
		var pieces: [TextPiece] = []
		// The source of each scalar the runs hold, where the word is not its own source.
		let scalarSources = source?.original.map(Self.smallCapsSources)
		var scalarOffset = 0
		for run in fonts.resolveRuns(rawWord, style: style) {
			var text = run.text
			var sources: [String]?
			let count = text.unicodeScalars.count
			if let scalarSources, scalarSources.count >= scalarOffset + count {
				sources = Self.perCharacter(text, scalarSources[scalarOffset ..< scalarOffset + count])
			}
			scalarOffset += count
			if case .embedded(let embedded) = run.font, ArabicShaper.needsShaping(text) {
				let scalars = Array(text.unicodeScalars)
				let shaped = ArabicShaper.shape(scalars, hasForm: { embedded.hasGlyph(for: $0) })
				text = String(String.UnicodeScalarView(shaped.map(\.scalar)))
				sources = Self.perCharacter(text, shaped.map { String(String.UnicodeScalarView(scalars[$0.source])) }[...])
			}
			// letter-spacing adds after every character of the run.
			let width = run.font.width(of: text, size: style.fontSize)
				+ style.letterSpacing * Double(text.unicodeScalars.count)
			pieces.append(TextPiece(text: text, font: run.font, width: width, sources: sources))
		}
		return MeasuredWord(style: style, href: href, decorations: decorations, source: source, level: level, pieces: pieces,
		                    softHyphenBreaks: softHyphenBreaks, joinedOffsets: joinedOffsets)
	}

	/// Joins the sources of `text`'s scalars into one per character.
	private static func perCharacter(_ text: String, _ scalarSources: ArraySlice<String>) -> [String] {
		var next = scalarSources.startIndex
		return text.map { character in
			let end = next + character.unicodeScalars.count
			defer { next = end }
			return scalarSources[next ..< end].joined()
		}
	}

	/// The source of each scalar of `original` set in small capitals. A letter
	/// whose capital is several scalars (ß) goes with the first of them.
	private static func smallCapsSources(of original: String) -> [String] {
		original.flatMap { character -> [String] in
			[String(character)] + [String](repeating: "", count: max(0, character.uppercased().unicodeScalars.count - 1))
		}
	}

	/// The hyphen added where a line breaks inside a word set in `style`. It
	/// goes through font fallback like any other character.
	func addedHyphen(for style: ComputedStyle) -> TextPiece {
		let font = fonts.resolveRuns("-", style: style).first?.font ?? fonts.font(for: style)
		return TextPiece(text: "-", font: font, width: font.width(of: "-", size: style.fontSize) + style.letterSpacing,
		                 sources: [""])
	}

	/// Strips U+00AD from a word and reports the character offsets it marked.
/// Under `hyphens: none` the soft hyphens are dropped without marking
/// anything, since they must not break the word. One that opens the word
/// marks offset 0: where the word continues a word group, the line may
/// break before it.
private func removingSoftHyphens(from word: String, style: ComputedStyle) -> (word: String, breaks: Set<Int>) {
	guard word.unicodeScalars.contains("\u{00AD}") else { return (word, []) }
	var cleaned = ""
	var breaks = Set<Int>()
	var count = 0
	for character in word {
		if character == "\u{00AD}" {
			if style.hyphens != .none { breaks.insert(count) }
		} else {
			cleaned.append(character)
			if character != "\u{2060}" { count += 1 }
		}
	}
	return (cleaned, breaks)
}

	/// Append a word as one token, or — under `font-variant-caps` — as one token
	/// per ``smallCapsRuns(of:style:)`` run. The tokens touch, so they stay one
	/// word group.
	private func appendWords(_ word: String, style: ComputedStyle, href: String?, decorations: TextDecorationRuns,
	                         source: ObjectIdentifier, to tokens: inout [InlineToken]) {
		for run in Self.smallCapsRuns(of: word, style: style) {
			tokens.append(.word(run.text, run.style, href: href, decorations: decorations,
			                    source: TextSource(box: source, original: run.original)))
		}
	}

	/// Split `text` into the runs `font-variant-caps` draws it in: full-size
	/// letters alternating with synthesised small capitals — lowercase letters
	/// (and, for `all-small-caps`, capitals too) uppercased at a reduced size.
	/// Without small caps the text is one run in `style`. `original` is the
	/// text a run of small capitals was written as.
	static func smallCapsRuns(of text: String, style: ComputedStyle) -> [(text: String, style: ComputedStyle, original: String?)] {
		guard style.fontVariantCaps != .normal else { return text.isEmpty ? [] : [(text, style, nil)] }
		var smallStyle = style
		smallStyle.fontSize = style.fontSize * smallCapsScale
		var runs: [(text: String, style: ComputedStyle, original: String?)] = []
		var segment = ""
		var original = ""
		var segmentIsSmall = false
		func flush() {
			guard !segment.isEmpty else { return }
			runs.append((segment, segmentIsSmall ? smallStyle : style, segmentIsSmall ? original : nil))
			segment = ""
			original = ""
		}
		for character in text {
			let isSmall = character.isLowercase
				|| (style.fontVariantCaps == .allSmallCaps && character.isUppercase)
			if isSmall != segmentIsSmall { flush() }
			segmentIsSmall = isSmall
			segment += isSmall ? character.uppercased() : String(character)
			original.append(character)
		}
		flush()
		return runs
	}

	/// The size of a synthesised small capital relative to the font size, as
	/// WebKit draws one for a font without small-capital glyphs.
	static let smallCapsScale = 0.7

	func collectInline(_ box: Box, into tokens: inout [InlineToken], href: String?, decorations: TextDecorationRuns) {
		if let text = box as? TextBox {
			let style = text.style
			if style.whiteSpace == .pre || style.whiteSpace == .preWrap {
				// Spaces and tabs are preserved verbatim and newlines break the line.
				// They must travel inside word tokens: a `.space` token is a
				// *collapsible* separator, of which a line keeps at most one.
				//
				// `pre` never wraps, so each segment between newlines is one
				// fragment. `pre-wrap` does, so its segments are split at every
				// transition between spaces and non-spaces, giving the line builder
				// somewhere to break without discarding the spaces' width.
				let splitsRuns = style.whiteSpace.wraps
				var segment = ""
				var segmentIsSpace = false
				func flush() {
					guard !segment.isEmpty else { return }
					appendWords(segment, style: style, href: href, decorations: decorations, source: ObjectIdentifier(text), to: &tokens)
					segment = ""
				}
				for character in text.text {
					if character == "\n" {
						flush()
						tokens.append(.forcedBreak(style))
					} else if character != "\r" {
						let isSpace = character == " " || character == "\t"
						if splitsRuns, isSpace != segmentIsSpace { flush() }
						segmentIsSpace = isSpace
						segment.append(character)
					}
				}
				flush()
				return
			}
			let content = style.whiteSpace.collapsesWhitespace ? collapseWhitespace(text.text) : text.text
			var word = ""
			func flushWord() {
				if !word.isEmpty { appendWords(word, style: style, href: href, decorations: decorations, source: ObjectIdentifier(text), to: &tokens); word = "" }
			}
			for character in content {
				if character == "\n" && !style.whiteSpace.collapsesWhitespace {
					// Preserved newline (white-space: pre/pre-wrap/pre-line).
					flushWord()
					tokens.append(.forcedBreak(style))
				} else if character == " " || character == "\t" || character == "\n" {
					flushWord()
					tokens.append(.space(style, source: ObjectIdentifier(text)))
				} else {
					word.append(character)
				}
			}
			flushWord()
		} else if let inline = box as? InlineBox {
			if let image = inline.image {
				tokens.append(.image(image, inline.style, href: href, source: ObjectIdentifier(inline)))
				return
			}
			if let content = inline.atomicBlock {
				// Inside a link, the block's text and images link there too.
				if let href { BoxTreeBuilder.inheritLink(href, into: content) }
				tokens.append(.block(content, inline.style))
				return
			}
			// A <br> forces a line break.
			if inline.element?.localName == "br" {
				tokens.append(.forcedBreak(inline.style))
				return
			}
			// A <wbr> lets the line break between the words around it. Any
			// content a parser nested inside it still follows.
			if inline.element?.localName == "wbr" {
				tokens.append(.wrapOpportunity)
			}
			// Checkboxes are replaced inline content: reserve a one-em square and
			// paint it directly rather than relying on a font's symbol coverage.
			if inline.element?.localName == "input",
			   inline.element?.attributeValue("type")?.lowercased() == "checkbox" {
				tokens.append(.checkbox(
					isChecked: inline.element?.attributeValue("checked") != nil,
					style: inline.style,
					source: ObjectIdentifier(inline)))
				return
			}
			// An <a href> establishes a link for its descendant text.
			let childHref: String?
			if inline.element?.localName == "a", let linkURL = inline.element?.attributeValue("href") {
				childHref = linkURL
			} else {
				childHref = href
			}
			let source = ObjectIdentifier(inline)
			let childDecorations = TextDecorationRuns(
				underline: inline.style.underline
					? decorations.underline ?? TextDecorationRun(source: source, style: inline.style)
					: nil,
				lineThrough: inline.style.lineThrough
					? decorations.lineThrough ?? TextDecorationRun(source: source, style: inline.style)
					: nil)
			// The box's own margin, border and padding take up room on the line
			// either side of its content. (They are not painted: an inline box
			// has no background or border here.)
			let style = inline.style
			func isZero(_ length: Length) -> Bool {
				switch length {
				case .px(let value), .percent(let value): return value == 0
				case .auto: return true
				}
			}
			func isEmpty(_ edge: InlineEdge) -> Bool {
				isZero(edge.margin) && isZero(edge.padding) && edge.border == 0
			}
			let left = InlineEdge(margin: style.margin.left, padding: style.padding.left,
			                      border: style.usedBorderWidth(\.left, style: \.left), isLeading: true)
			let right = InlineEdge(margin: style.margin.right, padding: style.padding.right,
			                       border: style.usedBorderWidth(\.right, style: \.right), isLeading: false)
			if !isEmpty(left) { tokens.append(.spacer(left)) }
			for child in inline.children {
				collectInline(child, into: &tokens, href: childHref, decorations: childDecorations)
			}
			if !isEmpty(right) { tokens.append(.spacer(right)) }
		}
	}

	/// Lay out an inline-block at the origin and measure its margin box. With
	/// no width of its own it shrinks to fit its content, up to the line's width.
	func layoutAtomicBlock(_ block: BlockBox, containingWidth: Double) -> AtomicBlockMetrics {
		let style = block.style
		let marginTop = style.margin.top.resolved(percentageBasis: containingWidth) ?? 0
		let marginBottom = style.margin.bottom.resolved(percentageBasis: containingWidth) ?? 0
		let marginLeft = style.margin.left.resolved(percentageBasis: containingWidth) ?? 0
		let marginRight = style.margin.right.resolved(percentageBasis: containingWidth) ?? 0
		var available = containingWidth
		if style.width == .auto, block.image == nil, style.display != .table {
			// Shrink-to-fit (CSS 2.1 §10.3.9), measured over the margin box.
			available = min(max(minContentWidth(of: block), containingWidth), maxContentWidth(of: block))
		}
		let height = layoutBlock(block, containingWidth: available, marginX: 0, borderBoxTop: marginTop)
		// An auto margin is zero on an inline-block: undo any centring.
		let offset = marginLeft - block.x
		if abs(offset) > 0.001 { translate(block, dx: offset, dy: 0) }
		let marginBoxHeight = marginTop + height + marginBottom
		return AtomicBlockMetrics(
			width: marginLeft + block.width + marginRight, height: marginBoxHeight,
			baseline: lastBaseline(in: block) ?? marginBoxHeight)
	}

	/// The baseline of the last line in a laid-out block, in its coordinates.
	private func lastBaseline(in block: BlockBox) -> Double? {
		if block.establishesInlineContext {
			return block.lines.last.map { $0.y + $0.baseline }
		}
		for child in block.children.reversed() {
			if let childBlock = child as? BlockBox, childBlock.image == nil, let baseline = lastBaseline(in: childBlock) {
				return baseline
			}
		}
		return nil
	}

	/// Move a laid-out block and everything in it.
	func translate(_ block: BlockBox, dx: Double, dy: Double) {
		block.x += dx
		block.y += dy
		for line in block.lines {
			line.x += dx
			line.y += dy
			for index in line.fragments.indices {
				line.fragments[index].x += dx
				line.fragments[index].y += dy
				line.fragments[index].baseline += dy
				if case .block(let inner, _, _) = line.fragments[index].inlineControl {
					translate(inner, dx: dx, dy: dy)
				}
			}
		}
		if !block.establishesInlineContext {
			for child in block.children {
				if let childBlock = child as? BlockBox { translate(childBlock, dx: dx, dy: dy) }
			}
		}
	}

	/// A finished line's height and the distance from its top to the baseline.
	/// Text sets them: the tallest line-height, with the text box centred in it
	/// (half-leading). A line of nothing but images still has the block's own
	/// text metrics — its `strut` — as browsers give it, and the images then
	/// stretch it to fit.
	private func lineMetrics(_ fragments: inout [TextFragment], strut: ComputedStyle) -> (height: Double, baselineFromTop: Double) {
		let textStyles = fragments.filter { !$0.isReplaced }.map(\.style)
		let metricStyles = textStyles.isEmpty ? [strut] : textStyles
		var lineHeight = metricStyles.map { $0.resolvedLineHeight() }.max() ?? 0
		let ascent = metricStyles.map { fonts.font(for: $0).ascent(size: $0.fontSize) }.max() ?? 0
		let descent = metricStyles.map { fonts.font(for: $0).descent(size: $0.fontSize) }.max() ?? 0
		var baselineFromTop = ascent + (lineHeight - ascent - descent) / 2
		if fragments.contains(where: \.isReplaced) {
			placeReplacedFragments(&fragments, lineHeight: &lineHeight, baselineFromTop: &baselineFromTop,
			                       textAscent: ascent, textDescent: descent)
		}
		return (lineHeight, baselineFromTop)
	}

	/// Fit a line's images and inline-blocks into it: grow the line until every
	/// one's margin box fits where its `vertical-align` puts it, then record
	/// how far below the line's top each one starts.
	private func placeReplacedFragments(_ fragments: inout [TextFragment], lineHeight: inout Double,
	                                    baselineFromTop: inout Double, textAscent: Double, textDescent: Double) {
		// `middle` centres a box on the baseline raised by half an x-height,
		// taken as the usual half an em.
		func middleLift(_ style: ComputedStyle) -> Double { style.fontSize * 0.25 }
		/// The margin-box height of an atomic fragment and how much of it lies
		/// above its baseline: all of an image, down to its last line for a block.
		func size(of fragment: TextFragment) -> (height: Double, ascent: Double)? {
			switch fragment.inlineControl {
			case .image(_, let metrics, _): return (metrics.height, metrics.height)
			case .block(_, let metrics, _): return (metrics.height, metrics.baseline)
			case .checkbox, nil: return nil
			}
		}

		var above = baselineFromTop
		var below = lineHeight - baselineFromTop
		for fragment in fragments {
			guard let (height, ascent) = size(of: fragment) else { continue }
			switch fragment.style.verticalAlign {
			case .middle:
				above = max(above, height / 2 + middleLift(fragment.style))
				below = max(below, height / 2 - middleLift(fragment.style))
			case .textTop:
				below = max(below, height - textAscent)
			case .textBottom:
				above = max(above, height - textDescent)
			case .top, .bottom:
				break // aligned to the line's edges, once those are known
			case .baseline, .sub:
				above = max(above, ascent)
				below = max(below, height - ascent)
			}
		}
		for fragment in fragments {
			guard let (height, _) = size(of: fragment) else { continue }
			switch fragment.style.verticalAlign {
			case .top: below = max(below, height - above)
			case .bottom: above = max(above, height - below)
			default: break
			}
		}
		lineHeight = above + below
		baselineFromTop = above

		for index in fragments.indices {
			guard let (height, ascent) = size(of: fragments[index]) else { continue }
			let style = fragments[index].style
			let top: Double
			switch style.verticalAlign {
			case .middle: top = above - height / 2 - middleLift(style)
			case .textTop: top = above - textAscent
			case .textBottom: top = above + textDescent - height
			case .top: top = 0
			case .bottom: top = lineHeight - height
			case .baseline, .sub: top = above - ascent
			}
			switch fragments[index].inlineControl {
			case .image(let image, let metrics, _): fragments[index].inlineControl = .image(image, metrics, top: top)
			case .block(let block, let metrics, _): fragments[index].inlineControl = .block(block, metrics, top: top)
			case .checkbox, nil: break
			}
		}
	}

	private func collapseWhitespace(_ text: String) -> String {
		var result = ""
		var previousWasSpace = false
		for character in text {
			let isSpace = character == " " || character == "\t" || character == "\n" || character == "\r"
			if isSpace {
				if !previousWasSpace { result.append(" ") }
				previousWasSpace = true
			} else {
				result.append(character)
				previousWasSpace = false
			}
		}
		return result
	}
}

private extension TextFragment {
	var carriesPreservedWhitespace: Bool {
		guard style.whiteSpace == .pre || style.whiteSpace == .preWrap else { return false }
		return text.first == " " || text.first == "\t" || text.last == " " || text.last == "\t"
	}
}
