import Foundation
import Testing
@testable import SwiftTextCLI

@Suite("render title page and contents")
struct FrontMatterTests {
	/// The issue's generated book: three chapters, two sections each.
	private static let book: String = {
		let lorem = "Lorem ipsum dolor sit amet, consetetur sadipscing elitr. "
		return (1...3).map { chapter in
			let sections = (1...2).map { "## Abschnitt \(chapter).\($0)\n\n\(lorem)" }.joined(separator: "\n")
			return "# Kapitel \(chapter)\n\n\(sections)"
		}.joined(separator: "\n")
	}()

	private func html(chapterLevel: Int = 1, depth: Int = 1, language: String = "en", titlePage: Bool = true, toc: Bool = true,
	                  pageNumbers: FrontMatter.PageNumbers = .none) -> String {
		var frontMatter = FrontMatter()
		if titlePage {
			frontMatter.titlePage = .init(title: "Ein <Buch>", subtitle: "Ein Untertitel", authors: ["A. Autor", "B. Autorin"])
		}
		if toc {
			frontMatter.contents = .init(chapterLevel: chapterLevel, depth: depth,
			                             heading: FrontMatter.contentsHeading(forLanguage: language), pageNumbers: pageNumbers)
		}
		return markdownToHTML(Self.book, paper: .a4, landscape: false, pageBreakBefore: .h1, language: language, frontMatter: frontMatter)
	}

	private func tocEntries(_ html: String) -> [(href: String, level: Int)] {
		let nav = String(html[html.range(of: "<nav class=\"toc\"")!.lowerBound...html.range(of: "</nav>")!.lowerBound])
		var entries: [(String, Int)] = []
		var remainder = nav[...]
		while let match = remainder.range(of: ##"toc-depth-(\d)"><a href="#([^"]*)""##, options: .regularExpression) {
			let token = remainder[match]
			let level = Int(token.dropFirst(10).prefix(1))! + 1
			entries.append((String(token.dropFirst(23).dropLast()), level))
			remainder = remainder[match.upperBound...]
		}
		return entries
	}

	@Test("title page precedes the chapters and the contents nest sections under chapters")
	func titlePageAndContents() throws {
		let output = html()
		let titlePage = try #require(output.range(of: "<section class=\"titlepage\">"))
		let nav = try #require(output.range(of: "<nav class=\"toc\""))
		let firstChapter = try #require(output.range(of: "<h1 id=\"kapitel-1\">"))
		#expect(titlePage.lowerBound < nav.lowerBound && nav.lowerBound < firstChapter.lowerBound)
		#expect(output.contains("<h1 class=\"title\">Ein &lt;Buch&gt;</h1>"))
		#expect(output.contains("<p class=\"subtitle\">Ein Untertitel</p>"))
		#expect(output.contains("<p class=\"author\">A. Autor</p>\n<p class=\"author\">B. Autorin</p>"))

		let entries = tocEntries(output)
		#expect(entries.filter { $0.level == 1 }.count == 3)
		#expect(entries.filter { $0.level == 2 }.count == 6)
		#expect(entries.map(\.level) == [1, 2, 2, 1, 2, 2, 1, 2, 2])
		for entry in entries {
			#expect(output.contains("id=\"\(entry.href)\""), "no heading has the id \(entry.href)")
		}
	}

	@Test("the series line sits between the subtitle and the author")
	func seriesOnTitlePage() {
		let output = FrontMatterHTML.titlePage(.init(title: "Title", subtitle: "Sub", series: "Legal English", authors: ["A. Writer"]))
		let subtitle = output.range(of: "<p class=\"subtitle\">")
		let series = output.range(of: "<p class=\"series\">Legal English</p>")
		let author = output.range(of: "<p class=\"author\">")
		#expect(subtitle != nil && series != nil && author != nil)
		if let subtitle, let series, let author {
			#expect(subtitle.lowerBound < series.lowerBound && series.lowerBound < author.lowerBound)
		}
		let ranged = FrontMatterHTML.titlePage(.init(title: "T", subtitle: nil, series: " 1844–1849 ", authors: []))
		#expect(ranged.contains("<p class=\"series\">1844–\u{2060}1849</p>"))
		#expect(FrontMatterHTML.css.contains(".titlepage .series"))
		#expect(FrontMatterHTML.css.contains(".titlepage .subtitle + .author"))
	}

