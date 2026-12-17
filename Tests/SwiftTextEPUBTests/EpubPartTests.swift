import Foundation
import Testing
@testable import SwiftTextEPUB

@Suite("EPUB parts")
struct EpubPartTests {
	static let book = """
	# Part I: Beginnings {.part}

	# Chapter 1: First
	Text.

	## Section 1.1
	Text.

	# Chapter 2: Second
	Text.

	# Part II: Endings {.part}

	# Chapter 3: Third
	Text.

	# Notes {.backmatter}
	Notes.
	"""

	/// The nav's `<li>` titles with their nesting depth (0 = top level), in order.
	private func navEntries(_ nav: String) -> [(depth: Int, title: String)] {
		guard let start = nav.range(of: "<nav epub:type=\"toc\""), let end = nav.range(of: "</nav>", range: start.upperBound..<nav.endIndex) else { return [] }
		var depth = -1
		var result: [(depth: Int, title: String)] = []
		var rest = nav[start.upperBound..<end.lowerBound]
		while let tag = rest.range(of: #"<(/?)(ol|a)\b[^>]*>"#, options: .regularExpression) {
			let text = rest[tag]
			if text == "<ol>" { depth += 1 } else if text == "</ol>" { depth -= 1 } else if text.hasPrefix("<a"),
			                                                                              let close = rest.range(of: "</a>", range: tag.upperBound..<rest.endIndex) {
				result.append((depth, String(rest[tag.upperBound..<close.lowerBound])))
			}
			rest = rest[tag.upperBound...]
		}
		return result
	}

	@Test("the nav nests each part's chapters under it; back matter after the last part stays outside")
	func nav() {
		let files = MarkdownToEpub.makeFiles(Self.book, metadata: fixedMetadata(), options: EpubOptions(tocDepth: 1))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		expectWellFormedXML(nav, "nav")
		let entries = navEntries(nav).map { "\($0.depth) \($0.title)" }
		#expect(entries == ["0 Part I: Beginnings", "1 Chapter 1: First", "2 Section 1.1", "1 Chapter 2: Second",
		                    "0 Part II: Endings", "1 Chapter 3: Third", "0 Notes"])
	}

	@Test("the NCX nests each part's chapters inside its navPoint")
	func ncx() {
		let files = MarkdownToEpub.makeFiles(Self.book, metadata: fixedMetadata(), options: EpubOptions())
		let ncx = string(file(files, "OEBPS/toc.ncx"))
		expectWellFormedXML(ncx, "ncx")
		#expect(ncx.contains(#"<meta name="dtb:depth" content="2"/>"#))
		let compact = ncx.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
		#expect(compact.contains("""
		<text>Part I: Beginnings</text></navLabel> <content src="text/ch001.xhtml"/> <navPoint id="navPoint-2" playOrder="2"> \
		<navLabel><text>Chapter 1: First</text></navLabel> <content src="text/ch002.xhtml"/> </navPoint> \
		<navPoint id="navPoint-3" playOrder="3"> <navLabel><text>Chapter 2: Second</text></navLabel> <content src="text/ch003.xhtml"/> </navPoint> </navPoint>
		"""), "\(compact)")
		#expect(compact.contains(#"<content src="text/ch005.xhtml"/> </navPoint> </navPoint> <navPoint id="navPoint-6" playOrder="6"> <navLabel><text>Notes</text>"#))
	}

	@Test("a part's chapter file marks the label for the part page")
	func partPage() {
		let files = MarkdownToEpub.makeFiles(Self.book, metadata: fixedMetadata(), options: EpubOptions())
		let part = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(part.contains(#"<section epub:type="part" role="doc-part" class="part">"#))
		#expect(part.contains(#"<span class="part-label">Part I<span class="part-separator">: </span></span>Beginnings</h1>"#))
		#expect(string(file(files, "OEBPS/styles/stylesheet.css")).contains(".part-label {"))
	}

	@Test("an unlisted part leaves its chapters at the top level")
	func unlistedPart() {
		let markdown = "# Part I {.part}\n\n# One\nText.\n\n# Hidden part {.part .unlisted}\n\n# Two\nText."
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions())
		#expect(navEntries(string(file(files, "OEBPS/nav.xhtml"))).map { "\($0.depth) \($0.title)" } == ["0 Part I", "1 One", "0 Two"])
	}

	#if os(macOS) || os(Linux) || os(Windows)
	@Test("epubcheck accepts nested parts", .enabled(if: epubcheckAvailable))
	func epubcheckParts() throws {
		let data = try MarkdownToEpub.makeData(Self.book, metadata: fixedMetadata(), options: EpubOptions(tocDepth: 1))
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("swifttext-parts-\(UUID().uuidString).epub")
		try data.write(to: url)
		defer { try? FileManager.default.removeItem(at: url) }
		let output = try runEpubcheck(url)
		#expect(output.status == 0, "epubcheck failed:\n\(output.text)")
	}
	#endif
}
