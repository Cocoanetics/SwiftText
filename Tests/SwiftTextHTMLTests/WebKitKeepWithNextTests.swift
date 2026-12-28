//  WebKitKeepWithNextTests.swift
//  SwiftTextHTMLTests
//
//  WebKit's paginator parses `break-after: avoid` but does not act on it, so the
//  print preparation does (see `PrintKeepWithNext`). Every box here has its height
//  in CSS pixels, of which an A4 page with 2 cm margins holds 971: where things
//  land does not depend on the runner's fonts.

#if os(macOS) || os(iOS)
import Foundation
import PDFKit
import Testing
@testable import SwiftTextHTML

private let paper = CGSize(width: 595.28, height: 841.89)

extension WebKitIntegrationTests {
	/// Each case starts a page, on which `filler` pixels leave room for the heading
	/// but not for the start of what follows it.
	private func chapters(_ cases: [(name: String, body: String)], filler: Int, css: String = "h2, h3, .label { break-after: avoid; }") -> String {
		let body = cases.map { "<div class=\"filler\">fill-\($0.name)</div>\($0.body)" }.joined(separator: "\n")
		return """
		<html><head><style>
		@page { size: A4; margin: 2cm; }
		body { margin: 0; font: 16px/20px sans-serif; }
		h2, h3, .label { margin: 20px 0 10px; font-size: 20px; line-height: 20px; }
		p, li, pre { margin: 0; orphans: 2; widows: 2; }
		ul, table, pre, figure { margin: 0; }
		table { border-collapse: collapse; }
		th, td { height: 24px; padding: 0 8px; }
		.filler { height: \(filler)px; break-before: page; }
		\(css)
		</style></head><body>\(body)</body></html>
		"""
	}

	private func lines(_ name: String) -> String {
		"next-\(name)<br>two<br>three<br>four<br>five<br>six"
	}

	/// The zero-based pages that show `text`.
	private func pages(of text: String, in document: PDFDocument) -> [Int] {
		(0 ..< document.pageCount).filter { document.page(at: $0)?.string?.contains(text) == true }
	}

	private var headingCases: [(name: String, body: String)] {
		[
			("paragraph", "<h2>head-paragraph</h2><p>\(lines("paragraph"))</p>"),
			("run", "<h2>head-run</h2><h3>sub-run</h3><p>\(lines("run"))</p>"),
			("label", "<p class=\"label\">head-label</p><p>\(lines("label"))</p>"),
			("list", "<h2>head-list</h2><ul><li>\(lines("list"))</li><li>second</li></ul>"),
			("table", "<h2>head-table</h2><table><thead><tr><th>top-table</th></tr></thead><tbody>"
				+ "<tr><td>next-table</td></tr>" + String(repeating: "<tr><td>row</td></tr>", count: 6) + "</tbody></table>"),
			("figure", "<h2>head-figure</h2><figure style=\"break-inside: avoid\"><div style=\"height: 100px\"></div><figcaption>next-figure</figcaption></figure>"),
			("image", "<h2>head-image</h2><p><svg width=\"200\" height=\"100\"><text y=\"60\">next-image</text></svg></p>"),
			("code", "<h2>head-code</h2><pre style=\"break-inside: avoid\">next-code\ntwo\nthree\nfour\nfive</pre>"),
			("section", "<section style=\"border-top: 2px solid\"><h2>head-section</h2><p>\(lines("section"))</p></section>"),
			("header", "<header><h2>head-header</h2></header><div><p>\(lines("header"))</p></div>")
		]
	}

