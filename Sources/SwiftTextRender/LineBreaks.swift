//  LineBreaks.swift
//  SwiftTextRender
//
//  Where a line may break. Words that touch — the style changes inside a word
//  or right before its punctuation — form a word group, and a group breaks
//  only where UAX #14 breaks its joined text: a style change is no break
//  opportunity. Layout and min-content sizing both cut groups this way.

import Foundation
import SwiftTextCSS
#if canImport(Darwin)
import CoreFoundation
#endif

func preferredLineBreakOffsets(in word: String) -> Set<Int> {
	#if canImport(Darwin)
	let string = word as CFString
	let length = CFStringGetLength(string)
	let tokenizer = CFStringTokenizerCreate(nil, string, CFRange(location: 0, length: length),
	                                        kCFStringTokenizerUnitLineBreak, nil)
	var offsets = Set<Int>()
	while CFStringTokenizerAdvanceToNextToken(tokenizer).rawValue != 0 {
		let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
		let offset = range.location + range.length
		if offset < length { offsets.insert(offset) }
	}
	return offsets
	#else
	// Core Foundation's line-break tokenizer is Darwin-only. Keep the
	// portable engines consistent for the common UAX #14 HY/SY cases.
	let breakAfter: Set<UInt32> = [
		0x002D, // HYPHEN-MINUS (HY)
		0x002F, // SOLIDUS (SY)
		0x058A, 0x05BE, 0x1400, 0x2010, 0x2012, 0x2013, 0x2014, 0x2E17, 0x2E40
	]
	let length = word.utf16.count
	var utf16Offset = 0
	var offsets = Set<Int>()
	for character in word {
		// UAX #14 WJ: neither side of WORD JOINER is a break opportunity.
		if character == "\u{2060}" { offsets.remove(utf16Offset) }
		utf16Offset += character.utf16.count
		if utf16Offset < length,
		   character.unicodeScalars.count == 1,
		   let scalar = character.unicodeScalars.first,
		   breakAfter.contains(scalar.value) {
			offsets.insert(utf16Offset)
		}
	}
	return offsets
	#endif
}

extension LayoutEngine {

	/// A share of a word's text in one font, measured.
	struct TextPiece {
		let text: String
		let font: Font
		let width: Double
		/// The source text behind `text`, in order, when what is drawn differs from
		/// it: shaped Arabic, synthesised small capitals, an added hyphen. Measuring
		/// a word gives one entry per character of `text`, so it can be cut anywhere.
		var sources: [String]?

		var sourceText: String { sources?.joined() ?? text }
	}

	/// A word token measured for the line.
	struct MeasuredWord {
		let style: ComputedStyle
		let href: String?
		let decorations: TextDecorationRuns
		let source: TextSource?
		let level: UInt8
		/// The visible text in runs of one font. Soft hyphens and word joiners
		/// have left it.
		let pieces: [TextPiece]
		/// Character offsets into the visible text where a soft hyphen stood.
		let softHyphenBreaks: Set<Int>
		/// Character offsets into the visible text a WORD JOINER keeps from breaking.
		let joinedOffsets: Set<Int>
	}

	/// A member of a word group: a word, or the edge of an inline box that
	/// opens or closes between its words.
	enum WordGroupPart {
		case word(MeasuredWord)
		/// The margin, border and padding of one side of an inline box.
		case edge(InlineEdge, width: Double)

		var width: Double {
			switch self {
			case .word(let word): return word.pieces.reduce(0) { $0 + $1.width }
			case .edge(_, let width): return width
			}
		}
	}

	/// The tokens of the word group that starts at `start`, or nil when none
	/// starts there. Words that touch — the style changes inside a word or right
	/// before its punctuation — make one group, which breaks only where its
	/// joined text may (see `WordGroupBreaks`). The group takes the inline box
	/// edges between its words, the start edges before its first word and the
	/// end edges after its last. Preserved spaces are a group of their own, and
	/// a `<wbr>` ends a group.
	static func wordGroup(in tokens: [InlineToken], from start: Int) -> Range<Int>? {
		func isPreservedSpace(_ text: String) -> Bool { text.allSatisfy { $0 == " " || $0 == "\t" } }
		var first = start
		while first < tokens.count, case .spacer(let edge) = tokens[first], edge.isLeading { first += 1 }
		guard first < tokens.count, case .word(let text, _, _, _, _) = tokens[first] else { return nil }
		if isPreservedSpace(text) { return first == start ? start ..< start + 1 : nil }
		var end = first + 1
		var next = end
		scan: while next < tokens.count {
			switch tokens[next] {
			case .spacer:
				next += 1
			case .word(let text, _, _, _, _) where !isPreservedSpace(text):
				next += 1
				end = next
			default:
				break scan
			}
		}
		while end < tokens.count, case .spacer(let edge) = tokens[end], !edge.isLeading { end += 1 }
		return start ..< end
	}

	/// A word group cut for breaking: units of one character, or one inline box
	/// edge each, and the units a line may start with.
	struct WordGroupBreaks {
		struct Unit {
			let text: String
			/// Nil for an inline box edge, which advances the pen and paints nothing.
			let font: Font?
			let width: Double
			/// Index of the part of the group it comes from.
			let part: Int
			/// The source text `text` was made from (see `TextPiece.sources`).
			var source = ""
		}

