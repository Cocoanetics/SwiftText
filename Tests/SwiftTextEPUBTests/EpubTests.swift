//  EpubTests.swift
//  SwiftTextEPUBTests

import Foundation
import Testing
@testable import SwiftTextEPUB
import Markdown
import SwiftTextMarkdown

@Suite("Markdown → EPUB")
struct EpubTests {

	// A minimal valid 1×1 PNG, for cover tests.
	static let onePixelPNG = Data(base64Encoded:
		"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==")!

	// MARK: - OCF container

	@Test("mimetype is the first entry, stored, with the exact media type")
	func mimetypeFirst() {
		let files = MarkdownToEpub.makeFiles("# Chapter\n\nBody.", metadata: fixedMetadata(), options: EpubOptions())
		let first = files.first
		#expect(first?.path == "mimetype")
		#expect(first?.compression == .stored)
		#expect(string(first) == "application/epub+zip")
	}

	@Test("the built archive puts mimetype first and stored (byte level)")
	func archiveMimetypeBytes() throws {
		let data = try MarkdownToEpub.makeData("# Chapter\n\nBody.", metadata: fixedMetadata(), options: EpubOptions())
		let bytes = [UInt8](data)
		// Local file header signature "PK\x03\x04".
		#expect(Array(bytes[0..<4]) == [0x50, 0x4B, 0x03, 0x04])
		// Compression method (offset 8, little-endian) == 0 (stored).
		#expect(UInt16(bytes[8]) | UInt16(bytes[9]) << 8 == 0)
		let nameLen = Int(UInt16(bytes[26]) | UInt16(bytes[27]) << 8)
		let extraLen = Int(UInt16(bytes[28]) | UInt16(bytes[29]) << 8)
		let name = String(decoding: bytes[30 ..< 30 + nameLen], as: UTF8.self)
		#expect(name == "mimetype")
		// OCF: "there MUST NOT be an extra field" on the mimetype entry, which is
		// what puts the media type at the fixed offset 38 that readers sniff.
		// libarchive emits a `UT` extra block for any entry carrying a timestamp,
		// so the writer stamps every entry *except* this one — hence the assertion.
		#expect(extraLen == 0)
		let payloadStart = 30 + nameLen + extraLen
		#expect(payloadStart == 38)
		let payload = String(decoding: bytes[payloadStart ..< payloadStart + 20], as: UTF8.self)
		#expect(payload == "application/epub+zip")
	}

	@Test("every entry is a regular file anyone can read (rw-r--r--), so unzip extracts readable files")
	func entryPermissions() throws {
		let data = try MarkdownToEpub.makeData("# Chapter\n\nBody.", metadata: fixedMetadata(), options: EpubOptions())
		let bytes = [UInt8](data)
		func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
		func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
		// The end-of-central-directory record ("PK\x05\x06") gives the directory's size.
		let end = try #require((0 ... bytes.count - 22).reversed().first { u32($0) == 0x0605_4B50 })
		var offset = u32(end + 16)
		var modes = [Int]()
		for _ in 0 ..< u16(end + 10) {
			try #require(u32(offset) == 0x0201_4B50)                      // central directory header
			modes.append(u32(offset + 38) >> 16)                          // external attributes: st_mode
			offset += 46 + u16(offset + 28) + u16(offset + 30) + u16(offset + 32)
		}
		#expect(!modes.isEmpty)
		#expect(modes.allSatisfy { $0 == 0o100644 })
	}

	@Test("container.xml points at the package document")
	func containerXML() {
		let files = MarkdownToEpub.makeFiles("# A\n\nx", metadata: fixedMetadata(), options: EpubOptions())
		let container = string(file(files, "META-INF/container.xml"))
		expectWellFormedXML(container, "container.xml")
		#expect(container.contains("full-path=\"OEBPS/content.opf\""))
		#expect(container.contains("media-type=\"application/oebps-package+xml\""))
	}

	// MARK: - Package document

	@Test("OPF carries the Dublin Core metadata")
	func opfMetadata() {
		let metadata = fixedMetadata(title: "The Book", authors: ["Jane Doe", "John Roe"], language: "de")
		let files = MarkdownToEpub.makeFiles("# One\n\nx", metadata: metadata, options: EpubOptions())
		let opf = string(file(files, "OEBPS/content.opf"))
		expectWellFormedXML(opf, "content.opf")
		#expect(opf.contains("<dc:title>The Book</dc:title>"))
		#expect(opf.contains("<dc:language>de</dc:language>"))
		#expect(opf.contains("<dc:creator id=\"creator-1\">Jane Doe</dc:creator>"))
		#expect(opf.contains("<dc:creator id=\"creator-2\">John Roe</dc:creator>"))
		#expect(opf.contains("scheme=\"marc:relators\">aut</meta>"))
		#expect(opf.contains("<dc:identifier id=\"pub-id\">urn:uuid:00000000-0000-0000-0000-000000000000</dc:identifier>"))
		#expect(opf.contains("<meta property=\"dcterms:modified\">2023-11-14T22:13:20Z</meta>"))
		#expect(opf.contains("unique-identifier=\"pub-id\""))
		// Unset publication fields stay out of the package, including the a11y prefix.
		#expect(!opf.contains("identifier-type"))
		#expect(!opf.contains("dc:publisher"))
		#expect(!opf.contains("dc:rights"))
		#expect(!opf.contains("dc:description"))
		#expect(!opf.contains("belongs-to-collection"))
		#expect(!opf.contains("schema:"))
		#expect(!opf.contains("prefix="))
	}