	@Test("A heading at the foot of a page moves on with what follows it", .timeLimit(.minutes(2)),
	      arguments: ["break-after: avoid", "page-break-after: avoid"])
	func headingsStayWithWhatFollows(rule: String) async throws {
		let document = try await paginate(chapters(headingCases, filler: 890, css: "h2, h3, .label { \(rule); }"))
		for (name, _) in headingCases {
			let head = pages(of: "head-\(name)", in: document), next = pages(of: "next-\(name)", in: document)
			#expect(head.count == 1, "\(name): the heading is on pages \(head)")
			#expect(head == next, "\(name): the heading is on page \(head), what follows it on \(next)")
			#expect(head != pages(of: "fill-\(name)", in: document), "\(name): the fixture no longer reaches the foot of the page")
		}
		#expect(pages(of: "sub-run", in: document) == pages(of: "head-run", in: document))
		#expect(pages(of: "top-table", in: document) == pages(of: "head-table", in: document))
		#expect(document.pageCount == headingCases.count * 2)
	}

	@Test("Out-of-flow content within the first lines does not interrupt print preparation", .timeLimit(.minutes(2)))
	func inlineFlowInterruptions() async throws {
		let interruptions = [
			"<span style=\"float: right\">aside</span>",
			"<span style=\"display: none\">hidden</span>",
			"<span style=\"position: absolute\">aside</span>",
			"<style>.unused { color: red }</style>",
			"<script>void 0;</script>"
		]
		var cases: [(name: String, body: String)] = []
		for (index, interruption) in interruptions.enumerated() {
			for inline in [false, true] {
				let name = "flow-\(index)-\(inline)"
				let text = inline ? "<em>next-\(name)</em>" : "next-\(name)"
				cases.append((name, "<h2>head-\(name)</h2><p>Text\(interruption) \(text)<br>two<br>three<br>four<br>five<br>six</p>"))
			}
		}
		let rows = String(repeating: "<tr><td>row</td></tr>", count: 60)
		cases.append(("table", "<table><thead><tr><th>repeated-header</th></tr></thead><tbody>\(rows)</tbody></table>"))
		let document = try await paginate(chapters(cases, filler: 890))
		for (name, _) in cases.dropLast() {
			let head = pages(of: "head-\(name)", in: document)
			#expect(head.count == 1)
			#expect(head == pages(of: "next-\(name)", in: document))
			#expect(head != pages(of: "fill-\(name)", in: document))
		}
		#expect(pages(of: "repeated-header", in: document).count >= 2)
	}

	/// `display: contents` leaves an element without a box, so its content belongs to the lines around it.
	@Test("Text in a display: contents element counts as part of the lines around it", .timeLimit(.minutes(2)))
	func displayContentsWithinTheFirstLines() async throws {
		let open = "<span style=\"display: contents\">", rest = "<br>two<br>three<br>four<br>five<br>six"
		var cases: [(name: String, body: String)] = [
			("middle", "<p>Text \(open)next-middle</span> more\(rest)</p>"),
			("first", "<p>\(open)next-first</span> more\(rest)</p>"),
			("nested", "<p>\(open)\(open)Text</span> \(open)next-nested</span></span> more\(rest)</p>"),
			("floated", "<p>Text <span style=\"display: contents; float: right\">next-floated</span> more\(rest)</p>"),
			// The block ends the lines, too few of them to be divided, wherever it is found.
			("block", "<div class=\"text\">Text \(open)next-block<br>two<div>under-block</div>tail</span></div>"),
			("after", "<div class=\"text\">Text \(open)next-after<br>two</span><div>under-after</div>tail</div>"),
			// An empty block ends them as well, and what comes below is text again.
			("empty", "<div class=\"text\">next-empty<br>two<div></div>under-empty<br>four<br>five</div>")
		].map { ($0.0, "<h2>head-\($0.0)</h2>\($0.1)") }
		let rows = String(repeating: "<tr><td>row</td></tr>", count: 60)
		cases.append(("table", "<table><thead><tr><th>repeated-header</th></tr></thead><tbody>\(rows)</tbody></table>"))
		let css = "h2 { break-after: avoid; } .text { orphans: 2; widows: 2; }"
		let document = try await paginate(chapters(cases, filler: 890, css: css))
		for (name, _) in cases.dropLast() {
			let head = pages(of: "head-\(name)", in: document)
			#expect(head.count == 1, "\(name): the heading is on pages \(head)")
			#expect(head == pages(of: "next-\(name)", in: document), "\(name): the heading was left behind")
			#expect(head != pages(of: "fill-\(name)", in: document), "\(name): the fixture no longer reaches the foot of the page")
		}
		#expect(pages(of: "repeated-header", in: document).count >= 2)
	}

