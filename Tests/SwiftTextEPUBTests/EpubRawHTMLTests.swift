//  EpubRawHTMLTests.swift
//  SwiftTextEPUBTests

import Foundation
import Testing
@testable import SwiftTextEPUB

@Suite("Markdown → EPUB raw HTML")
struct EpubRawHTMLTests {

	static let book = """
		# The Law

		<p class="law-label">The Law</p>

		The law says this.

		<div class="box">

		Press <kbd>K</kbd> and read<br>on &mdash; *really <span class=x>now</em>*.[^n]

		<img src="https://example.com/a.png" alt="A" hidden>
		<p>One<p>Two &nbsp;&bogus; &amp; a & b

		</div>

		<!-- a -- comment -->

		[^n]: A <sup>note</sup>.
		"""

	@Test("Raw HTML blocks and inlines pass through as elements, not escaped text")
	func passesThrough() {
		let files = MarkdownToEpub.makeFiles(Self.book, metadata: fixedMetadata(), options: EpubOptions())
		let chapter = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(chapter.contains(#"<p class="law-label">The Law</p>"#))
		#expect(chapter.contains("<p>The law says this.</p>"))
		#expect(!chapter.contains("&lt;p class"))
		#expect(chapter.contains("<kbd>K</kbd>"))
		#expect(chapter.contains("read<br />on —"))
		#expect(chapter.contains(#"<span class="x">now</span>"#))
		#expect(chapter.contains(#"<img src="https://example.com/a.png" alt="A" hidden="hidden" />"#))
		#expect(chapter.contains("<p>One</p><p>Two &#160;&amp;bogus; &amp; a &amp; b"))
		#expect(chapter.contains("<!-- a - - comment -->"))
		#expect(chapter.contains("<sup>note</sup>"))
		expectWellFormedXML(chapter, "chapter with raw HTML")
	}

	#if os(macOS) || os(Linux) || os(Windows)
	@Test("epubcheck accepts a book with raw HTML", .enabled(if: epubcheckAvailable))
	func epubcheckRawHTML() throws {
		let markdown = """
			# The Law

			<p class="law-label">The Law</p>

			The law says this.

			<div class="box">

			Press <kbd>K</kbd> and read<br>on &mdash; *really*.

			</div>
			"""
		let data = try MarkdownToEpub.makeData(markdown, metadata: fixedMetadata(), options: EpubOptions())
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("swifttext-rawhtml-\(UUID().uuidString).epub")
		try data.write(to: url)
		defer { try? FileManager.default.removeItem(at: url) }
		let output = try runEpubcheck(url)
		#expect(output.status == 0, "epubcheck failed:\n\(output.text)")
	}
	#endif
}
