//  PageBreakTests.swift
//  SwiftTextRenderTests
//
//  CSS Fragmentation: break-before / break-after / break-inside, and the legacy
//  page-break-* aliases.

import Testing
import Foundation
@testable import SwiftTextRender
import SwiftTextCSS
import SwiftTextHTML

#if canImport(PDFKit)
import PDFKit
#endif

@Suite("Page breaks")
struct PageBreakTests {

	/// Count page objects in raw PDF bytes. Page dictionaries are never inside a
	/// compressed stream, so this works without PDFKit — which matters because
	/// pagination is portable logic that must be tested off Apple platforms too.
	private func pageCount(_ data: Data) -> Int {
		func occurrences(of string: String) -> Int {
			let needle = Data(string.utf8)
			var count = 0
			var index = data.startIndex
			while let range = data[index...].range(of: needle) {
				count += 1
				index = range.upperBound
			}
			return count
		}
		// "/Type /Pages" is the page-tree node, not a page.
		return occurrences(of: "/Type /Page") - occurrences(of: "/Type /Pages")
	}

	private let threeSections = """
	<style>h1 { break-before: page; }</style>
	<h1>Alpha</h1><p>First.</p>
	<h1>Beta</h1><p>Second.</p>
	<h1>Gamma</h1><p>Third.</p>
	"""

	@Test("break-before: page starts each section on a new page")
	func forcedBreakBefore() async throws {
		let data = try await HTMLRenderer.renderPDF(html: threeSections)
		#expect(pageCount(data) == 3)
	}

	private func chapters(_ rule: String) -> String {
		"<style>h1 { \(rule) }</style><h1>Eins</h1><p>Text eins.</p><h1>Zwei</h1><p>Text zwei.</p><h1>Drei</h1><p>Text drei.</p>"
	}

	/// The first word of each page's text, `<blank>` for an empty page.
	private func pageHeads(_ data: Data) -> [String] {
		#if canImport(PDFKit)
		guard let document = PDFDocument(data: data) else { return [] }
		return (0..<document.pageCount).map { index in
			let text = document.page(at: index)?.string?.split(whereSeparator: \.isWhitespace).first
			return text.map(String.init) ?? "<blank>"
		}
		#else
		return []
		#endif
	}

	@Test("break-before: right starts every chapter on an odd page, inserting blank pages")
	func breakBeforeRightInsertsBlankPages() async throws {
		let data = try await HTMLRenderer.renderPDF(html: chapters("break-before: right;"))
		#expect(pageCount(data) == 5)
		#if canImport(PDFKit)
		#expect(pageHeads(data) == ["Eins", "<blank>", "Zwei", "<blank>", "Drei"])
		#endif
	}

	@Test("break-before: left starts on an even page, with a blank first page")
	func breakBeforeLeftInsertsLeadingBlank() async throws {
		let data = try await HTMLRenderer.renderPDF(html: chapters("break-before: verso;"))
		// Eins on page 2, Zwei on 4, Drei on 6.
		#expect(pageCount(data) == 6)
		#if canImport(PDFKit)
		#expect(pageHeads(data) == ["<blank>", "Eins", "<blank>", "Zwei", "<blank>", "Drei"])
		#endif
	}

	@Test("A plain page break adds no blank page")
	func plainBreakAddsNoBlankPage() async throws {
		let data = try await HTMLRenderer.renderPDF(html: chapters("break-before: page;"))
		#expect(pageCount(data) == 3)
	}