	@Test("numeric en-dash ranges stay together in the title and subtitle")
	func titlePageNumericRanges() {
		let output = FrontMatterHTML.titlePage(.init(title: "Huntířov 1844–1849 & <notes>",
		                                            subtitle: "1–2–3, ١–٢, 1844–\u{2060}1849", authors: []))
		#expect(output.contains("Huntířov 1844–\u{2060}1849 &amp; &lt;notes&gt;"))
		#expect(output.contains("1–\u{2060}2–\u{2060}3, ١–\u{2060}٢, 1844–\u{2060}1849"))
		#expect(!output.contains("\u{2060}\u{2060}"))
	}

	@Test("en dashes outside numeric ranges and other dash characters stay unchanged")
	func titlePageOtherDashes() {
		let text = "A–B, 1–B, A–2, 1 – 2, –2, 1–, 1-2, 1—2"
		let output = FrontMatterHTML.titlePage(.init(title: text, subtitle: text, authors: []))
		#expect(output.contains("<h1 class=\"title\">\(text)</h1>"))
		#expect(output.contains("<p class=\"subtitle\">\(text)</p>"))
		#expect(!output.contains("\u{2060}"))
	}

	@Test("contents entry text keeps numeric ranges together without changing heading ids")
	func contentsNumericRanges() {
		let output = FrontMatterHTML.contents(.init(chapterLevel: 1, depth: 0, heading: "Contents", pageNumbers: .none),
		                                      headings: [.init(level: 1, id: "1844–1849", text: "1844–1849 & A–B")])
		#expect(output.contains("href=\"#1844–1849\">1844–\u{2060}1849 &amp; A–B</a>"))
	}

	@Test("title-page titles and subtitles balance their lines")
	func balancedTitlePage() {
		for selector in [".titlepage h1.title", ".titlepage .subtitle"] {
			let rule = FrontMatterHTML.css.components(separatedBy: "\n").first { $0.hasPrefix(selector + " {") }
			#expect(rule?.contains("text-wrap: balance;") == true)
		}
	}

	@Test("depth 0 lists chapters only; chapter level h2 lists sections")
	func depthAndLevel() {
		#expect(tocEntries(html(depth: 0)).count == 3)
		let sections = tocEntries(html(chapterLevel: 2, depth: 0))
		#expect(sections.count == 6)
		#expect(sections.allSatisfy { $0.href.hasPrefix("abschnitt") })
	}

	@Test("heading and lang follow --language")
	func language() {
		let german = html(language: "de")
		#expect(german.contains("<html lang=\"de\">"))
		#expect(german.contains("<p class=\"toc-title\">Inhalt</p>"))
		#expect(html().contains("Table of Contents"))
	}

	@Test("page numbers are placeholders, resolved numbers, or absent")
	func pageNumbers() {
		#expect(!html().contains("class=\"toc-page"))
		#expect(html(pageNumbers: .placeholder).contains("toc-pending\">000"))
		let resolved = html(pageNumbers: .resolved(["kapitel-1": 3]))
		#expect(resolved.contains("<td class=\"toc-page\">3</td>"))
		#expect(resolved.contains("<td class=\"toc-page\"></td>"), "a heading without a page shows no number")
	}

	@Test("without front matter the output has none")
	func off() {
		let plain = markdownToHTML(Self.book, paper: .a4, landscape: false)
		#expect(!plain.contains("titlepage\">") && !plain.contains("<nav"))
		#expect(plain.contains("<html lang=\"en\">"))
		#expect(!html(titlePage: false, toc: false).contains("<nav"))
	}