	@Test("subtitle appears on the title page and as a refined second dc:title")
	func subtitleMetadata() {
		var metadata = fixedMetadata(title: "Ein Buch", authors: ["A. Autor"])
		metadata.subtitle = "Zweite <Auflage>"
		let files = MarkdownToEpub.makeFiles("# One\n\nx", metadata: metadata, options: EpubOptions())
		let page = string(file(files, "OEBPS/text/titlepage.xhtml"))
		expectWellFormedXML(page, "titlepage")
		let h1 = page.range(of: "<h1 class=\"title\">")
		let sub = page.range(of: "<p class=\"subtitle\">Zweite &lt;Auflage&gt;</p>")
		let author = page.range(of: "<p class=\"author\">")
		#expect(h1 != nil && sub != nil && author != nil)
		if let h1, let sub, let author {
			#expect(h1.lowerBound < sub.lowerBound && sub.lowerBound < author.lowerBound)
		}
		let opf = string(file(files, "OEBPS/content.opf"))
		expectWellFormedXML(opf, "content.opf")
		#expect(opf.contains("<dc:title id=\"title-sub\">Zweite &lt;Auflage&gt;</dc:title>"))
		#expect(opf.contains("refines=\"#title-sub\" property=\"title-type\">subtitle</meta>"))
		#expect(opf.contains("refines=\"#title-main\" property=\"title-type\">main</meta>"))
	}

	@Test("metadata with XML-special characters is escaped")
	func metadataEscaping() {
		let metadata = fixedMetadata(title: "Tom & Jerry <3", authors: ["A \"Quote\" Smith"])
		let files = MarkdownToEpub.makeFiles("# One\n\nx", metadata: metadata, options: EpubOptions())
		let opf = string(file(files, "OEBPS/content.opf"))
		expectWellFormedXML(opf, "content.opf with specials")
		#expect(opf.contains("Tom &amp; Jerry &lt;3"))
	}

	@Test("publication metadata is written, and the series line sits between subtitle and author")
	func publicationMetadata() {
		var metadata = fixedMetadata(title: "Sample", authors: ["A. Writer"], language: "en-GB")
		metadata.identifier = "urn:uuid:2b9c1d84-7a3e-4f65-b0d1-6c8e4a7f9e12"
		metadata.identifierType = "01"
		metadata.isbn = "978-3-16-148410-0"
		metadata.publisher = "ELRIXEN Books"
		metadata.rights = "© A & B <2026>"
		metadata.description = "A \"short\" description"
		metadata.series = "Legal English for Lawyers"
		metadata.seriesPosition = "1"
		metadata.accessibility = EpubMetadata.Accessibility(
			accessModes: ["textual"],
			accessModesSufficient: ["textual"],
			features: ["alternativeText", "readingOrder", "structuralNavigation", "tableOfContents"],
			hazards: ["none"],
			summary: "Text only.",
			conformsTo: "EPUB Accessibility 1.1 - WCAG 2.1 Level AA",
			certifiedBy: "ELRIXEN Books")
		let files = MarkdownToEpub.makeFiles("# Chapter One\n\nText.", metadata: metadata, options: EpubOptions())
		let opf = string(file(files, "OEBPS/content.opf"))
		expectWellFormedXML(opf, "content.opf")
		#expect(opf.contains("prefix=\"a11y: http://www.idpf.org/epub/vocab/package/a11y/#\""))
		#expect(opf.contains("<dc:identifier id=\"pub-id\">urn:uuid:2b9c1d84-7a3e-4f65-b0d1-6c8e4a7f9e12</dc:identifier>"))
		#expect(opf.contains("refines=\"#pub-id\" property=\"identifier-type\" scheme=\"onix:codelist5\">01</meta>"))
		#expect(opf.contains("<dc:identifier id=\"isbn\">978-3-16-148410-0</dc:identifier>"))
		#expect(opf.contains("refines=\"#isbn\" property=\"identifier-type\" scheme=\"onix:codelist5\">15</meta>"))
		#expect(opf.contains("<dc:publisher>ELRIXEN Books</dc:publisher>"))
		#expect(opf.contains("<dc:rights>© A &amp; B &lt;2026&gt;</dc:rights>"))
		#expect(opf.contains("<dc:description>A \"short\" description</dc:description>"))
		#expect(opf.contains("<meta property=\"belongs-to-collection\" id=\"collection\">Legal English for Lawyers</meta>"))
		#expect(opf.contains("refines=\"#collection\" property=\"collection-type\">series</meta>"))
		#expect(opf.contains("refines=\"#collection\" property=\"group-position\">1</meta>"))
		#expect(opf.contains("<meta property=\"schema:accessMode\">textual</meta>"))
		#expect(opf.contains("<meta property=\"schema:accessModeSufficient\">textual</meta>"))
		#expect(opf.contains("<meta property=\"schema:accessibilityFeature\">tableOfContents</meta>"))
		#expect(opf.contains("<meta property=\"schema:accessibilityHazard\">none</meta>"))
		#expect(opf.contains("<meta property=\"schema:accessibilitySummary\">Text only.</meta>"))
		#expect(opf.contains("<meta property=\"dcterms:conformsTo\" id=\"conformance\">EPUB Accessibility 1.1 - WCAG 2.1 Level AA</meta>"))
		#expect(opf.contains("<meta property=\"a11y:certifiedBy\" refines=\"#conformance\">ELRIXEN Books</meta>"))
		let ncx = string(file(files, "OEBPS/toc.ncx"))
		#expect(ncx.contains("name=\"dtb:uid\" content=\"urn:uuid:2b9c1d84-7a3e-4f65-b0d1-6c8e4a7f9e12\""))

		let page = string(file(files, "OEBPS/text/titlepage.xhtml"))
		expectWellFormedXML(page, "titlepage")
		let title = page.range(of: "<h1 class=\"title\">")
		let series = page.range(of: "<p class=\"series\">Legal English for Lawyers</p>")
		let author = page.range(of: "<p class=\"author\">A. Writer</p>")
		#expect(title != nil && series != nil && author != nil)
		if let title, let series, let author {
			#expect(title.lowerBound < series.lowerBound && series.lowerBound < author.lowerBound)
		}
		#expect(!page.contains("LEGAL ENGLISH"))
		#expect(string(file(files, "OEBPS/styles/stylesheet.css")).contains("p.series"))
	}

