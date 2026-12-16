import Foundation
import Testing
@testable import SwiftTextEPUB

@Suite("EPUB structural semantics")
struct EpubSemanticsTests {
	static let book = """
	An epigraph.

	# Copyright {.copyright}
	All rights reserved.

	# Dedication {.dedication}
	For someone.

	# Introduction {.introduction}
	Text.

	# Part I: Beginnings {.part}

	# Chapter 1: First
	Text.

	# Acknowledgements {.acknowledgements}
	Thanks.

	# Notes {.backmatter}
	Notes.

	# Second Dedication {.dedication}
	For someone else.
	"""

	/// The section start tag and `<body>` start tag of chapter `index` (1-based).
	private func tags(_ files: [EpubFile], _ index: Int) -> (body: String, section: String) {
		let xhtml = string(file(files, String(format: "OEBPS/text/ch%03d.xhtml", index)))
		func tag(_ name: String) -> String {
			guard let start = xhtml.range(of: "<\(name)"), let end = xhtml[start.lowerBound...].firstIndex(of: ">") else { return "" }
			return String(xhtml[start.lowerBound...end])
		}
		return (tag("body"), tag("section"))
	}

	@Test("Heading classes map to epub:type, DPUB-ARIA roles and front/body/back matter")
	func classMapping() {
		let files = MarkdownToEpub.makeFiles(Self.book, metadata: fixedMetadata(), options: EpubOptions())
		let expected: [(body: String, section: String)] = [
			(#"<body epub:type="frontmatter">"#, #"<section epub:type="frontmatter">"#),
			(#"<body epub:type="frontmatter">"#, #"<section epub:type="copyright-page" class="copyright">"#),
			(#"<body epub:type="frontmatter">"#, #"<section epub:type="dedication" role="doc-dedication" class="dedication">"#),
			(#"<body epub:type="frontmatter">"#, #"<section epub:type="introduction" role="doc-introduction" class="introduction">"#),
			(#"<body epub:type="bodymatter">"#, #"<section epub:type="part" role="doc-part" class="part">"#),
			(#"<body epub:type="bodymatter">"#, #"<section epub:type="chapter" role="doc-chapter">"#),
			(#"<body epub:type="backmatter">"#, #"<section epub:type="acknowledgments" role="doc-acknowledgments" class="acknowledgements">"#),
			(#"<body epub:type="backmatter">"#, #"<section class="backmatter">"#),
			(#"<body epub:type="backmatter">"#, #"<section epub:type="dedication" role="doc-dedication" class="dedication">"#)
		]
		for (index, expectation) in expected.enumerated() {
			let actual = tags(files, index + 1)
			#expect(actual.body == expectation.body, "ch\(index + 1)")
			#expect(actual.section == expectation.section, "ch\(index + 1)")
		}
		// The bodymatter landmark skips front matter that has a heading.
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains(#"<a href="text/ch005.xhtml" epub:type="bodymatter">"#))
		for file in files where file.path.hasSuffix(".xhtml") {
			expectWellFormedXML(string(file), file.path)
		}
	}

	@Test("The American spelling of acknowledgments is accepted too")
	func acknowledgmentsSpelling() {
		let files = MarkdownToEpub.makeFiles("# Thanks {.acknowledgments}\n\nThanks.\n\n# One\n\nText.", metadata: fixedMetadata(), options: EpubOptions())
		let first = tags(files, 1)
		#expect(first.body == #"<body epub:type="frontmatter">"#)
		#expect(first.section == #"<section epub:type="acknowledgments" role="doc-acknowledgments" class="acknowledgments">"#)
	}

	@Test("A book without chapter or part leaves out the bodymatter landmark")
	func noBodyChapter() {
		let files = MarkdownToEpub.makeFiles("# For You {.dedication}\n\nFor someone.", metadata: fixedMetadata(), options: EpubOptions())
		#expect(tags(files, 1).body == #"<body epub:type="frontmatter">"#)
		#expect(!string(file(files, "OEBPS/nav.xhtml")).contains(#"epub:type="bodymatter""#))
	}

	#if os(macOS) || os(Linux) || os(Windows)
	@Test("epubcheck accepts the structural semantics and the cover's accessible name", .enabled(if: epubcheckAvailable))
	func epubcheckSemantics() throws {
		let metadata = fixedMetadata(coverImage: EpubTests.onePixelPNG, coverImageFilename: "cover.png")
		let data = try MarkdownToEpub.makeData(Self.book, metadata: metadata, options: EpubOptions())
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("swifttext-semantics-\(UUID().uuidString).epub")
		try data.write(to: url)
		defer { try? FileManager.default.removeItem(at: url) }
		let output = try runEpubcheck(url)
		#expect(output.status == 0, "epubcheck failed:\n\(output.text)")
	}
	#endif
}