	@Test("the first chapter heading after the contents does not add a second break")
	func noBlankPageAfterContents() {
		// The title page and contents each end with a forced break, so a heading
		// right after them must not break again — that would leave a blank page.
		let withFront = html()
		#expect(withFront.contains("nav.toc { page-break-after: auto; break-after: auto; }"))
		#expect(!withFront.contains("nav.toc + h1"))
		// A preface between the contents and chapter 1 is not matched by the
		// sibling selectors, so chapter 1 still breaks before itself.
		let preface = markdownToHTML("Preface text.\n\n" + Self.book, paper: .a4, landscape: false, pageBreakBefore: .h1,
		                             frontMatter: FrontMatter(contents: .init(chapterLevel: 1, depth: 1, heading: "Contents", pageNumbers: .none)))
		#expect(preface.contains("</nav>\n<p>Preface text.</p>"))
		#expect(!preface.contains("nav.toc { page-break-after: auto"))
		let plain = markdownToHTML(Self.book, paper: .a4, landscape: false, pageBreakBefore: .h1)
		#expect(!plain.contains("nav.toc { page-break-after: auto"))
	}

	@Test("headings are read with their ids and plain text")
	func headingExtraction() {
		let found = FrontMatterHTML.headings(in: "<p>x</p><h2 id=\"a-b\">A &amp; <em>B</em></h2><h3>no id</h3>")
		#expect(found == [HeadingEntry(level: 2, id: "a-b", text: "A & B")])
		let image = FrontMatterHTML.headings(in: "<h1 id=\"c\"><img src=\"cover.png\" alt=\"Chapter &amp; One\"></h1>")
		#expect(image == [HeadingEntry(level: 1, id: "c", text: "Chapter & One")])
	}

	@Test("Unlisted headings remain in the body but are omitted from HTML/PDF contents")
	func unlistedContents() {
		let body = markdownToHTML("# Thanks {.unlisted}\n\n# Main {.unnumbered}\n\n## Hidden {.unlisted}\n\n## Visible {.section}",
		                          paper: .a4, landscape: false)
		let headings = FrontMatterHTML.headings(in: body)
		#expect(headings.map(\.text) == ["Thanks", "Main", "Hidden", "Visible"])
		#expect(headings.map(\.isUnlisted) == [true, false, true, false])
		#expect(FrontMatterHTML.contentsEntries(headings, chapterLevel: 1, depth: 1).map(\.text) == ["Main", "Visible"])
	}

	private func place(_ markdown: String, toc: Bool = true) -> String {
		var frontMatter = FrontMatter()
		frontMatter.titlePage = .init(title: "Buch", subtitle: nil, authors: [])
		if toc { frontMatter.contents = .init(chapterLevel: 1, depth: 0, heading: "Inhalt", pageNumbers: .none) }
		return markdownToHTML(markdown, paper: .a4, landscape: false, passThroughRawHTML: true, pageBreakBefore: .h1, frontMatter: frontMatter)
	}

	@Test("a toc marker puts the contents after the imprint, not after the title page")
	func markerPlacesContents() throws {
		let source = "<div class=\"imprint\">\n\nImpressum 2026\n\n</div>\n\n<!-- toc -->\n\n# Vorwort\n\nText\n\n[TOC]\n"
		let output = place(source)
		let title = try #require(output.range(of: "<section class=\"titlepage\">"))
		let imprint = try #require(output.range(of: "Impressum 2026"))
		let nav = try #require(output.range(of: "<nav class=\"toc\""))
		let chapter = try #require(output.range(of: "<h1 id=\"vorwort\">"))
		#expect(title.lowerBound < imprint.lowerBound && imprint.lowerBound < nav.lowerBound && nav.lowerBound < chapter.lowerBound)
		#expect(output.components(separatedBy: "<nav class=\"toc\"").count == 2)
		#expect(!output.contains("SWIFTTEXTCONTENTSMARKER") && !output.contains("[TOC]"))
	}

	@Test("without a marker the contents follow the title page")
	func noMarker() throws {
		let output = place("<p>Impressum</p>\n\n# Vorwort\n\nText\n")
		let nav = try #require(output.range(of: "<nav class=\"toc\""))
		let imprint = try #require(output.range(of: "Impressum"))
		#expect(nav.lowerBound < imprint.lowerBound)
	}