	/// Two of the boxes fit side by side, and the eight rows of them are taller than a page. There is no
	/// space between them, as that would be text on every row.
	@Test("A heading stays with the first rows of inline images", .timeLimit(.minutes(2)))
	func inlineImagesCountAsLines() async throws {
		let size = "width=\"250\" height=\"150\""
		let images = [
			("img", "<img \(size) src=\"data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7\">"),
			("svg", "<svg \(size)><rect \(size)/></svg>"),
			("canvas", "<canvas \(size)></canvas>"),
			("video", "<video \(size)></video>")
		]
		let cases = images.flatMap { kind, image -> [(name: String, body: String)] in
			let row = Array(repeating: image, count: 16).joined()
			return [
				("\(kind)-only", "<h2>head-\(kind)-only</h2><p>\(row)</p>"),
				("\(kind)-text", "<h2>head-\(kind)-text</h2><p>next-\(kind)-text \(row)</p>")
			]
		}
		let document = try await paginate(chapters(cases, filler: 890))
		for (name, _) in cases {
			let head = try #require(pages(of: "head-\(name)", in: document).first)
			let fill = try #require(pages(of: "fill-\(name)", in: document).first)
			#expect(pages(of: "head-\(name)", in: document).count == 1)
			#expect(head == fill + 1, "\(name): the heading is on page \(head), the filler on \(fill)")
			if name.hasSuffix("text") { #expect(pages(of: "next-\(name)", in: document) == [head]) }
		}
		// The filler, the heading with its first rows, and the other rows.
		#expect(document.pageCount == cases.count * 3)
	}

	/// The page replaces a DOM method, so that laying the boxes fails once all of them are in the document.
	@Test("An error while headings are kept does not stop the division of tables", .timeLimit(.minutes(2)))
	func failedKeepStillDividesTables() async throws {
		let rows = String(repeating: "<tr><td>row</td></tr>", count: 60)
		let table = "<table><thead><tr><th>repeated-header</th></tr></thead><tbody>\(rows)</tbody></table>"
		let css = "h2 { break-after: avoid; } .filler + h2 { font-style: italic; }"
		let browser = self.browser(chapters([("text", "<h2>head-text</h2><p>\(lines("text"))</p>"), ("table", table)], filler: 890, css: css))
		let webView = try await browser.loadedWebView()
		_ = try await webView.evaluateJavaScript("""
		window.keptWhenFailing = 0;
		const setProperty = CSSStyleDeclaration.prototype.setProperty;
		CSSStyleDeclaration.prototype.setProperty = function(name, ...rest) {
			const kept = document.querySelectorAll('swifttext-keep').length;
			if (name === 'margin-bottom' && kept) {
				window.keptWhenFailing = kept;
				throw new Error('refused');
			}
			return setProperty.call(this, name, ...rest);
		};
		void 0;
		""")
		let document = try #require(PDFDocument(data: try await browser.exportPaginatedPDFData(paperSize: paper)))
		#expect(pages(of: "repeated-header", in: document).count >= 2)
		#expect(pages(of: "head-text", in: document).count == 1)
		let kept = try await webView.evaluateJavaScript("window.keptWhenFailing") as? Int
		#expect(kept == 1, "the fixture no longer fails with a box in place")
		let clean = try await webView.evaluateJavaScript("""
		!document.querySelector('swifttext-keep, [data-swift-text-keep-selectors]')
			&& Array.from(document.styleSheets).every(sheet => Array.from(sheet.cssRules).every(rule => !rule.cssText.includes('swift-text-keep')))
		""") as? Bool
		#expect(clean == true, "boxes or selector markers are left behind")
	}

	@Test("Print boxes preserve adjacent and positional selectors", .timeLimit(.minutes(2)))
	func keepBoxesPreserveSelectors() async throws {
		let css = """
		h2 { break-before: page; break-after: avoid; }
		.kicker { break-before: page; }
		.kicker + h2 { break-before: auto; font-size: 24px; }
		section:nth-child(even) { font-size: 26px; }
		hr + h3 { font-size: 28px; border-top: 0; }
		tr { font-size: 16px; } tr:nth-child(even) { font-size: 30px; }
		"""
		let body = "<p class=\"kicker\">kicker-text</p><h2>head-selectors</h2><p>next-selectors</p>"
			+ "<section>even-text</section><hr><h3>adjacent-text</h3><p>last-text</p>"
			+ "<table><tbody><tr><td>first-row</td></tr><tr><td>second-row</td></tr></tbody></table>"
		let html = chapters([("selectors", body)], filler: 300, css: css)
		let browser = self.browser(html)
		let webView = try await browser.loadedWebView()
		let script = """
		(function() {
			\(PrintKeepWithNext.script)
			function rectZoomFactor() { return 1; }
			const selectors = ['h2', 'section', 'h3'];
			const read = () => selectors.map(selector => {
				const style = getComputedStyle(document.querySelector(selector));
				return [style.breakBefore, style.fontSize, style.borderTopWidth];
			});
			const before = JSON.stringify(read());
			keepWithNext(971);
			const during = JSON.stringify(read());
			const count = document.querySelectorAll('swifttext-keep').length;
			// Fragmenting a table must still let its rows match positional rules.
			const table = document.querySelector('table');
			table.deleteRow(0);
			const liveRows = getComputedStyle(table.rows[0]).fontSize === '16px';
			window.dispatchEvent(new Event('afterprint'));
			return before === during && liveRows && count > 0 && !document.querySelector('[data-swift-text-keep-selectors]');
		})();
		"""
		let preserved = try await webView.evaluateJavaScript(script) as? Bool
		#expect(preserved == true)
		let document = try #require(PDFDocument(data: try await browser.exportPaginatedPDFData(paperSize: paper)))
		#expect(pages(of: "kicker-text", in: document) == pages(of: "head-selectors", in: document))
	}

	/// The boxes that hold a heading and its text together take up no room.
	@Test("Where everything fits, break-after: avoid moves nothing", .timeLimit(.minutes(2)))
	func keptHeadingsStayInPlace() async throws {
		let cases = headingCases + [
			("wrapper", "<p>above-wrapper</p><header><h2>head-wrapper</h2><p>subtitle-wrapper</p></header><p>next-wrapper</p>"),
			("float", "<div style=\"float: right; height: 90px\">side</div><h2 style=\"clear: both\">head-float</h2><p>text</p>"),
			("negative", "<p style=\"margin-bottom: 30px\">text</p><h2 style=\"margin-top: -5px\">head-negative</h2><p>text</p>"),
			("sibling", "<hr><h2 class=\"tight\">head-sibling</h2><p>text</p><p>text</p><h3>sub-sibling</h3>loose text")
		]
		func layout(_ rule: String) async throws -> [[(text: String, top: CGFloat)]] {
			let css = "header, h2, h3, .label { break-after: \(rule); break-inside: avoid; line-height: 16px; }"
				+ "p, header { margin: 1em 0; } header h2 { margin: 0; } hr + h2 { margin-top: 0; } p + h3 { margin-top: 35px; }"
			let document = try await paginate(chapters(cases, filler: 300, css: css))
			return (0 ..< document.pageCount).map { index in
				guard let page = document.page(at: index), let all = page.selection(for: page.bounds(for: .mediaBox)) else { return [] }
				return all.selectionsByLine().map { ($0.string ?? "", $0.bounds(for: page).maxY) }
			}
		}
		let kept = try await layout("avoid"), free = try await layout("auto")
		#expect(kept.count == cases.count)
		#expect(kept.map { $0.map(\.text) } == free.map { $0.map(\.text) })
		for (keptPage, freePage) in zip(kept, free) {
			for (keptLine, freeLine) in zip(keptPage, freePage) {
				#expect(abs(keptLine.top - freeLine.top) < 0.2, "\(keptLine.text) moved from \(freeLine.top) to \(keptLine.top)")
			}
		}
	}

	/// WebKit cuts the page at the top edge of the box it moves. Where a tight line height lets the
	/// letters rise above their line, they used to be drawn at the foot of the page before as well.
	@Test("A heading that moves is drawn once, below the page's top margin", .timeLimit(.minutes(2)))
	func movedHeadingIsDrawnOnce() async throws {
		let cases = [
			("bare", "<h2>head-bare</h2><p>\(lines("bare"))</p>"),
			("boxed", "<section style=\"break-inside: avoid\"><h2>head-boxed</h2><p>\(lines("boxed"))</p></section>"),
			("run", "<h2>head-run</h2><h3>sub-run</h3><p>\(lines("run"))</p>")
		]
		let css = "h2, h3 { break-after: avoid; break-inside: avoid; } h2 { font-size: 40px; line-height: 28px; }"
		// Just above the foot of the page, and so close to it that the heading itself does not fit.
		for filler in [890, 940] {
			let document = try await paginate(chapters(cases, filler: filler, css: css))
			for (name, _) in cases {
				let head = pages(of: "head-\(name)", in: document)
				#expect(head.count == 1, "\(name) at \(filler): drawn on pages \(head)")
				#expect(head == pages(of: "next-\(name)", in: document))
				guard let index = head.first, let page = document.page(at: index), let found = document.findString("head-\(name)", withOptions: []).first else { continue }
				let top = page.bounds(for: .mediaBox).height - 2 / 2.54 * 72
				#expect(found.bounds(for: page).maxY < top + 0.5, "\(name) at \(filler): starts above the page's content")
				#expect(found.bounds(for: page).maxY > top - 12, "\(name) at \(filler): leaves a gap at the top of the page")
			}
		}
	}

	@Test("Where a heading cannot stay with what follows, nothing is lost and no page is blank", .timeLimit(.minutes(2)))
	func headingsThatCannotStay() async throws {
		let code = (1 ... 60).map { $0 == 1 ? "next-code" : "code" }.joined(separator: "\n")
		let labels = (1 ... 60).map { "<p class=\"label\">label-\($0).</p>" }.joined()
		let cases = [
			// A page holds the figure or the heading above it, not both: the heading keeps its place.
			("figure", "<h2>head-figure</h2><figure style=\"break-inside: avoid; height: 940px\">next-figure</figure>"),
			// Code longer than a page is divided whatever its rule says, so its first lines keep the heading.
			("code", "<h2>head-code</h2><pre style=\"break-inside: avoid\">\(code)</pre>"),
			// A run longer than a page has to end one; its last blocks still stay with the text.
			("labels", "\(labels)<p>\(lines("labels"))</p>"),
			("break", "<h2>head-break</h2><p style=\"break-before: page\">next-break</p>"),
			("end", "<h2>head-end</h2>")
		]
		let document = try await paginate(chapters(cases, filler: 890))
		func first(_ text: String) throws -> Int {
			let found = pages(of: text, in: document)
			#expect(found.count == 1, "\(text) is on pages \(found)")
			return try #require(found.first)
		}
		#expect(try first("head-figure") == first("fill-figure"))
		#expect(try first("next-figure") == first("fill-figure") + 1)
		#expect(try first("head-code") == first("next-code"))
		#expect(try first("head-code") == first("fill-code") + 1)
		for label in 1 ... 60 { _ = try first("label-\(label).") }
		#expect(try first("label-60.") == first("next-labels"))
		#expect(try first("head-break") == first("fill-break"))
		#expect(try first("next-break") == first("fill-break") + 1)
		#expect(try first("head-end") == first("fill-end"))
		#expect(try first("head-end") == document.pageCount - 1)
		for index in 0 ..< document.pageCount {
			#expect(document.page(at: index)?.string?.isEmpty == false, "page \(index + 1) is blank")
		}
	}

	/// A table longer than a page starts on a new one when WebKit's offset for it is uncertain.
	/// Its heading goes with it, unless that opens a page itself.
	@Test("A long table beyond page one keeps its heading", .timeLimit(.minutes(2)), arguments: ["auto", "page"])
	func longTableKeepsItsHeading(breakBefore: String) async throws {
		let rows = (1 ... 60).map { "<tr><td>row-\($0).</td></tr>" }.joined()
		let body = "<h2 style=\"break-before: \(breakBefore)\">head-long</h2><h3>sub-long</h3><table><thead><tr><th>top-long</th></tr></thead><tbody>\(rows)</tbody></table>"
		let css = "h2, h3 { break-after: avoid; break-inside: avoid; }"
		let document = try await paginate(chapters([("first", "<p>text</p>"), ("long", body)], filler: 500, css: css))
		let head = try #require(pages(of: "head-long", in: document).first)
		#expect(pages(of: "head-long", in: document).count == 1)
		#expect(pages(of: "sub-long", in: document) == [head])
		#expect(pages(of: "row-1.", in: document) == [head], "the heading was left behind")
		#expect(pages(of: "row-20.", in: document) == [head], "the table's first page is mostly empty")
		for row in 1 ... 60 { #expect(pages(of: "row-\(row).", in: document).count == 1, "row \(row) is lost or repeated") }
		for index in head ..< document.pageCount {
			#expect(document.page(at: index)?.string?.contains("top-long") == true, "page \(index + 1) has no table header")
		}
	}

	/// The boxes laid for one print are taken out before the next.
	@Test("A second export of a document breaks at the same places", .timeLimit(.minutes(2)))
	func repeatedExport() async throws {
		let rows = (1 ... 60).map { "<tr><td>row-\($0).</td></tr>" }.joined()
		let long = "<h2>head-long</h2><table><thead><tr><th>top-long</th></tr></thead><tbody>\(rows)</tbody></table>"
		let browser = self.browser(chapters(headingCases + [("long", long)], filler: 890, css: "h2, h3, .label { break-after: avoid; break-inside: avoid; }"))
		var exports: [[String]] = []
		for _ in 0 ..< 2 {
			let document = try #require(PDFDocument(data: try await browser.exportPaginatedPDFData(paperSize: paper)))
			exports.append((0 ..< document.pageCount).map { document.page(at: $0)?.string ?? "" })
			#expect(pages(of: "head-long", in: document) == pages(of: "row-1.", in: document))
		}
		#expect(exports[0] == exports[1])
	}

	/// Seven rows fit below the heading. The number has to be odd: the next part of the table then starts
	/// with a row that was even, and a marker left from the first export would still color it in the second.
	@Test("Repeated exports restore selector markers on cloned table fragments", .timeLimit(.minutes(2)))
	func repeatedExportRestoresClonedSelectorMarkers() async throws {
		let rows = (1 ... 20).map { index in
			"<tr data-swift-text-keep-selectors=\"row-\(index)\"><td>row-\(index).</td></tr>"
		}.joined()
		let table = "<table data-swift-text-keep-selectors=\"authored-table\"><thead><tr><th>header</th></tr></thead><tbody>\(rows)</tbody></table>"
		let css = "h2 { break-after: avoid; break-inside: avoid; } tbody td { height: 120px; } :nth-child(even) { background: red; }"
		let browser = self.browser(chapters([("styles", "<h2>head-styles</h2>\(table)")], filler: 890, css: css))
		let webView = try await browser.loadedWebView()
		let setup = """
		window.keepRowStyles = () => JSON.stringify(Array.from(document.querySelectorAll('tbody tr'), row => getComputedStyle(row).backgroundColor));
		window.keepPrintedStyles = [];
		// This handler runs before print preparation's afterprint cleanup, so it
		// records the styles used to draw the PDF, while selectors are protected.
		window.addEventListener('afterprint', () => window.keepPrintedStyles.push(window.keepRowStyles()));
		for (const element of document.querySelectorAll('table, table *')) {
			element.dataset.expectedKeepMarker = element.getAttribute('data-swift-text-keep-selectors') || '';
		}
		void 0;
		"""
		_ = try await webView.evaluateJavaScript(setup)
		for index in 0 ..< 2 {
			let expected = try await webView.evaluateJavaScript("window.keepRowStyles()") as? String
			let document = try #require(PDFDocument(data: try await browser.exportPaginatedPDFData(paperSize: paper)))
			#expect(document.pageCount > 1)
			let printed = try await webView.evaluateJavaScript("window.keepPrintedStyles[\(index)]") as? String
			#expect(printed == expected, "export \(index + 1): rows must use their freshly captured authored styles")
			let restored = try await webView.evaluateJavaScript("""
			Array.from(document.querySelectorAll('table, table *, [data-swift-text-keep-selectors]')).every(element =>
				element.getAttribute('data-swift-text-keep-selectors') === (element.dataset.expectedKeepMarker || null))
			""") as? Bool
			#expect(restored == true, "export \(index + 1): clones must recover authored attributes or have their temporary markers removed")
			if index == 0 {
				let count = try await webView.evaluateJavaScript("document.querySelector('tbody').rows.length") as? Int
				#expect(count == 7, "the fixture no longer moves even rows to odd places")
			}
		}
	}

	private func browser(_ html: String) -> WebKitBrowser {
		let browser = WebKitBrowser(htmlString: html)
		browser.timeout = 30
		browser.frameSize = paper
		browser.preserveFrameHeight = true
		return browser
	}

	#if os(macOS)
	/// Each run of named pages is printed on its own from the same document.
	@Test("Headings stay with their text in every run of named pages", .timeLimit(.minutes(2)))
	func headingsStayInNamedPageRuns() async throws {
		let css = "@page wide { size: A4 landscape; } .wide { page: wide; } h2 { break-after: avoid; }"
		let html = chapters([
			("one", "<h2>head-one</h2><p>\(lines("one"))</p><div class=\"wide\"><p>wide-text</p></div>"),
			("two", "<h2>head-two</h2><p>\(lines("two"))</p>")
		], filler: 890, css: css)
		let browser = self.browser(html)
		let printed = try await browser.exportPaginatedPDFDataWithBlankPages(paperSize: paper, namedPages: WebKitNamedPages(css: css))
		let document = try #require(PDFDocument(data: printed.data))
		#expect(pages(of: "wide-text", in: document).count == 1)
		for name in ["one", "two"] {
			let head = pages(of: "head-\(name)", in: document)
			#expect(head.count == 1, "\(name) is on pages \(head)")
			#expect(head == pages(of: "next-\(name)", in: document))
			#expect(head != pages(of: "fill-\(name)", in: document))
		}
	}

	/// Holds WebKit's `afterprint` back from every listener added later, and has `then` run in its place.
	private func holdBackAfterprint(then: String) -> String {
		"""
		window.addEventListener('afterprint', event => {
			if (!event.isTrusted) return;
			event.stopImmediatePropagation();
			\(then)
		}, { capture: true });
		void 0;
		"""
	}

	/// The page can see the end of a print later than WebKit's own process does (#335). That happens
	/// rarely, so the page delays the event here.
	@Test("An export returns only once the page has seen the print end", .timeLimit(.minutes(2)))
	func exportWaitsForThePageToSeeThePrintEnd() async throws {
		let browser = self.browser(chapters([("late", "<h2>head-late</h2><p>\(lines("late"))</p>")], filler: 890))
		let webView = try await browser.loadedWebView()
		_ = try await webView.evaluateJavaScript(holdBackAfterprint(then: "setTimeout(() => window.dispatchEvent(new Event('afterprint')), 300);"))
		_ = try await webView.evaluateJavaScript("window.printsEnded = 0; window.addEventListener('afterprint', () => { window.printsEnded += 1; }); void 0;")
		for index in 1 ... 2 {
			let document = try #require(PDFDocument(data: try await browser.exportPaginatedPDFData(paperSize: paper)))
			let ended = try await webView.evaluateJavaScript("window.printsEnded") as? Int
			#expect(ended == index, "export \(index) returned before the page saw its print end")
			#expect(pages(of: "head-late", in: document) == pages(of: "next-late", in: document), "export \(index) was not prepared")
		}
	}

	@Test("A page that never sees the print end does not hold up the export", .timeLimit(.minutes(2)))
	func missingPrintEndDoesNotHang() async throws {
		let webView = try await browser(chapters([("lost", "<p>text-lost</p>")], filler: 300)).loadedWebView()
		_ = try await webView.evaluateJavaScript(holdBackAfterprint(then: ""))
		let data = try await WebKitBrowser.paginatedPDFData(from: webView, paperSize: paper, endTimeout: 0.5)
		let document = try #require(PDFDocument(data: data))
		#expect(pages(of: "text-lost", in: document).count == 1)
	}

	/// WebKit announces a print to the page, which is prepared at that moment, only if the print before
	/// has ended. It ends one from a timer that has to wait while a panel is open or the machine is busy.
	@Test("Each of many prints in a row is prepared, also while a panel is open", .timeLimit(.minutes(2)))
	func printsInARowWhileAPanelIsOpen() async throws {
		let names = ["one", "two", "three"]
		let css = "@page wide { size: A4 landscape; } .wide { page: wide; } h2 { break-after: avoid; }"
		let rows = String(repeating: "<tr><td>row</td></tr>", count: 12)
		let html = chapters(names.map { name in
			let table = "<div style=\"height: 500px\"></div><table><thead><tr><th>top-\(name)</th></tr></thead><tbody>\(rows)</tbody></table>"
			return (name, "<h2>head-\(name)</h2><p>\(lines(name))</p><div class=\"wide\">\(table)</div>")
		}, filler: 890, css: css)
		func export() async throws -> Data {
			try await browser(html).exportPaginatedPDFDataWithBlankPages(paperSize: paper, namedPages: WebKitNamedPages(css: css)).data
		}

		let panel = await OpenPanel()
		defer { panel.close() }
		// Six prints of each document, a heading's and a table's in turn, and two documents at once.
		async let first = export(), second = export()
		for data in try await [first, second] {
			let document = try #require(PDFDocument(data: data))
			for name in names {
				let head = pages(of: "head-\(name)", in: document)
				#expect(head.count == 1, "\(name) is on pages \(head)")
				#expect(head == pages(of: "next-\(name)", in: document), "\(name): the heading was left behind")
				#expect(pages(of: "top-\(name)", in: document).count == 2, "\(name): the table's second page has no header")
			}
		}
	}
	#endif
}

#if os(macOS)
/// Keeps the main run loop in the mode of a modal panel, without showing one.
@MainActor
private final class OpenPanel {
	private var isOpen = true

	init() async {
		_ = NSApplication.shared // makes that mode one in which the main queue is served
		await withCheckedContinuation { continuation in
			// From a timer, as a panel opens from an event: in a loop within a task no other task runs.
			RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { _ in
				MainActor.assumeIsolated {
					continuation.resume()
					while self.isOpen { RunLoop.main.run(mode: .modalPanel, before: Date(timeIntervalSinceNow: 0.1)) }
				}
			}, forMode: .default)
		}
	}

	func close() {
		isOpen = false
	}
}
#endif
#endif