		let units: [Unit]
		/// The indices of the units a line may start with: where UAX #14 breaks
		/// the group's joined text, at soft hyphens, and at hyphenation points
		/// when `hyphenating`. The text after a break decides whether the line
		/// may end there: it must wrap, and `word-break: break-all` leaves it
		/// only emergency breaks. With `breakingAnywhere`, as min-content sizing
		/// counts them, a line also ends between any two characters before text
		/// under `word-break: break-all` or `overflow-wrap: anywhere`, wherever
		/// the style changes.
		let breaks: Set<Int>
		/// The breaks that end the line with an added hyphen, each with the part
		/// whose style the hyphen takes: the soft hyphen's own text, or else the
		/// word a hyphenation point ends.
		let hyphenBreaks: [Int: Int]

		init(_ parts: [WordGroupPart], hyphenating: Bool, breakingAnywhere: Bool = false) {
			var units: [Unit] = []
			// The units that carry text, and where each part's text starts among them.
			var textUnits: [Int] = []
			var textStarts: [Int] = []
			for (index, part) in parts.enumerated() {
				textStarts.append(textUnits.count)
				switch part {
				case .edge(_, let width):
					units.append(Unit(text: "", font: nil, width: width, part: index))
				case .word(let word):
					for piece in word.pieces {
						for (offset, character) in piece.text.enumerated() {
							let text = String(character)
							let width = piece.font.width(of: text, size: word.style.fontSize)
								+ word.style.letterSpacing * Double(text.unicodeScalars.count)
							textUnits.append(units.count)
							units.append(Unit(text: text, font: piece.font, width: width, part: index,
							                  source: piece.sources?[offset] ?? text))
						}
					}
				}
			}
			func word(atText offset: Int) -> MeasuredWord? {
				guard case .word(let word) = parts[units[textUnits[offset]].part] else { return nil }
				return word
			}

			// Break opportunities, as the number of text units before them.
			let text = textUnits.map { units[$0].text }.joined()
			var textOffsets: [Int: Int] = [:] // UTF-16 offset into `text` → text units before it
			var utf16Offset = 0
			for (index, unit) in textUnits.enumerated() {
				utf16Offset += units[unit].text.utf16.count
				textOffsets[utf16Offset] = index + 1
			}
			let soft = Set(preferredLineBreakOffsets(in: text).compactMap { textOffsets[$0] })
			// Each soft hyphen with the part it stands in: a soft hyphen that opens
			// a word right after a style change still belongs to that word's text.
			var softHyphens: [Int: Int] = [:]
			var joined = Set<Int>()
			for (index, part) in parts.enumerated() {
				guard case .word(let word) = part else { continue }
				for offset in word.softHyphenBreaks { softHyphens[textStarts[index] + offset] = index }
				joined.formUnion(word.joinedOffsets.map { textStarts[index] + $0 })
			}
			var hyphens = Set(softHyphens.keys)
			if hyphenating {
				// The language's patterns run over the whole group, so a word whose
				// style changes midway hyphenates as one. A point counts where the
				// text on both sides of it is set in that language with `hyphens: auto`.
				var characterOffsets = [0] // UTF-16 offset of each character boundary in `text`
				for character in text {
					characterOffsets.append((characterOffsets.last ?? 0) + character.utf16.count)
				}
				let languages = Set(parts.compactMap { part -> String? in
					guard case .word(let word) = part, word.style.hyphens == .auto else { return nil }
					return word.style.language
				})
				for language in languages {
					guard let hyphenator = Hyphenator.forLanguage(language) else { continue }
					for offset in hyphenator.breakOffsets(in: text) where offset < characterOffsets.count {
						guard let point = textOffsets[characterOffsets[offset]], point < textUnits.count else { continue }
						let sides = [word(atText: point - 1), word(atText: point)]
						if sides.allSatisfy({ $0?.style.hyphens == .auto && $0?.style.language == language }) {
							hyphens.insert(point)
						}
					}
				}
			}
			hyphens.subtract(soft)

			var breaks = Set<Int>()
			var hyphenBreaks: [Int: Int] = [:]
			for offset in textUnits.indices.dropFirst() {
				guard let after = word(atText: offset), after.style.whiteSpace.wraps else { continue }
				let opportunity = after.style.wordBreak != .breakAll && !joined.contains(offset)
					&& (soft.contains(offset) || hyphens.contains(offset))
				let anywhere = breakingAnywhere
					&& (after.style.wordBreak == .breakAll || after.style.overflowWrap == .anywhere)
				guard opportunity || anywhere else { continue }
				// The line keeps the end edges after its text and leaves start edges
				// to the next line, with the text they open.
				var position = textUnits[offset - 1] + 1
				while position < units.count, case .edge(let edge, _) = parts[units[position].part], !edge.isLeading {
					position += 1
				}
				breaks.insert(position)
				if !anywhere, hyphens.contains(offset) {
					hyphenBreaks[position] = softHyphens[offset] ?? units[textUnits[offset - 1]].part
				}
			}
			self.units = units
			self.breaks = breaks
			self.hyphenBreaks = hyphenBreaks
		}
	}
}