	@Test("series without a position, and a certifier without a conformance claim, stay well-formed")
	func partialPublicationMetadata() {
		var seriesOnly = fixedMetadata(title: "Sample")
		seriesOnly.series = "Legal English for Lawyers"
		seriesOnly.publisher = "   "
		let seriesOPF = string(file(MarkdownToEpub.makeFiles("# One\n\nx", metadata: seriesOnly, options: EpubOptions()), "OEBPS/content.opf"))
		expectWellFormedXML(seriesOPF, "series only")
		#expect(seriesOPF.contains("belongs-to-collection"))
		#expect(seriesOPF.contains("collection-type\">series</meta>"))
		#expect(!seriesOPF.contains("group-position"))
		#expect(!seriesOPF.contains("dc:publisher"))
		#expect(!seriesOPF.contains("prefix="))

		var certified = fixedMetadata(title: "Sample")
		certified.accessibility = EpubMetadata.Accessibility(certifiedBy: "Fixture Press")
		let certifiedOPF = string(file(MarkdownToEpub.makeFiles("# One\n\nx", metadata: certified, options: EpubOptions()), "OEBPS/content.opf"))
		expectWellFormedXML(certifiedOPF, "certified only")
		#expect(certifiedOPF.contains("<meta property=\"a11y:certifiedBy\">Fixture Press</meta>"))
		#expect(!certifiedOPF.contains("refines=\"#conformance\""))
		#expect(!certifiedOPF.contains("dcterms:conformsTo"))
		#expect(certifiedOPF.contains("prefix=\"a11y: http://www.idpf.org/epub/vocab/package/a11y/#\""))
	}

	#if os(macOS) || os(Linux) || os(Windows)
	@Test("epubcheck accepts the publication metadata", .enabled(if: epubcheckAvailable))
	func epubcheckPublication() throws {
		var metadata = fixedMetadata(title: "Sample", authors: ["A. Writer"], language: "en-GB")
		metadata.identifierType = "01"
		metadata.isbn = "978-3-16-148410-0"
		metadata.publisher = "ELRIXEN Books"
		metadata.rights = "Copyright 2026 A. Writer"
		metadata.description = "A sample book."
		metadata.series = "Legal English for Lawyers"
		metadata.seriesPosition = "1"
		metadata.accessibility = EpubMetadata.Accessibility(
			accessModes: ["textual"],
			accessModesSufficient: ["textual"],
			features: ["alternativeText", "readingOrder", "structuralNavigation", "tableOfContents"],
			hazards: ["none"],
			summary: "All content is text.",
			conformsTo: "EPUB Accessibility 1.1 - WCAG 2.1 Level AA",
			certifiedBy: "ELRIXEN Books")
		let data = try MarkdownToEpub.makeData("# Chapter One\n\nText.", metadata: metadata, options: EpubOptions())
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("swifttext-publication-\(UUID().uuidString).epub")
		try data.write(to: url)
		defer { try? FileManager.default.removeItem(at: url) }
		let output = try runEpubcheck(url)
		#expect(output.status == 0, "epubcheck failed:\n\(output.text)")
	}

	@Test("epubcheck accepts a contents page kept out of the reading order", .enabled(if: epubcheckAvailable))
	func epubcheckWithoutTocPage() throws {
		let metadata = fixedMetadata(coverImage: Self.onePixelPNG, coverImageFilename: "cover.png")
		let data = try MarkdownToEpub.makeData("# One\n\nText.\n\n# Two\n\nText.", metadata: metadata, options: EpubOptions(tocPage: false))
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("swifttext-no-toc-page-\(UUID().uuidString).epub")
		try data.write(to: url)
		defer { try? FileManager.default.removeItem(at: url) }
		let output = try runEpubcheck(url)
		#expect(output.status == 0, "epubcheck failed:\n\(output.text)")
	}
	#endif

