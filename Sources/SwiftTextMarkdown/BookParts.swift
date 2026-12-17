import Foundation

/// Parts of a book: a heading marked `{.part}` groups the chapters after it in
/// every table of contents (EPUB nav and NCX, the HTML/PDF contents, the PDF
/// outline). The rule is shared so all of them nest the same chapters.
public enum BookParts {
	/// Chapter classes of the back matter (and the pages that float to it after
	/// the first chapter, as in the EPUB semantics): a heading of the part's level
	/// with one of them ends the part, so an appendix or acknowledgements after
	/// the last part is not listed inside it.
	public static let endingClasses: Set<String> = ["backmatter", "copyright", "dedication", "acknowledgements", "acknowledgments"]

	/// Whether a heading with these classes opens a part.
	public static func isPart(_ classes: [String]) -> Bool {
		classes.contains("part")
	}

	/// The level each heading takes in a nested table of contents: a heading
	/// inside a part sits one level deeper, so the chapters of the part's level
	/// nest under it. A part runs to the next part, a heading above its level, or
	/// a heading of its level carrying a class in ``endingClasses``. An
	/// `{.unlisted}` part is not shown, so it ends the part before it and groups
	/// nothing.
	public static func nestedLevels(_ headings: [(level: Int, classes: [String])]) -> [Int] {
		var partLevel: Int?
		return headings.map { heading in
			if isPart(heading.classes) {
				partLevel = heading.classes.contains("unlisted") ? nil : heading.level
				return heading.level
			}
			if let level = partLevel, heading.level < level || (heading.level == level && heading.classes.contains(where: endingClasses.contains)) {
				partLevel = nil
			}
			return partLevel == nil ? heading.level : heading.level + 1
		}
	}

	/// Splits a part title such as `Part I: Beginnings` into its label (`Part I`),
	/// the separator as written (`: `, or ` : ` with French spacing) and the text
	/// after it, so the label can stand above the title on the part's page. The
	/// label is the text before the first colon that is followed by a space, and has
	/// at most three words; `nil` when the title has no such label.
	public static func label(of title: String) -> (label: String, separator: String, rest: String)? {
		guard let colon = title.indices.first(where: { title[$0] == ":" && title[title.index(after: $0)...].first?.isWhitespace == true }),
		      let labelEnd = title[..<colon].lastIndex(where: { !$0.isWhitespace }) else { return nil }
		let labelStart = title.firstIndex { !$0.isWhitespace } ?? labelEnd
		let label = title[labelStart...labelEnd]
		guard label.split(whereSeparator: \.isWhitespace).count <= 3,
		      label.allSatisfy({ $0.isLetter || $0.isNumber || $0.isWhitespace || $0 == "." }) else { return nil }
		// The separator takes the space after the colon; a trailing space of the rest
		// stays, as it separates inline formatting that follows.
		let restStart = title[title.index(after: colon)...].firstIndex { !$0.isWhitespace } ?? title.endIndex
		return (String(label), String(title[title.index(after: labelEnd)..<restStart]), String(title[restStart...]))
	}
}
