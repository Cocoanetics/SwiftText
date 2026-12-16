import Testing
@testable import SwiftTextEPUB

@Suite("EPUB Markdown attributes")
struct EpubAttributeTests {
	@Test("Heading images retain their own attributes and clean chapter titles")
	func headingImages() {
		let files = MarkdownToEpub.makeFiles("# ![Logo](logo.png){.logo width=100}", metadata: fixedMetadata(), options: EpubOptions())
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains("<title>Logo</title>"))
		#expect(chapter.contains(#"<h1 id="logo"><img src="logo.png" alt="Logo" class="logo" width="100" /></h1>"#))
		#expect(chapter.contains(#"<section epub:type="chapter">"#))
		#expect(string(file(files, "OEBPS/nav.xhtml")).contains(">Logo</a>"))
	}

	@Test("Chapter classes survive on sections and headings; unlisted chapters stay in the spine")
	func chapterAttributes() {
		let source = """
		# Copyright {.prelim .copyright}
		Published by Example Press
		# Thanks {.unlisted}
		Thank you.

		# Main {.unnumbered}

		## Hidden {.unlisted}

		## Visible {#visible .section}

		![A mark](mark.svg){.centre width=35% height=42}

		::: {.book .centre}
		A centred line[^1]
		:::

		[^1]: A footnote.
		"""
		let files = MarkdownToEpub.makeFiles(source, metadata: fixedMetadata(), options: EpubOptions(tocDepth: 1))
		let copyright = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(copyright.contains(#"<title>Copyright</title>"#))
		#expect(copyright.contains(#"<section epub:type="chapter" class="prelim copyright">"#))
		#expect(copyright.contains(#"<h1 id="copyright" class="prelim copyright">Copyright</h1>"#))
		let thanks = string(file(files, "OEBPS/text/ch002.xhtml"))
		#expect(thanks.contains(#"<h1 id="thanks" class="unlisted">Thanks</h1>"#))
		let main = string(file(files, "OEBPS/text/ch003.xhtml"))
		#expect(main.contains(#"<img src="mark.svg" alt="A mark" class="centre" width="35%" height="42" />"#))
		#expect(main.contains(#"<div class="book centre">"#))
		#expect(!main.contains(":::"))
		for path in ["OEBPS/nav.xhtml", "OEBPS/toc.ncx"] {
			let nav = string(file(files, path))
			#expect(!nav.contains(">Thanks<"))
			#expect(!nav.contains(">Hidden<"))
			#expect(nav.contains(">Copyright<"))
			#expect(nav.contains(">Main<"))
			#expect(nav.contains("ch003.xhtml#visible"))
		}
		let opf = string(file(files, "OEBPS/content.opf"))
		#expect(opf.contains(#"<itemref idref="ch002""#))
		for file in files where file.path.hasSuffix(".xhtml") || file.path.hasSuffix(".ncx") {
			expectWellFormedXML(string(file), file.path)
		}
	}
}
