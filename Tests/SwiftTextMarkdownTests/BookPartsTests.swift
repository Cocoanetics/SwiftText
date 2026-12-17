import Testing
@testable import SwiftTextMarkdown

@Suite("Book parts")
struct BookPartsTests {
	@Test("chapters after a part sit one level deeper, up to the next part or the back matter")
	func nesting() {
		let headings: [(level: Int, classes: [String])] = [
			(1, ["introduction"]),
			(1, ["part"]), (1, []), (2, []), (1, []),
			(1, ["part"]), (1, []),
			(1, ["backmatter"]), (1, [])
		]
		#expect(BookParts.nestedLevels(headings) == [1, 1, 2, 3, 2, 1, 2, 1, 1])
	}

	@Test("an unlisted part ends the part before it and groups nothing")
	func unlistedPart() {
		let headings: [(level: Int, classes: [String])] = [(1, ["part"]), (1, []), (1, ["part", "unlisted"]), (1, [])]
		#expect(BookParts.nestedLevels(headings) == [1, 2, 1, 1])
	}

	@Test("a heading above the part's level ends it")
	func higherHeadingEndsPart() {
		let headings: [(level: Int, classes: [String])] = [(2, ["part"]), (2, []), (1, []), (2, [])]
		#expect(BookParts.nestedLevels(headings) == [2, 3, 1, 2])
	}

	@Test("a short label before the colon is the part's label")
	func label() {
		#expect(BookParts.label(of: "Part I: Beginnings")! == ("Part I", ": ", "Beginnings"))
		#expect(BookParts.label(of: "Teil 2: Wo Sie stehen")! == ("Teil 2", ": ", "Wo Sie stehen"))
		// French spacing, with a no-break space before the colon, is kept as written.
		#expect(BookParts.label(of: "Partie I\u{00A0}: Les débuts")! == ("Partie I", "\u{00A0}: ", "Les débuts"))
		#expect(BookParts.label(of: "Part 1:2 Ratio") == nil)
		#expect(BookParts.label(of: "Beginnings") == nil)
		#expect(BookParts.label(of: "A rather long part label: Title") == nil)
	}

	@Test("a part heading's label gets its own span; the separator stays in the text")
	func renderedLabel() {
		let html = SwiftMarkdownHTMLRenderer.convert("# Part I: *Beginnings* {.part}", options: [.headingIDs])
		#expect(html == #"<h1 id="part-i-beginnings" class="part"><span class="part-label">Part I<span class="part-separator">: </span></span><em>Beginnings</em></h1>"#)
		#expect(SwiftMarkdownHTMLRenderer.convert("# Part I: Beginnings") == "<h1>Part I: Beginnings</h1>")
		#expect(SwiftMarkdownHTMLRenderer.convert("# Beginnings {.part}") == #"<h1 class="part">Beginnings</h1>"#)
		// The space before inline formatting after the label is kept.
		#expect(SwiftMarkdownHTMLRenderer.convert("# Part I: The *Beginning* {.part}").hasSuffix("</span></span>The <em>Beginning</em></h1>"))
		#expect(SwiftMarkdownHTMLRenderer.convert("# Partie I : Les débuts {.part}").contains(#"Partie I<span class="part-separator"> : </span></span>Les débuts"#))
	}
}
