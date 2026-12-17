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

	/// Splits a part title such as `Part I: Beginnings` into its label (`Part I`)
	/// and the text after the `: `, so the label can stand above the title on the
	/// part's page. The label is the text before the first `: ` and has at most
	/// three words; `nil` when the title has no such label.
	public static func label(of title: String) -> (label: String, rest: String)? {
		guard let colon = title.range(of: ": ") else { return nil }
		let label = title[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
		guard !label.isEmpty, label.split(separator: " ").count <= 3,
		      label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == " " || $0 == "." }) else { return nil }
		// Only leading space goes: the trailing space separates inline formatting that follows.
		return (label, String(title[colon.upperBound...].drop { $0 == " " || $0 == "\t" }))
	}
}