	// MARK: - Contents page

	@Test("the contents page follows the title page in the spine by default")
	func tocPageInSpine() {
		let files = MarkdownToEpub.makeFiles("# A\n\nx\n\n# B\n\ny", metadata: fixedMetadata(), options: EpubOptions())
		let opf = string(file(files, "OEBPS/content.opf"))
		#expect(opf.contains("<itemref idref=\"titlepage\"/>\n    <itemref idref=\"nav\"/>\n    <itemref idref=\"ch001\"/>"))
		#expect(string(file(files, "OEBPS/nav.xhtml")).contains("<a href=\"nav.xhtml#toc\" epub:type=\"toc\">"))
	}

	@Test("tocPage false keeps nav.xhtml as the nav document but out of the spine")
	func tocPageOutOfSpine() {
		let files = MarkdownToEpub.makeFiles("# A\n\nx\n\n# B\n\ny", metadata: fixedMetadata(), options: EpubOptions(tocPage: false))
		let opf = string(file(files, "OEBPS/content.opf"))
		#expect(opf.contains("<item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>"))
		#expect(!opf.contains("<itemref idref=\"nav\""))
		#expect(opf.contains("<itemref idref=\"titlepage\"/>\n    <itemref idref=\"ch001\"/>"))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains("text/ch001.xhtml") && nav.contains("text/ch002.xhtml"))
		#expect(!nav.contains("epub:type=\"toc\">"))
		expectWellFormedXML(nav, "nav.xhtml")
	}

	@Test("tocTitle names the contents page: its heading, its title and the toc landmark")
	func tocTitle() {
		let files = MarkdownToEpub.makeFiles("# A\n\nx\n\n# B\n\ny", metadata: fixedMetadata(language: "de"), options: EpubOptions(tocTitle: "Contents & <More>"))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		expectWellFormedXML(nav, "nav.xhtml")
		#expect(nav.contains("<title>Contents &amp; &lt;More&gt;</title>"))
		#expect(nav.contains("<nav epub:type=\"toc\" id=\"toc\" role=\"doc-toc\">\n<h1>Contents &amp; &lt;More&gt;</h1>"))
		#expect(nav.contains("<a href=\"nav.xhtml#toc\" epub:type=\"toc\">Contents &amp; &lt;More&gt;</a>"))
		#expect(!nav.contains("Inhalt") && !nav.contains("<h1>Test Book</h1>"))
		// The other landmarks keep the book's language, and the NCX keeps the book title.
		#expect(nav.contains("epub:type=\"titlepage\">Titelseite</a>"))
		#expect(string(file(files, "OEBPS/toc.ncx")).contains("<docTitle><text>Test Book</text></docTitle>"))
	}