	@Test("A side break after a chapter that already filled an odd page adds nothing")
	func rightBreakOnCorrectParityAddsNothing() async throws {
		// Eins, Zwei on pages 1-2 via plain break; Drei wants a right page: page 3.
		let html = "<style>h1.c { break-before: right; }</style><h1>Eins</h1><p>a</p><h1 style=\"break-before: page\">Zwei</h1><p>b</p><h1 class=\"c\">Drei</h1><p>c</p>"
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 3)
	}

	@Test("The same content without the rule stays on one page")
	func withoutRuleStaysSinglePage() async throws {
		let html = threeSections.replacingOccurrences(of: "break-before: page;", with: "")
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 1)
	}

	@Test("Legacy page-break-before: always is honoured identically")
	func legacyAliasMatchesModernProperty() async throws {
		let legacy = threeSections.replacingOccurrences(
			of: "break-before: page;", with: "page-break-before: always;")
		let modern = try await HTMLRenderer.renderPDF(html: threeSections)
		let data = try await HTMLRenderer.renderPDF(html: legacy)
		#expect(pageCount(data) == pageCount(modern))
		#expect(pageCount(data) == 3)
	}

	@Test("A raw <div> page break in Markdown passes through and paginates")
	func markdownRawHTMLPageBreak() async throws {
		let markdown = "# One\n\nText.\n\n<div style=\"page-break-before: always\"></div>\n\n# Two\n"
		let escaped = MarkdownToHTML.convert(markdown)
		#expect(escaped.contains("&lt;div"))
		let html = MarkdownToHTML.convert(markdown, options: [.passThroughRawHTML])
		#expect(html.contains("<div style=\"page-break-before: always\"></div>"))
		#expect(!html.contains("&lt;div"))
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 2)
	}

	@Test("A forced break with nothing above it does not emit a blank first page")
	func noLeadingBlankPage() async throws {
		// The document opens with the breaking element, so the break sits below
		// the body's top margin rather than at y = 0 — the suppression has to be
		// based on painted content, not on the coordinate.
		let data = try await HTMLRenderer.renderPDF(html: threeSections)
		#expect(pageCount(data) == 3)

		#if canImport(PDFKit)
		let document = try #require(PDFDocument(data: data))
		let firstPage = try #require(document.page(at: 0)).string ?? ""
		#expect(firstPage.contains("Alpha"))
		#endif
	}

	@Test("A forced break below existing content is honoured")
	func breakAfterLeadingContentIsKept() async throws {
		let html = """
		<style>h1 { break-before: page; }</style>
		<p>Introduction before any heading.</p>
		<h1>Alpha</h1><p>First.</p>
		<h1>Beta</h1><p>Second.</p>
		"""
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 3)
	}

	@Test("Adjacent forced breaks with nothing between them produce one page break")
	func adjacentForcedBreaksCollapse() async throws {
		let html = """
		<style>.a { break-after: page } h1 { break-before: page }</style>
		<div class="a"><p>Contents</p></div>
		<h1>Alpha</h1><p>First.</p>
		<h1>Beta</h1><p>Second.</p>
		"""
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 3)

		#if canImport(PDFKit)
		let document = try #require(PDFDocument(data: data))
		#expect((try #require(document.page(at: 1)).string ?? "").contains("Alpha"))
		#endif
	}

	@Test("A non-empty block between two forced breaks keeps its own page")
	func contentBetweenForcedBreaksKeepsPage() async throws {
		let html = """
		<style>.a { break-after: page } h1 { break-before: page }</style>
		<div class="a"><p>Contents</p></div>
		<p>Preface</p>
		<h1>Alpha</h1><p>First.</p>
		"""
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 3)
	}

	@Test("break-after: page ends a section")
	func forcedBreakAfter() async throws {
		let html = """
		<style>.section { break-after: page; }</style>
		<div class="section"><p>One.</p></div>
		<div class="section"><p>Two.</p></div>
		<p>Three.</p>
		"""
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 3)
	}

	@Test("A trailing break-after does not emit a blank last page")
	func noTrailingBlankPage() async throws {
		let html = """
		<style>p { break-after: page; }</style>
		<p>Only paragraph.</p>
		"""
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 1)
	}

	#if canImport(PDFKit)
	@Test("break-inside: avoid moves a block that would straddle a page boundary")
	func breakInsideAvoidKeepsBlockTogether() async throws {
		// A 120px spacer, then a ~96px block of five unmargined lines. With a 180px
		// content height the block straddles the boundary and would naturally be
		// split after its third line — but it is short enough to fit on a page of
		// its own, so the preference is satisfiable.
		func html(avoid: Bool) -> String {
			"""
			<style>
			.spacer { height: 120px; }
			.keep p { margin: 0; }
			.keep { \(avoid ? "break-inside: avoid;" : "") }
			</style>
			<div class="spacer"></div>
			<div class="keep">
			<p>Kappa one</p><p>Kappa two</p><p>Kappa three</p>
			<p>Kappa four</p><p>Kappa five</p>
			</div>
			"""
		}
		let options = RenderOptions(pageWidthPx: 400, pageHeightPx: 200, pageMarginPx: 10)

		let split = try #require(PDFDocument(data:
			try await HTMLRenderer.renderPDF(html: html(avoid: false), options: options)))
		let kept = try #require(PDFDocument(data:
			try await HTMLRenderer.renderPDF(html: html(avoid: true), options: options)))

		// Without the rule the block is split across the boundary...
		let splitFirstPage = try #require(split.page(at: 0)).string ?? ""
		#expect(splitFirstPage.contains("Kappa one"))
		#expect(!splitFirstPage.contains("Kappa five"))

		// ...with it, the whole block moves to the next page.
		let keptFirstPage = try #require(kept.page(at: 0)).string ?? ""
		#expect(!keptFirstPage.contains("Kappa one"))

		let keptSecondPage = try #require(kept.page(at: 1)).string ?? ""
		for line in ["Kappa one", "Kappa two", "Kappa three", "Kappa four", "Kappa five"] {
			#expect(keptSecondPage.contains(line), "\(line) should share a page")
		}
	}
	#endif

	@Test("A block taller than the page is still split despite break-inside: avoid")
	func oversizedBlockIsSplitAnyway() async throws {
		let paragraphs = (0 ..< 40).map { "<p>Line number \($0) of a very tall block.</p>" }.joined()
		let html = """
		<style>.keep { break-inside: avoid; }</style>
		<div class="keep">\(paragraphs)</div>
		"""
		let options = RenderOptions(pageWidthPx: 400, pageHeightPx: 200, pageMarginPx: 10)
		let data = try await HTMLRenderer.renderPDF(html: html, options: options)
		// It cannot fit, so the preference is dropped rather than looping forever.
		#expect(pageCount(data) > 1)
	}

	@Test("break-inside rejects forced-break keywords, break-before rejects avoid-only ones")
	func keywordSetsAreNotInterchangeable() {
		func style(_ css: String) -> ComputedStyle {
			applyDeclarations(parseDeclarations(inlineStyle: css),
			                  inheriting: .initial, rootFontSize: 16)
		}
		// `break-inside: page` is invalid — the property has no forced-break value.
		#expect(style("break-inside: page").breakInside == .auto)
		#expect(style("break-inside: avoid").breakInside == .avoid)
		// Column/region variants collapse onto their page equivalents.
		#expect(style("break-inside: avoid-column").breakInside == .avoid)
		#expect(style("break-before: left").breakBefore == .left)
		#expect(style("break-before: verso").breakBefore == .left)
		#expect(style("break-before: right").breakBefore == .right)
		#expect(style("break-before: recto").breakBefore == .right)
		#expect(style("break-inside: right").breakInside == .auto)
		#expect(style("break-before: avoid").breakBefore == .avoid)
		#expect(style("break-before: nonsense").breakBefore == .auto)
	}

	@Test("An auto-height render stays on one page despite forced breaks")
	func autoHeightIgnoresForcedBreaks() async throws {
		// `pageHeightPx: nil` means "one page, as tall as the content" — there is
		// no page boundary for a break to land on.
		let options = RenderOptions(pageHeightPx: nil)
		let data = try await HTMLRenderer.renderPDF(html: threeSections, options: options)
		#expect(pageCount(data) == 1)
	}

	@Test("An empty block that paints only a background still counts as content")
	func backgroundOnlyBlockCountsAsContent() async throws {
		// The banner paints, so the break after it is not a leading blank page.
		let html = """
		<style>.banner { height: 20px; background: #c00; break-after: page; }</style>
		<div class="banner"></div>
		<p>Text below the banner.</p>
		"""
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 2)
	}

	@Test("A decorative wrapper around the content does not defeat blank-page suppression")
	func wrapperBackgroundDoesNotCountAsContent() async throws {
		// A background on an element that *contains* the content is not itself
		// content; the leading blank page must still be suppressed.
		let html = threeSections.replacingOccurrences(
			of: "<style>", with: "<style>body { background: #eee; }\n")
		let data = try await HTMLRenderer.renderPDF(html: html)
		#expect(pageCount(data) == 3)
	}

	// MARK: Margins next to a break

	/// Pages with room for 400px, and a block that leaves 50px of that free.
	private func pdf(_ body: String) async throws -> Data {
		let style = """
		<style>
		body, h1, p { margin: 0; }
		.tall { height: 350px; margin-bottom: 100px; }
		.new { break-before: page; }
		</style>
		"""
		return try await HTMLRenderer.renderPDF(html: style + body, options: RenderOptions(pageWidthPx: 400, pageHeightPx: 440, pageMarginPx: 20))
	}

	@Test("A margin that reaches past the page adds no page", arguments: [
		"<p class=\"tall\">One</p>",
		"<div><p class=\"tall\">One</p></div>",
		"<div style=\"margin-bottom: 30px\"><div style=\"background: #eee\"><p class=\"tall\">One</p></div></div>",
		"<table class=\"tall\"><tr><td style=\"height: 350px\">One</td></tr></table>"
	])
	func trailingMargin(_ body: String) async throws {
		#expect(pageCount(try await pdf(body)) == 1)
	}

	@Test("Nor does one above a forced break", arguments: [
		"<p class=\"tall\">One</p><h1 class=\"new\">Two</h1>",
		"<div><p class=\"tall\">One</p></div><div class=\"new\"><h1>Two</h1></div>",
		"<p class=\"tall\">One</p><div style=\"break-after: page\"></div><h1>Two</h1>",
		"<p class=\"tall\">One</p><h1 style=\"page: other\">Two</h1>"
	])
	func marginAboveForcedBreak(_ body: String) async throws {
		#expect(pageCount(try await pdf(body)) == 2)
	}

	@Test("A block that is kept whole may leave its margin at the end of the page")
	func marginOfKeptBlock() async throws {
		let kept = "<div style=\"break-inside: avoid\"><p style=\"height: 80px; margin-bottom: 60px\">Two</p></div>"
		let body = "<p style=\"height: 300px\">One</p>\(kept)<p style=\"height: 350px\">Three</p>"
		#expect(pageCount(try await pdf(body)) == 2)
	}

	@Test("A height that reaches past the page still does")
	func trailingHeight() async throws {
		#expect(pageCount(try await pdf("<p class=\"tall\">One</p><p>Two</p>")) == 2)
		#expect(pageCount(try await pdf("<p class=\"tall\" style=\"padding-bottom: 60px\">One</p>")) == 2)
	}

	#if canImport(PDFKit)
	/// How far the first text on each page is from the top of the paper, in points.
	private func textTops(_ data: Data) throws -> [Double] {
		let document = try #require(PDFDocument(data: data))
		return (0..<document.pageCount).compactMap { document.page(at: $0) }.map { page in
			Double(page.bounds(for: .mediaBox).height - page.characterBounds(at: 0).maxY)
		}
	}

	@Test("The page after an unforced break opens with the next box, not with its margin", arguments: [
		"<p class=\"tall\">One</p><p>Two</p>",
		"<p class=\"tall\" style=\"margin: 0\">One</p><p style=\"margin-top: 90px\">Two</p>",
		"<p class=\"tall\">One</p><div><div style=\"margin-top: 200px\"><p>Two</p></div></div>",
		"<p class=\"tall\">One</p><p style=\"margin-top: 1000px\">Two</p>"
	])
	func marginBelowUnforcedBreak(_ body: String) async throws {
		let tops = try textTops(try await pdf(body))
		#expect(tops.count == 2)
		#expect(abs(tops[0] - tops[1]) < 0.5)
	}

	@Test("Below a forced break, and inside a border or padding, a margin stays")
	func marginsThatStay() async throws {
		for body in [
			"<p class=\"tall\">One</p><div style=\"break-after: page\"></div><p style=\"margin-top: 40px\">Two</p>",
			"<p class=\"tall\">One</p><div style=\"padding-top: 10px\"><p style=\"margin-top: 30px\">Two</p></div>"
		] {
			let tops = try textTops(try await pdf(body))
			#expect(tops.count == 2)
			#expect(abs(tops[1] - tops[0] - 40 * 0.75) < 0.5)
		}
	}

	@Test("A link to a wrapper leads to the top of the page its content opens")
	func linkIntoDroppedMargin() async throws {
		let data = try await pdf("<p><a href=\"#s\">Link</a></p><p class=\"tall\">One</p><section id=\"s\"><h1 style=\"margin-top: 90px\">Two</h1></section>")
		let document = try #require(PDFDocument(data: data))
		let action = try #require(document.page(at: 0)?.annotations.first?.action as? PDFActionGoTo)
		#expect(document.pageCount == 2)
		#expect(action.destination.page === document.page(at: 1))
		#expect(abs(action.destination.point.y - (440 - 20) * 0.75) < 0.5)
	}

	/// The box ends on the first page, its text on the second, beside the margin
	/// between the two paragraphs.
	@Test("Text that hangs out of a box is on the next page, whatever margin it hangs into")
	func overflowIntoMargin() async throws {
		let lines = (10..<34).map { "Line\($0)" }
		let data = try await pdf("""
			<div style="height: 200px"><p style="line-height: 20px">\(lines.joined(separator: "<br>"))</p></div>
			<p style="margin-top: 300px">Two</p>
			""")
		let document = try #require(PDFDocument(data: data))
		#expect(document.pageCount == 2)
		#expect(document.page(at: 0)?.string?.contains("Line29") == true)
		let second = document.page(at: 1)?.string?.split(whereSeparator: \.isWhitespace).map(String.init)
		#expect(second == ["Line30", "Line31", "Line32", "Line33", "Two"])
	}

	@Test("Margins in a table cell leave the lines of the other cells alone")
	func marginBesideText() async throws {
		let lines = (10..<50).map { "Line\($0)" }
		let data = try await pdf("""
			<table><tr><td><p class="tall">One</p><p>Two</p></td><td>\(lines.joined(separator: "<br>"))</td></tr></table>
			""")
		let text = try #require(PDFDocument(data: data)?.string)
		#expect(lines.filter { !text.contains($0) }.isEmpty)
	}
	#endif

	@Test("Modern and legacy spellings cascade as one property, in source order")
	func aliasesCascadeTogether() async throws {
		// Both spellings target the same property, so the later declaration wins
		// regardless of which spelling it uses. Keying them separately would make
		// the outcome depend on dictionary iteration order.
		let legacyThenModern = """
		<style>h1 { page-break-before: always; break-before: auto; }</style>
		<h1>Alpha</h1><p>First.</p>
		<h1>Beta</h1><p>Second.</p>
		"""
		let modernThenLegacy = """
		<style>h1 { break-before: auto; page-break-before: always; }</style>
		<h1>Alpha</h1><p>First.</p>
		<h1>Beta</h1><p>Second.</p>
		"""
		#expect(pageCount(try await HTMLRenderer.renderPDF(html: legacyThenModern)) == 1)
		#expect(pageCount(try await HTMLRenderer.renderPDF(html: modernThenLegacy)) == 2)
	}

	@Test("Fragmentation properties are not inherited")
	func notInherited() {
		var parent = ComputedStyle.initial
		parent.breakBefore = .page
		parent.breakInside = .avoid
		let child = ComputedStyle.inheriting(from: parent)
		#expect(child.breakBefore == .auto)
		#expect(child.breakInside == .auto)
	}

	#if canImport(PDFKit)
	/// Whether any page of the PDF ends with the text `Zwischen`.
	private func headingEndsAPage(_ data: Data) -> Bool {
		guard let document = PDFDocument(data: data) else { return false }
		return (0..<document.pageCount).contains { index in
			(document.page(at: index)?.string ?? "")
				.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("Zwischen")
		}
	}
	#endif

	@Test("A heading is never left alone at the foot of a page before a list, table, quote or code")
	func headingStaysWithFollowingBlock() async throws {
		#if canImport(PDFKit)
		let followers = [
			"<ul><li>Eins</li><li>Zwei</li></ul>",
			"<table><tr><td>Eins</td></tr></table>",
			"<blockquote>Eins</blockquote>",
			"<pre>Eins</pre>"
		]
		for follower in followers {
			// Sweep the filler height so the heading lands at the foot of page 1
			// for at least one count.
			for count in 15...70 {
				let filler = (1...count).map { "<p>Zeile \($0)</p>" }.joined()
				let data = try await HTMLRenderer.renderPDF(html: filler + "<h2>Zwischen</h2>" + follower)
				#expect(!headingEndsAPage(data), "\(follower) after \(count) paragraphs")
			}
		}
		#endif
	}

	@Test("A heading whose list cannot fit on any page is not moved forever")
	func headingBeforeTallListTerminates() async throws {
		let items = (1...300).map { "<li>Punkt \($0)</li>" }.joined()
		let data = try await HTMLRenderer.renderPDF(html: "<h2>Zwischen</h2><ul>\(items)</ul>")
		#expect(pageCount(data) >= 2)
		#if canImport(PDFKit)
		let document = try #require(PDFDocument(data: data))
		let firstPageText = try #require(document.page(at: 0)?.string)
		#expect(firstPageText.contains("Zwischen"))
		#endif
	}
}
