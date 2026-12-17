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

		<svg viewBox="0 0 10 10"><use xlink:href="#a"/></svg>

		<p class="word">Pasted<o:p></o:p> text</p>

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
		#expect(chapter.contains(#"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10">"#))
		#expect(chapter.contains(##"xmlns:xlink="http://www.w3.org/1999/xlink" xlink:href="#a""##))
		// Word's `o:` prefix is undeclared: its tags go, the content stays.
		#expect(chapter.contains(#"<p class="word">Pasted text</p>"#))
		// A chapter with inline SVG declares it in the manifest.
		#expect(string(file(files, "OEBPS/content.opf")).contains(
			#"<item id="ch001" href="text/ch001.xhtml" media-type="application/xhtml+xml" properties="svg"/>"#))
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

			<svg viewBox="0 0 10 10" width="10" height="10"><defs><circle id="c" r="4" cx="5" cy="5"/></defs><use xlink:href="#c"/></svg>

			<p>Word<o:p></o:p> paste</p>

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