	@Test("a marker without --toc leaves nothing behind, and one in a code fence is kept")
	func markerWithoutContents() {
		let output = place("<!-- toc -->\n\n# A\n\n```\n[TOC]\n```\n", toc: false)
		#expect(!output.contains("SWIFTTEXTCONTENTSMARKER") && !output.contains("<nav class=\"toc\""))
		#expect(output.contains("[TOC]"))
	}

	@Test("the EPUB path drops every marker")
	func epubDropsMarker() {
		let result = FrontMatterHTML.placeContentsMarker(in: "a\n\n<!-- toc -->\n\n[TOC]\n\nb", keepFirst: false)
		#expect(result.placeholder == nil && !result.markdown.contains("toc") && !result.markdown.contains("TOC"))
	}

	@Test("a contents marker right before a breaking heading drops the contents' own break")
	func markerBeforeHeading() {
		let output = place("Impressum\n\n<!-- toc -->\n\n# Vorwort\n\nText\n")
		#expect(output.contains("nav.toc { page-break-after: auto; break-after: auto; }"))
		#expect(!place("<!-- toc -->\n\nImpressum\n\n# Vorwort\n").contains("nav.toc { page-break-after: auto"))
	}

	@Test("a longer fence is not closed by a shorter one")
	func nestedFence() {
		let source = "````\n```\n[TOC]\n```\n````\n\n# A\n"
		#expect(FrontMatterHTML.placeContentsMarker(in: source).placeholder == nil)
	}

	@Test("authored text equal to the placeholder word is kept")
	func authoredSentinel() {
		let output = place("SWIFTTEXTCONTENTSMARKER\n\n<!-- toc -->\n\n# A\n", toc: true)
		#expect(output.contains("<p>SWIFTTEXTCONTENTSMARKER</p>"))
		#expect(output.components(separatedBy: "<nav class=\"toc\"").count == 2)
		#expect(place("SWIFTTEXTCONTENTSMARKER\n\n# A\n").contains("<p>SWIFTTEXTCONTENTSMARKER</p>"))
	}

	@Test("CRLF line endings and indented examples")
	func crlfAndIndent() {
		#expect(FrontMatterHTML.placeContentsMarker(in: "a\r\n\r\n[TOC]\r\n\r\nb\r\n").placeholder != nil)
		#expect(FrontMatterHTML.placeContentsMarker(in: "Example:\n\n    <!-- toc -->\n").placeholder == nil)
		#expect(FrontMatterHTML.placeContentsMarker(in: "- Example:\n\n  ```\n  [TOC]\n  ```\n").placeholder == nil)
	}

	/// The print HTML for `render`, as its HTML and PDF output build it; `inferredTitle` is
	/// the H1's text, the title `render` uses without `--title`.
	private func renderHTML(_ markdown: String, _ arguments: [String], inferredTitle: String = "Book Title") throws -> String {
		let command = try Render.parse(["--toc", "--chapter-level", "h2", "--page-break-before", "h2"] + arguments)
		return command.printHTML(markdown, userCSS: nil, title: command.title ?? inferredTitle, pageNumbers: .none)
	}

	@Test("with a title page, an opening H1 that is the title is not repeated in the body", arguments: [[], ["--title", "Book Title"]])
	func titleHeadingDropped(arguments: [String]) throws {
		let output = try renderHTML("# Book Title\n\n## Chapter One\n\nText.", ["--title-page"] + arguments)
		#expect(output.contains("<section class=\"titlepage\" id=\"book-title\">\n<h1 class=\"title\">Book Title</h1>"))
		#expect(output.components(separatedBy: "Book Title</h1>").count == 2)
		#expect(!output.contains("<h1 id="))
		#expect(output.contains("<h2 id=\"chapter-one\">Chapter One</h2>"))
	}