	@Test("without a tocTitle, or a blank one, the contents page keeps the book title and the language label",
	      arguments: [nil, "", "  "])
	func defaultTocTitle(tocTitle: String?) {
		let files = MarkdownToEpub.makeFiles("# A\n\nx", metadata: fixedMetadata(), options: EpubOptions(tocTitle: tocTitle))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains("<title>Table of Contents</title>"))
		#expect(nav.contains("<h1>Test Book</h1>"))
		#expect(nav.contains("epub:type=\"toc\">Table of Contents</a>"))
	}

	@Test("tocTitle is trimmed, and still names a contents page kept out of the reading order")
	func tocTitleWithoutTocPage() {
		let files = MarkdownToEpub.makeFiles("# A\n\nx", metadata: fixedMetadata(), options: EpubOptions(tocPage: false, tocTitle: " Contents\n"))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains("<title>Contents</title>") && nav.contains("<h1>Contents</h1>"))
		#expect(!nav.contains("epub:type=\"toc\">"))
	}

	// MARK: - Citations

	@Test("linkCitations links across chapter files and anchors the source list")
	func linkCitations() {
		let markdown = "# Buch\n\n## Teil 1\n\nText mit Zitat [1] und [2].\n\n## Quellen\n\n- [1] Erste Quelle.\n- [2] Zweite Quelle.\n"
		let on = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2, linkCitations: true))
		let text = string(file(on, "OEBPS/text/ch002.xhtml"))
		#expect(text.contains("<a href=\"ch003.xhtml#citation-1\">[1]</a>"))
		#expect(text.contains("<a href=\"ch003.xhtml#citation-2\">[2]</a>"))
		let sources = string(file(on, "OEBPS/text/ch003.xhtml"))
		#expect(sources.contains("id=\"citation-1\""))
		expectWellFormedXML(text, "ch002.xhtml")
		expectWellFormedXML(sources, "ch003.xhtml")

		let off = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		#expect(!string(file(off, "OEBPS/text/ch002.xhtml")).contains("citation-"))
	}

	@Test("linkCitations links in-page when the source list is in the same chapter")
	func linkCitationsSameFile() {
		let markdown = "## Teil\n\nZitat [1].\n\n- [1] Quelle.\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2, linkCitations: true))
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains("<a href=\"#citation-1\">[1]</a>"))
	}

	@Test("cross-file citation hrefs are attribute-escaped")
	func citationFileEscaped() {
		let document = Document(parsing: "Zitat [1].\n\n- [1] Quelle.\n", options: [.disableSmartOpts])
		let html = SwiftMarkdownHTMLRenderer.convert(document: document.detachedFromParent as? Document ?? document, options: [.xhtml, .linkCitations],
		                                             citationNumbers: [1], citationFiles: [1: "a&\"b.xhtml"])
		#expect(html.contains("<a href=\"a&amp;&quot;b.xhtml#citation-1\">[1]</a>"))
	}

	// MARK: - Footnotes

	@Test("footnotes become EPUB 3 noterefs with an aside in the referencing chapter")
	func footnotes() {
		let markdown = "# Buch\n\n## Kapitel 1\n\nText mit Fußnote.[^a]\n\n[^a]: Eine Fußnote.\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		let chapter = string(file(files, "OEBPS/text/ch002.xhtml"))
		#expect(chapter.contains("<sup><a href=\"#fn-a\" id=\"ref-a\" class=\"noteref\" epub:type=\"noteref\" role=\"doc-noteref\">1</a></sup>"))
		#expect(chapter.contains("<aside id=\"fn-a\" class=\"footnote\" epub:type=\"footnote\" role=\"doc-footnote\">"
			+ "<p><a href=\"#ref-a\" class=\"footnote-backlink\" epub:type=\"backlink\" role=\"doc-backlink\">1</a> Eine Fußnote.</p></aside>"))
		#expect(chapter.contains("<section class=\"footnotes\" epub:type=\"footnotes\">\n<hr/>\n<aside"))
		#expect(!chapter.contains("[^a]"))
		expectWellFormedXML(chapter, "ch002.xhtml")
	}

	@Test("each chapter carries its own footnotes, numbered per chapter")
	func footnotesAcrossChapters() {
		let markdown = "## One\n\nA[^x] B[^y]\n\n## Two\n\nC[^z] D[^y]\n\n[^x]: Ex.\n\n[^y]: Why.\n\n[^z]: Zed.\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		let one = string(file(files, "OEBPS/text/ch001.xhtml"))
		let two = string(file(files, "OEBPS/text/ch002.xhtml"))
		#expect(one.contains("id=\"fn-x\"") && one.contains("id=\"fn-y\"") && !one.contains("id=\"fn-z\""))
		#expect(two.contains("id=\"fn-z\"") && two.contains("id=\"fn-y\"") && !two.contains("id=\"fn-x\""))
		#expect(two.contains("href=\"#fn-z\" id=\"ref-z\" class=\"noteref\" epub:type=\"noteref\" role=\"doc-noteref\">1</a>"))
		#expect(two.contains("href=\"#fn-y\" id=\"ref-y\" class=\"noteref\" epub:type=\"noteref\" role=\"doc-noteref\">2</a>"))
		expectWellFormedXML(one, "ch001.xhtml")
		expectWellFormedXML(two, "ch002.xhtml")
	}

	@Test("a note opening with a list gets a separate label paragraph; no notes, no section")
	func footnoteLabelAndNoSection() {
		let markdown = "## One\n\nA[^l]\n\n[^l]:\n    - item\n\n## Two\n\nplain\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		let one = string(file(files, "OEBPS/text/ch001.xhtml"))
		let two = string(file(files, "OEBPS/text/ch002.xhtml"))
		#expect(one.contains("<p class=\"footnote-label\"><a href=\"#ref-l\""))
		#expect(!two.contains("class=\"footnotes\""))
		expectWellFormedXML(one, "ch001.xhtml")
	}

	@Test("a note referenced only from another note links back into that note")
	func nestedFootnoteBacklink() {
		let markdown = "## One\n\nA[^a]\n\n[^a]: See[^b].\n\n[^b]: Deep.\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains("href=\"#ref-b\" class=\"footnote-backlink\""))
		#expect(chapter.contains("id=\"ref-b\""))
		expectWellFormedXML(chapter, "ch001.xhtml")
	}

	@Test("the stylesheet declares the epub namespace first and styles footnotes")
	func footnoteStylesheet() {
		#expect(DefaultStylesheet.css.hasPrefix("@namespace epub"))
		#expect(DefaultStylesheet.css.contains("section.footnotes"))
		#expect(DefaultStylesheet.css.contains("aside.footnote p"))
	}

	@Test("links and code opt out of a user stylesheet's hyphens: auto (#278)")
	func linksAndCodeAreNotHyphenated() {
		#expect(DefaultStylesheet.css.contains("a, code, pre { -webkit-hyphens: manual; -epub-hyphens: manual; hyphens: manual; }"))
		#expect(DefaultStylesheet.css.contains("a { color: inherit; text-decoration: underline; overflow-wrap: break-word; }"))
	}

	@Test("colliding sanitized footnote ids stay unique and image alt text stays well-formed")
	func footnoteIDCollisionsAndImages() {
		let markdown = "## One\n\nA[^a/b] B[^a-b] ![pic[^a-b]](i.png)\n\n[^a/b]: First.\n\n[^a-b]: Second.\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains("id=\"fn-a-b\"") && chapter.contains("id=\"fn-a-b-2\""))
		#expect(chapter.contains("id=\"ref-a-b\"") && chapter.contains("id=\"ref-a-b-2\""))
		expectWellFormedXML(chapter, "ch001.xhtml")
	}

	// MARK: - Localised navigation labels

	@Test("nav title and landmark labels follow the book language")
	func localisedNavLabels() {
		let markdown = "# Book\n\n## Eins\n\nprose"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(language: "de-AT"), options: EpubOptions(chapterLevel: 2))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains("<title>Inhalt</title>"))
		#expect(nav.contains("epub:type=\"titlepage\">Titelseite</a>"))
		#expect(nav.contains("epub:type=\"toc\">Inhalt</a>"))
		#expect(nav.contains("epub:type=\"bodymatter\">Anfang</a>"))
		#expect(!nav.contains("Table of Contents"))
	}

	@Test("an unknown language falls back to English nav labels")
	func unknownLanguageNavLabels() {
		let files = MarkdownToEpub.makeFiles("# Book\n\n## One\n\nprose", metadata: fixedMetadata(language: "xx"), options: EpubOptions(chapterLevel: 2))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains("<title>Table of Contents</title>"))
		#expect(nav.contains("epub:type=\"titlepage\">Title Page</a>"))
		#expect(nav.contains("epub:type=\"bodymatter\">Beginning</a>"))
	}

	// MARK: - Chapter splitting

	@Test("splits into one file per heading at the chosen level")
	func splitsAtLevel() {
		let markdown = "# One\n\naa\n\n# Two\n\nbb\n\n# Three\n\ncc"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 1))
		let chapterFiles = files.filter { $0.path.hasPrefix("OEBPS/text/ch") }
		#expect(chapterFiles.count == 3)
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains(">One</a>"))
		#expect(nav.contains(">Two</a>"))
		#expect(nav.contains(">Three</a>"))
	}

	@Test("a chapter's leading headings are combined into its title")
	func combinedTitles() {
		let markdown = "# Book\n\n## 1\n\n### The Birthday\n\nprose\n\n## 2\n\n### The Journey\n\nprose"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains("1: The Birthday"))
		#expect(nav.contains("2: The Journey"))
	}

	@Test("a Roman-numeral chapter heading is joined with its sub-heading")
	func romanNumeralTitles() {
		let markdown = "# Book\n\n## IV\n\n### The Journey\n\nprose"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		#expect(string(file(files, "OEBPS/nav.xhtml")).contains("IV: The Journey"))
	}

	@Test("a one-word heading that merely uses Roman-numeral letters stands alone")
	func romanLookalikeTitles() {
		let markdown = "# Book\n\n## Civil\n\n### Contracts\n\nprose"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains(">Civil</a>"))
		#expect(!nav.contains("Contracts"))
	}

	@Test("a chapter heading with words is not joined with the sub-heading that follows it")
	func wordedHeadingStandsAlone() {
		let markdown = "# Buch\n\nEinleitung.\n\n## Teil 1: Wo Sie stehen\n\n### Was in der Akte steht\n\nText.\n\n## Teil 2: Weiter\n\nAbsatz.\n\n### Unterpunkt\n\nMehr Text."
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains(">Teil 1: Wo Sie stehen</a>"))
		#expect(nav.contains(">Teil 2: Weiter</a>"))
		#expect(!nav.contains("Was in der Akte steht"))
		let chapter = string(file(files, "OEBPS/text/ch002.xhtml"))
		#expect(chapter.contains("Was in der Akte steht"))
	}

	@Test("--toc-depth nests sub-headings under their chapter in nav and NCX")
	func nestedTocEntries() {
		let markdown = "# Buch\n\n## Teil 1: Wo Sie stehen\n\n### Was in der Akte steht\n\nText.\n\n#### Detail\n\nText.\n\n"
			+ "### Was die Bilder zeigen\n\nText.\n\n## Teil 2: Weiter\n\n### Unterpunkt\n\nText."
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(language: "de-AT"), options: EpubOptions(chapterLevel: 2, tocDepth: 1))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		let ncx = string(file(files, "OEBPS/toc.ncx"))
		expectWellFormedXML(nav, "nav.xhtml")
		expectWellFormedXML(ncx, "toc.ncx")
		#expect(nav.contains("""
		      <li><a href="text/ch002.xhtml">Teil 1: Wo Sie stehen</a>
		        <ol>
		          <li><a href="text/ch002.xhtml#was-in-der-akte-steht">Was in der Akte steht</a></li>
		          <li><a href="text/ch002.xhtml#was-die-bilder-zeigen">Was die Bilder zeigen</a></li>
		        </ol>
		      </li>
		"""))
		#expect(nav.contains("<a href=\"text/ch003.xhtml#unterpunkt\">Unterpunkt</a>"))
		// Only one level below the chapter: the h4 stays out.
		#expect(!nav.contains("Detail"))
		// The fragment targets exist in the chapter file.
		#expect(string(file(files, "OEBPS/text/ch002.xhtml")).contains("<h3 id=\"was-in-der-akte-steht\">"))
		// NCX: sub-entries nest inside their chapter's navPoint, in reading order.
		#expect(ncx.components(separatedBy: "<navPoint").count - 1 == 5)
		#expect(ncx.contains("<meta name=\"dtb:depth\" content=\"2\"/>"))
		#expect(ncx.contains("""
		    <navPoint id="navPoint-1" playOrder="1">
		      <navLabel><text>Teil 1: Wo Sie stehen</text></navLabel>
		      <content src="text/ch002.xhtml"/>
		      <navPoint id="navPoint-2" playOrder="2">
		        <navLabel><text>Was in der Akte steht</text></navLabel>
		        <content src="text/ch002.xhtml#was-in-der-akte-steht"/>
		      </navPoint>
		"""))
	}

	@Test("a heading whose slug equals the chapter file id leaves the chapter with unique ids")
	func headingIDMatchingChapterID() {
		let files = MarkdownToEpub.makeFiles("# Opening {#ch001}\n\nprose\n\n## ch001\n\nprose", metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 1, tocDepth: 1))
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.components(separatedBy: "id=\"ch001\"").count - 1 == 1)
		#expect(chapter.contains("<h2 id=\"ch001-1\">"))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		#expect(nav.contains("<li><a href=\"text/ch001.xhtml\">Opening</a>"))
		#expect(nav.contains("<a href=\"text/ch001.xhtml#ch001-1\">ch001</a>"))
	}

	@Test("deeper --toc-depth nests grandchildren; headings folded into the title aren't repeated")
	func deeperTocEntries() {
		let markdown = "## 1\n\n### The Birthday\n\nprose\n\n### Party {#party}\n\n#### Cake\n\nprose"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2, tocDepth: 2))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		expectWellFormedXML(nav, "nav.xhtml")
		#expect(nav.contains(">1: The Birthday</a>"))
		#expect(!nav.contains(">The Birthday</a>"))
		#expect(nav.contains("<li><a href=\"text/ch001.xhtml#party\">Party</a>\n            <ol>\n              <li><a href=\"text/ch001.xhtml#cake\">Cake</a></li>"))
		#expect(string(file(files, "OEBPS/toc.ncx")).contains("<meta name=\"dtb:depth\" content=\"3\"/>"))
	}

	@Test("content before the first chapter heading becomes front matter, kept out of the TOC")
	func frontMatter() {
		let markdown = "# Book Title\n\n*subtitle*\n\n> epigraph\n\n## Chapter One\n\nprose"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(chapterLevel: 2))
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		// The front-matter section holds the leading material…
		let front = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(front.contains("epub:type=\"frontmatter\""))
		#expect(front.contains("epigraph"))
		// …but only the real chapter appears in the reading-order TOC.
		#expect(nav.contains(">Chapter One</a>"))
		#expect(!nav.contains("epigraph"))
		let ncx = string(file(files, "OEBPS/toc.ncx"))
		#expect(ncx.components(separatedBy: "<navPoint").count - 1 == 1)
	}

	@Test("a document with no headings still yields one navigable chapter")
	func noHeadings() {
		let files = MarkdownToEpub.makeFiles("Just a paragraph.\n\nAnd another.", metadata: fixedMetadata(title: "Solo"), options: EpubOptions())
		let nav = string(file(files, "OEBPS/nav.xhtml"))
		expectWellFormedXML(nav, "nav.xhtml")
		#expect(nav.contains(">Solo</a>"))
		#expect(file(files, "OEBPS/text/ch001.xhtml") != nil)
	}

	// MARK: - Content documents

	@Test("chapter bodies are well-formed XHTML with self-closed void elements")
	func chapterXHTMLWellFormed() {
		let markdown = "# Chapter\n\nA line.\n\n---\n\nAfter a scene break.\n\nHard\\\nbreak."
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions())
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		expectWellFormedXML(chapter, "chapter")
		#expect(chapter.contains("<hr />"))
		#expect(chapter.contains("<br />"))
	}

	@Test("a code block with special characters in its info string stays well-formed")
	func codeBlockLanguageStaysWellFormed() {
		let markdown = "# Chapter\n\n```xml&<\"bad\n<tag/>\n```\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions())
		expectWellFormedXML(string(file(files, "OEBPS/text/ch001.xhtml")), "chapter with special code language")
	}

	@Test("every generated XML/XHTML document is well-formed")
	func everythingWellFormed() {
		let markdown = "# One\n\ntext with <angle> & ampersand\n\n## Sub\n\n```c++\nx < y && a\n```\n\n# Two\n\nx"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(coverImage: Self.onePixelPNG, coverImageFilename: "c.png"), options: EpubOptions(chapterLevel: 1))
		for file in files where file.path.hasSuffix(".xhtml") || file.path.hasSuffix(".opf") || file.path.hasSuffix(".ncx") || file.path.hasSuffix(".xml") {
			expectWellFormedXML(String(decoding: file.data, as: UTF8.self), file.path)
		}
	}

	// MARK: - Cover

	@Test("a cover image is embedded and wired into the manifest and spine")
	func coverEmbedded() {
		let files = MarkdownToEpub.makeFiles("# A\n\nx", metadata: fixedMetadata(coverImage: Self.onePixelPNG, coverImageFilename: "cover.png"), options: EpubOptions())
		// Image bytes stored (already compressed), correct media type.
		let image = file(files, "OEBPS/images/cover.png")
		#expect(image?.compression == .stored)
		let opf = string(file(files, "OEBPS/content.opf"))
		#expect(opf.contains("media-type=\"image/png\""))
		#expect(opf.contains("properties=\"cover-image\""))
		#expect(opf.contains("<itemref idref=\"cover\" linear=\"no\"/>"))
		let coverPage = string(file(files, "OEBPS/text/cover.xhtml"))
		expectWellFormedXML(coverPage, "cover.xhtml")
		// 1×1 PNG → dimensions known → SVG wrapper.
		#expect(coverPage.contains("<svg"))
		#expect(coverPage.contains("viewBox=\"0 0 1 1\""))
		#expect(coverPage.contains("role=\"img\" aria-label=\"Cover: Test Book\""))
		#expect(!coverPage.contains("doc-cover"))
		#expect(opf.contains("<meta name=\"cover\" content=\"cover-image\"/>"))
	}

	@Test("no cover means no cover files or spine entry")
	func noCover() {
		let files = MarkdownToEpub.makeFiles("# A\n\nx", metadata: fixedMetadata(), options: EpubOptions())
		#expect(!files.contains { $0.path == "OEBPS/text/cover.xhtml" })
		#expect(!files.contains { $0.path.hasPrefix("OEBPS/images/") })
		let opf = string(file(files, "OEBPS/content.opf"))
		#expect(!opf.contains("cover-image"))
	}

	// MARK: - Stylesheet

	@Test("alert boxes get the shared box rules, and their paragraphs aren't indented like book text")
	func alertStyles() {
		let files = MarkdownToEpub.makeFiles("# One\n\n> [!WARNING] Watch out\n> Careful.\n", metadata: fixedMetadata(), options: EpubOptions())
		let stylesheet = string(file(files, "OEBPS/styles/stylesheet.css"))
		#expect(stylesheet.contains(MarkdownAlertLayout.css))
		#expect(stylesheet.contains(".markdown-alert p { margin: 0.6em 0; text-indent: 0; text-align: left; }"))
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains("markdown-alert markdown-alert-warning"))
		#expect(chapter.contains(">Watch out</p>"))
	}

	@Test("user CSS is appended after the default stylesheet")
	func userCSSAppended() {
		let css = "p { color: rebeccapurple; }"
		let files = MarkdownToEpub.makeFiles("# A\n\nx", metadata: fixedMetadata(), options: EpubOptions(userCSS: css))
		let stylesheet = string(file(files, "OEBPS/styles/stylesheet.css"))
		#expect(stylesheet.contains("SwiftText EPUB base stylesheet"))
		#expect(stylesheet.contains("rebeccapurple"))
		// Appended after (so author rules win on equal specificity).
		let defaultIndex = stylesheet.range(of: "base stylesheet")!.lowerBound
		let userIndex = stylesheet.range(of: "rebeccapurple")!.lowerBound
		#expect(defaultIndex < userIndex)
	}

	// MARK: - Determinism

	@Test("the same input and metadata produce byte-identical archives")
	func deterministic() throws {
		let markdown = "# One\n\naa\n\n# Two\n\nbb"
		let metadata = fixedMetadata(coverImage: Self.onePixelPNG, coverImageFilename: "c.png")
		let a = try MarkdownToEpub.makeData(markdown, metadata: metadata, options: EpubOptions())
		let b = try MarkdownToEpub.makeData(markdown, metadata: metadata, options: EpubOptions())
		#expect(a == b)
	}

	@Test("no entry carries a timestamp, so output can't vary by machine timezone")
	func noEntryTimestamps() throws {
		// Comparing two runs in one process can't catch timezone dependence, so
		// assert it structurally: libarchive derives the MS-DOS timestamp with
		// `localtime()` and adds a `UT` extra block whenever an entry has an mtime.
		// Unstamped entries show the 1980 ZIP epoch and no extra field anywhere.
		let bytes = [UInt8](try MarkdownToEpub.makeData("# One\n\naa", metadata: fixedMetadata(), options: EpubOptions()))
		func u16(_ offset: Int) -> Int { Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 }
		func u32(_ offset: Int) -> Int {
			Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
				| Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
		}

		// Entries are streamed (sizes live in a trailing data descriptor), so the
		// local section can't be walked forwards — go through the central directory,
		// which is authoritative and points at each local header.
		let eocd = bytes.count - 22
		#expect(u32(eocd) == 0x0605_4b50)
		let count = u16(eocd + 10)
		#expect(count > 1)

		var position = u32(eocd + 16)
		for _ in 0 ..< count {
			#expect(u32(position) == 0x0201_4b50)
			let nameLength = u16(position + 28)
			let name = String(decoding: bytes[position + 46 ..< position + 46 + nameLength], as: UTF8.self)
			#expect(u16(position + 12) == 0, "\(name): central header has a DOS time")
			#expect(u16(position + 14) == 0x21, "\(name): central header is not dated 1980-01-01")
			#expect(u16(position + 30) == 0, "\(name): central header has an extra field")

			let local = u32(position + 42)
			#expect(u16(local + 10) == 0, "\(name): local header has a DOS time")
			#expect(u16(local + 12) == 0x21, "\(name): local header is not dated 1980-01-01")
			#expect(u16(local + 28) == 0, "\(name): local header has an extra field")

			position += 46 + nameLength + u16(position + 30) + u16(position + 32)
		}
	}
}
