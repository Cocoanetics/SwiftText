import Testing
@testable import SwiftTextEPUB

@Suite("EPUB Markdown attributes")
struct EpubAttributeTests {
	@Test("A fenced div around a chapter is recognised before splitting")
	func divAroundChapter() {
		let files = MarkdownToEpub.makeFiles("::: centre\n# Chapter\nBody\n:::", metadata: fixedMetadata(), options: EpubOptions())
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains("<title>Chapter</title>"))
		#expect(chapter.contains("<div class=\"centre\">\n<h1 id=\"chapter\">Chapter</h1>\n<p>Body</p>\n</div>"))
		#expect(!files.contains { $0.path == "OEBPS/text/ch002.xhtml" })
		#expect(string(file(files, "OEBPS/nav.xhtml")).contains(">Chapter</a>"))
		expectWellFormedXML(chapter, "chapter in div")
	}

	@Test("Nested divs spanning chapters retain wrappers, titles, nav and footnotes")
	func divsAcrossChapters() {
		let source = """
		::: {.book .centre}
		## First {.first}
		### Section {#section .section}
		First body[^1].

		::: inner
		## Second {.second .unlisted}
		Second body.
		:::

		## Third
		Third body.
		:::

		## Outside
		Outside body.

		[^1]: A footnote.
		"""
		let files = MarkdownToEpub.makeFiles(source, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2, tocDepth: 1))
		let first = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(first.contains("<title>First</title>"))
		#expect(first.contains(#"<section epub:type="chapter" class="first">"#))
		#expect(first.contains("A footnote."))
		let second = string(file(files, "OEBPS/text/ch002.xhtml"))
		#expect(second.contains("<title>Second</title>"))
		#expect(second.contains("<div class=\"inner\">\n<h2 id=\"second\" class=\"second unlisted\">"))
		let third = string(file(files, "OEBPS/text/ch003.xhtml"))
		#expect(third.contains("<title>Third</title>"))
		#expect(!third.contains(#"class="inner""#))
		for chapter in [first, second, third] {
			#expect(chapter.contains(#"<div class="book centre">"#))
			#expect(!chapter.contains(":::"))
			expectWellFormedXML(chapter, "split div")
		}
		let outside = string(file(files, "OEBPS/text/ch004.xhtml"))
		#expect(outside.contains("Outside body."))
		#expect(!outside.contains("<div"))
		for path in ["OEBPS/nav.xhtml", "OEBPS/toc.ncx"] {
			let nav = string(file(files, path))
			#expect(nav.contains(">First<"))
			#expect(!nav.contains(">Second<"))
			#expect(nav.contains(">Third<"))
			#expect(nav.contains(">Outside<"))
			#expect(nav.contains("ch001.xhtml#section"))
		}
	}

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
