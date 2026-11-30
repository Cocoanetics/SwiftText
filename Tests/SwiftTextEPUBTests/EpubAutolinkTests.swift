//  EpubAutolinkTests.swift
//  SwiftTextEPUBTests

import Testing
@testable import SwiftTextEPUB

@Suite("EPUB autolink literals")
struct EpubAutolinkTests {

	@Test("chapter autolinks leave named entity suffixes outside the link", arguments: [
		("&copy;", "©"),
		("&amp;", "&amp;")
	])
	func chapterEntitySuffix(entity: String, rendered: String) {
		let markdown = "# First\n\nText.\n\n# Second\n\nhttps://example.com\(entity)\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions())
		let chapter = string(file(files, "OEBPS/text/ch002.xhtml"))
		#expect(chapter.contains("<p><a href=\"https://example.com\">https://example.com</a>\(rendered)</p>"))
		expectWellFormedXML(chapter, "autolink chapter")
	}

	@Test("footnote rendering preserves entity boundaries in the chapter and note")
	func footnoteEntitySuffix() {
		let markdown = """
		# Chapter

		https://example.com&copy; and a note.[^a]

		[^a]: https://example.com&amp;
		"""
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions())
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains("<a href=\"https://example.com\">https://example.com</a>© and a note."))
		#expect(chapter.contains("<a href=\"https://example.com\">https://example.com</a>&amp;</p></aside>"))
		expectWellFormedXML(chapter, "autolink footnote")
	}

	@Test("interior entities stay in decoded links while code keeps its literal spelling")
	func interiorEntitiesAndCode() {
		let markdown = """
		# Chapter

		https://example.com/a&copy;b?x=1&amp;y=2

		`https://example.com&copy;`

		```
		https://example.com&amp;
		```
		"""
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions())
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains("<a href=\"https://example.com/a©b?x=1&amp;y=2\">https://example.com/a©b?x=1&amp;y=2</a>"))
		#expect(chapter.contains("<code>https://example.com&amp;copy;</code>"))
		#expect(chapter.contains("<pre><code>https://example.com&amp;amp;</code></pre>"))
		expectWellFormedXML(chapter, "autolink entities and code")
	}
}