	@Test("--toc-title replaces the contents heading in any --language; blank keeps the label")
	func tocTitle() throws {
		let markdown = "# Book Title\n\n## Chapter One\n\nText."
		let custom = try renderHTML(markdown, ["--toc-title", "Contents & <More>", "--language", "de"])
		#expect(custom.contains("<nav class=\"toc\" role=\"doc-toc\">\n<p class=\"toc-title\">Contents &amp; &lt;More&gt;</p>"))
		#expect(!custom.contains("Inhalt"))
		#expect(try renderHTML(markdown, ["--toc-title", " Contents "]).contains("<p class=\"toc-title\">Contents</p>"))
		for unset in [[], ["--toc-title", ""], ["--toc-title", "  "]] {
			#expect(try renderHTML(markdown, unset).contains("<p class=\"toc-title\">Table of Contents</p>"), "\(unset)")
		}
		#expect(try renderHTML(markdown, ["--language", "de"]).contains("<p class=\"toc-title\">Inhalt</p>"))
	}

	@Test("the H1 stays when the title differs or there is no title page")
	func titleHeadingKept() throws {
		let markdown = "# Book Title\n\n## Chapter One\n\nText."
		#expect(try renderHTML(markdown, ["--title-page", "--title", "Another Title"]).contains("<h1 id=\"book-title\">Book Title</h1>"))
		#expect(try renderHTML(markdown, ["--title", "Book Title"]).contains("<h1 id=\"book-title\">Book Title</h1>"))
	}

	@Test("only an opening ATX or setext H1 matching the title is dropped")
	func droppingTitleHeading() throws {
		func body(_ markdown: String, titlePage: Bool = true) throws -> String {
			let output = try renderHTML(markdown, titlePage ? ["--title-page"] : [])
			return String(output[try #require(output.range(of: "</nav>\n")).upperBound...])
		}
		for dropped in ["\n\n# Book Title\n\nText.", "# Book Title {#top}\n\nText.", "Book Title\n==========\n\nText.",
		                "Book\nTitle\n=====\n\nText.", "# Book Title\r\n\r\nText.", "# Book Title\r\rText."] {
			#expect(try body(dropped).hasPrefix("<p>Text.</p>"), "\(dropped.debugDescription)")
		}
		#expect(try body("Book Title\n===\nText.\r\rMore.").hasPrefix("<p>Text.</p>\n<p>More.</p>"))
		for kept in ["## Book Title\n\nText.", "Intro.\n\n# Book Title\n", "<!-- toc -->\n\n# Book Title\n",
		             "- Book Title\n===\n", "Book Title\n----------\n", "# Other Title\n\nText.", "#Book Title\n",
		             "Intro\n# Book Title\n===\n"] {
			#expect(try body(kept) == body(kept, titlePage: false), "\(kept.debugDescription)")
		}
	}

	@Test("link reference definitions above the title H1 still resolve")
	func titleHeadingAfterReferenceDefinitions() throws {
		let output = try renderHTML("[home]: https://example.com\n\n# Book Title\n\nSee [home].", ["--title-page"])
		#expect(output.contains("<a href=\"https://example.com\">home</a>"))
		#expect(!output.contains("<h1 id="))
	}

	@Test("the title page keeps the dropped heading's anchor, and later headings keep theirs")
	func titleHeadingAnchor() throws {
		let explicit = try renderHTML("# Book Title {#top}\n\nSee [the top](#top).\n\n## Chapter One\n\nText.", ["--title-page"])
		#expect(explicit.contains("<section class=\"titlepage\" id=\"top\">"))
		#expect(FrontMatterHTML.headings(in: explicit).map(\.id) == ["chapter-one"])

		let repeated = try renderHTML("# Book Title\n\n## Book Title\n\nText.", ["--title-page"])
		#expect(repeated.contains("<section class=\"titlepage\" id=\"book-title\">"))
		#expect(FrontMatterHTML.headings(in: repeated).map(\.id) == ["book-title-1"])

		#expect(!(try renderHTML("# Book Title\n\nText.", ["--title-page", "--title", "Other"])).contains("titlepage\" id="))
	}
}
