import Foundation
import Testing
import SwiftTextHTML
import SwiftTextCSS
import SwiftTextPDFWriter
@testable import SwiftTextRender

@Suite struct TaggedTableTests {
	private let options = RenderOptions(pageWidthPx: 300, pageHeightPx: 220, pageMarginPx: 24, compressStreams: false, imageLoader: nil)

	private func render(_ html: String, css: [String] = []) async throws -> TaggedPDF {
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: html, css: css, options: options, warningHandler: { _ in }))
		try pdf.validate()
		return pdf
	}

	/// The structure below an element as nested tags, with each cell's text.
	private func grid(_ pdf: TaggedPDF, _ id: Int) throws -> String {
		let tag = pdf.tag(of: id)
		if tag == "TH" || tag == "TD" { return "\(tag):\(try pdf.extractedText(of: id))" }
		let children = try pdf.kids(of: id).compactMap { kid -> String? in
			guard case .element(let child) = kid else { return nil }
			return try grid(pdf, child)
		}
		return "\(tag)(\(children.joined(separator: " ")))"
	}

	@Test func hierarchySpansAndScopes() async throws {
		let pdf = try await render("""
		<table><thead><tr><th scope="col" colspan="2">Heading</th></tr></thead>
		<tbody><tr><th scope="row" rowspan="2">Group</th><td>First <b>cell</b></td></tr><tr><td></td></tr></tbody>
		<tfoot><tr><td rowspan="9">Sum</td><td>2</td></tr></tfoot></table>
		""")
		let table = try #require(pdf.elements("Table").first)
		#expect(try grid(pdf, table.0) == "Table(THead(TR(TH:Heading)) TBody(TR(TH:Group TD:First cell) TR(TD:)) TFoot(TR(TD:Sum TD:2)))")
		let headers = pdf.elements("TH").map(\.1)
		#expect(headers[0].contains("/A <</O /Table/ColSpan 2/Scope /Column>>"))
		#expect(headers[1].contains("/A <</O /Table/RowSpan 2/Scope /Row>>"))
		// The last row is the last one a cell can span, whatever it asks for.
		for (_, cell) in pdf.elements("TD") { #expect(!cell.contains("/A ")) }
	}

	@Test func repeatedHeadersAreArtifacts() async throws {
		let pdf = try await render("""
		<table><thead><tr><th>Heading <a href="https://example.com">link</a><input type="checkbox">
		<img src="missing.png" width="9" height="9" alt="Icon"></th></tr></thead><tbody>
		""" + (1 ... 30).map { "<tr><td>Row\($0)</td></tr>" }.joined() + "</tbody></table>")
		#expect(pdf.pages.count > 1)
		// Drawn on every page, read once.
		for stream in pdf.streams { #expect(stream.contains("(Heading) Tj")) }
		#expect(pdf.elements("Table").count == 1)
		#expect(pdf.elements("TR").count == 31)
		#expect(try pdf.elements("TH").map { try pdf.extractedText(of: $0.0) } == ["Heading link\u{2610} "])
		#expect(try pdf.elements("TD").map { try pdf.extractedText(of: $0.0) } == (1 ... 30).map { "Row\($0)" })
		#expect(try pdf.kids(of: try #require(pdf.elements("Figure").first).0).count == 1)
		let link = try pdf.kids(of: try #require(pdf.elements("Link").first).0)
		#expect(link.filter { if case .annotation = $0 { return true } else { return false } }.count == 1)
		#expect(pdf.objects.values.filter { $0.contains("/Subtype /Link/") }.count == pdf.pages.count)
		for stream in pdf.streams.dropFirst() {
			#expect(stream.contains("/Artifact <</Type /Pagination>> BDC"))
			let start = try #require(stream.range(of: "/Artifact <</Type /Pagination>> BDC"))
			#expect(stream[start.upperBound...].contains("(Heading) Tj"))
		}
	}

	@Test func nestedTableStaysInItsCell() async throws {
		let pdf = try await render("""
		<table><tr><td>Before<table><tr><td>Inner</td></tr></table>After</td><td>Next</td></tr></table>
		""")
		let tables = pdf.elements("Table")
		#expect(tables.count == 2)
		let outer = try #require(pdf.elements("TD").first)
		#expect(try pdf.outline(of: outer.0) == ["<P>Before", "<Table>Inner", "<P>After"])
		#expect(try pdf.kids(of: tables[0].0).count == 1)
	}

	/// Roles follow the boxes table layout places, not the elements' names.
	@Test func displayTypesDecide() async throws {
		let pdf = try await render("""
		<div class="t"><div class="r"><div class="c">One</div><div class="c">Two</div></div></div>
		<table><tr><td style="display:block">Alpha</td><td style="display:block">Beta</td></tr></table>
		<table><tr><th style="display:block">Head</th></tr></table>
		""", css: [".t { display: table } .r { display: table-row } .c { display: table-cell }"])
		let tables = try pdf.elements("Table").map { try grid(pdf, $0.0) }
		// Cells that are not displayed as cells share one anonymous cell.
		#expect(tables == ["Table(TR(TD:One TD:Two))", "Table(TR(TD:AlphaBeta))", "Table(TR(TH:Head))"])
	}

	@Test func linkAroundTableAndAcrossCells() async throws {
		let pdf = try await render("""
		<a href="https://example.com" style="display:block"><div style="display:table"><div style="display:table-row">
		<div style="display:table-cell">One</div><div style="display:table-cell">Two</div></div></div></a>
		<div style="display:table"><a href="https://example.com"><div style="display:table-row">
		<div style="display:table-cell">Three</div><div style="display:table-cell">Four</div></div></a></div>
		""")
		let link = try #require(pdf.elements("Link").first)
		#expect(try pdf.outline(of: link.0) == ["<Table>OneTwo"])
		// A link cannot stand between a table and its row, so each cell has its own.
		#expect(pdf.elements("Link").count == 3)
		#expect(try pdf.elements("TD").suffix(2).map { try pdf.outline(of: $0.0) } == [["<Link>Three"], ["<Link>Four"]])
	}

	/// Table layout does not place captions, so their text is not on the page
	/// (tagging does not change that) and no empty element stands in for it.
	@Test func captionIsNotRendered() async throws {
		let pdf = try await render("<table><caption>Results</caption><tr><td>Cell</td></tr></table>")
		#expect(!pdf.streams.joined().contains("Results"))
		#expect(pdf.elements("Caption").isEmpty)
	}

	@Test func identitiesSurviveRelayout() async throws {
		let html = "<h1>Before</h1><section class='narrow'><table><thead><tr><th>Head</th></tr></thead>"
			+ String(repeating: "<tr><td>Some words in a cell</td><td>More</td></tr>", count: 12) + "</table></section><p>After</p>"
		let normal = try await render(html)
		let rerun = try await render(html, css: ["@page narrow { size: 200px 200px; margin: 10px } .narrow { page: narrow }"])
		#expect(try grid(normal, try #require(normal.elements("Table").first).0) == grid(rerun, try #require(rerun.elements("Table").first).0))
	}
}

@Suite struct TaggedNoteTests {
	private func render(_ body: String, baseURL: URL? = nil) async throws -> TaggedPDF {
		var options = RenderOptions(pageWidthPx: 300, pageHeightPx: 220, pageMarginPx: 24, compressStreams: false, imageLoader: nil)
		options.pageFootnotes = true
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: body, baseURL: baseURL, options: options))
		try pdf.validate()
		return pdf
	}

	private func note(_ id: String, _ content: String) -> String {
		"<div class='footnote-definition' id='fn-\(id)'>\(content)</div>"
	}

	private func outlines(_ pdf: TaggedPDF, _ tag: String) throws -> [[String]] {
		try pdf.elements(tag).map { try pdf.outline(of: $0.0) }
	}

	@Test func noteFollowsFirstCallout() async throws {
		let pdf = try await render("<p>before <a href='#fn-1'>1</a> after <a href='#fn-1'>again</a> end</p><p>following</p>" + note("1", "note"))
		let document = try #require(pdf.elements("Document").first)
		#expect(try outlines(pdf, "P").first == ["before ", "<Link>1", "<Note>note", " after ", "<Link>again", " end"])
		#expect(try pdf.outline(of: document.0) == ["<P>before 1note after again end", "<P>following"])
		// It is still painted at the foot, after everything else.
		let stream = try #require(pdf.streams.first)
		let following = try #require(stream.range(of: "(following) Tj"))
		#expect(stream[following.upperBound...].contains("(note) Tj"))
	}

	@Test func splitNoteIsOneElement() async throws {
		let words = (1 ... 200).map { "w\($0)" }.joined(separator: " ")
		let pdf = try await render("<p>Before<a href='#fn-1'>1</a>After</p><p>Following</p>" + note("1", "<p>\(words)</p>"))
		#expect(pdf.pages.count > 2)
		#expect(pdf.elements("Note").count == 1)
		let note = try #require(pdf.elements("Note").first)
		let body = try pdf.kids(of: note.0).first
		guard case .element(let paragraph) = body else { Issue.record("The note holds a paragraph"); return }
		let pages = try pdf.kids(of: paragraph).compactMap { kid -> Int? in
			if case .content(let page, _) = kid { return page } else { return nil }
		}
		#expect(pages == pages.sorted())
		// Every page with text has some of it (pagination leaves the first one blank).
		let written = zip(pdf.pages, pdf.streams).filter { $0.1.contains(" Tj") }.map(\.0.0)
		#expect(written.count > 2 && Set(pages) == Set(written))
		#expect(try pdf.extractedText(of: paragraph) == words)
	}

	@Test func nestedNotesAndCycles() async throws {
		let pdf = try await render("<p>A<a href='#fn-1'>1</a>B<a href='#fn-2'>2</a>C</p>"
			+ note("2", "two<a href='#fn-1'>back</a>") + note("1", "one<a href='#fn-2'>on</a>rest"))
		#expect(try outlines(pdf, "P").first == ["A", "<Link>1", "<Note>oneontwobackrest", "B", "<Link>2", "C"])
		#expect(pdf.elements("Note").count == 2)
	}

	@Test func onlyThisDocumentsLinksCount() async throws {
		let html = "<p>A<a href='https://example.com/#fn-1'>x</a>B<a href='#fn-1'>1</a>C</p>" + note("1", "note")
		let base = URL(fileURLWithPath: "/tmp/book/", isDirectory: true)
		for baseURL in [nil, base] {
			let pdf = try await render(html, baseURL: baseURL)
			#expect(try outlines(pdf, "P").first == ["A", "<Link>x", "B", "<Link>1", "<Note>note", "C"])
		}
	}

	@Test func unreferencedDefinitionStaysInPlace() async throws {
		let pdf = try await render("<p>A</p>" + note("1", "note") + "<p>B</p>")
		#expect(try pdf.outline(of: try #require(pdf.elements("Document").first).0) == ["<P>A", "<Note>note", "<P>B"])
	}

	/// The first callout may be in content that is not painted: a caption, which
	/// table layout leaves out, or transparent text.
	@Test(arguments: [
		"<table><caption>Data<a href='#fn-1'>1</a></caption><tr><td>Cell</td></tr></table>",
		"<table><tr><td>Cell</td></tr></table><p style='color:transparent'>x<a href='#fn-1' style='color:transparent'>1</a></p>"
	])
	func noteFollowsPaintedCallout(_ unpainted: String) async throws {
		let pdf = try await render(unpainted + "<p>Body<a href='#fn-1'>1</a> text</p>" + note("1", "note"))
		#expect(pdf.elements("Caption").isEmpty)
		#expect(pdf.elements("Link").count == 1)
		#expect(try pdf.outline(of: try #require(pdf.elements("Document").first).0) == ["<Table>Cell", "<P>Body1note text"])
		#expect(try outlines(pdf, "P").first == ["Body", "<Link>1", "<Note>note", " text"])
	}

	@Test func listItemDefinitionTakesAListAlong() async throws {
		let pdf = try await render("<p>A<a href='#fn-1'>1</a>B</p><ol><li class='footnote-definition' id='fn-1'>note</li><li>rest</li></ol>")
		#expect(try outlines(pdf, "P").first == ["A", "<Link>1", "<Note>1.note", "B"])
		#expect(try outlines(pdf, "Note") == [["<L>1.note"]])
		#expect(pdf.elements("LI").count == 2)
	}
}

@Suite struct TaggedTextOrderTests {
	private static let latin = 0x20 ... 0x7E
	private static let hebrew = 0x0591 ... 0x05F4
	private static let arabic = [0x0600 ... 0x06FF, 0xFB50 ... 0xFDFF, 0xFE70 ... 0xFEFC]

	/// Render paragraphs in fixed fonts and read them back from the file.
	private func paragraphs(_ html: String, width: Double = 600, css: String = "", scripts: [ClosedRange<Int>]) async throws -> [String] {
		let fonts = FontBook()
		fonts.systemFallbackEnabled = false
		try fonts.register(data: FixtureFont.make(covering: [Self.latin, 0xA0 ... 0xFF]), family: "Fixture Latin")
		try fonts.register(data: FixtureFont.make(covering: scripts), family: "Fixture Script")
		var options = RenderOptions(pageWidthPx: width, pageHeightPx: 400, pageMarginPx: 10, compressStreams: false, imageLoader: nil)
		let css = ["body { font-family: 'Fixture Latin' }", css]
		let data = try await HTMLRenderer.renderPDF(html: html, css: css, fonts: fonts, options: options)
		let pdf = TaggedPDF(data)
		try pdf.validate()
		// Marking is all that tagging adds to the pages.
		options.emitsStructure = false
		let plain = TaggedPDF(try await HTMLRenderer.renderPDF(html: html, css: css, fonts: fonts, options: options))
		#expect(!plain.text.contains("/StructTreeRoot"))
		#expect(!plain.isDeclaredTagged)
		#expect(pdf.streams.map(Self.drawing) == plain.streams)
		return try pdf.elements("P").map { try pdf.extractedText(of: $0.0) }
	}

	private static func drawing(_ stream: String) -> String {
		stream.components(separatedBy: "\n").filter { !$0.hasSuffix("BDC") && $0 != "EMC" }.joined(separator: "\n")
	}

	private func expect(_ found: [String], _ expected: [String]) {
		#expect(found.map { Array($0.unicodeScalars) } == expected.map { Array($0.unicodeScalars) }, "\(found)")
	}

	@Test(arguments: [600.0, 120.0])
	func hebrewAndMixedDirections(_ width: Double) async throws {
		let texts = [
			"שלום עולם English words 123, שוב (סוף).",
			"English שלום עולם and 42 עוד more",
			"בְּרֵאשִׁית בָּרָא"
		]
		let html = "<p dir='rtl'>שלום <b>עולם</b> English words 123, <u>שוב</u> (סוף).</p>"
			+ "<p dir='ltr'>English <i>שלום עולם</i> and 42 עוד more</p><p dir='rtl'>בְּרֵאשִׁית בָּרָא</p>"
		expect(try await paragraphs(html, width: width, scripts: [Self.hebrew]), texts)
	}

	/// Ordinary letters come back, not the presentation forms that are drawn.
	@Test(arguments: [600.0, 70.0])
	func arabic(_ width: Double) async throws {
		let texts = ["السلام عليكم 2024 PDF", "بَيْت سلَام"]
		let html = texts.map { "<p dir='rtl'>\($0)</p>" }.joined()
		expect(try await paragraphs(html, width: width, css: "p { overflow-wrap: break-word }", scripts: Self.arabic), texts)
	}

	@Test func linksKeepTheirPlaceInRightToLeftText() async throws {
		let html = "<p dir='rtl'>אחד <a href='https://example.com'>שתיים שלוש</a> ארבע <input type='checkbox' checked='checked'> חמש</p>"
		expect(try await paragraphs(html, scripts: [Self.hebrew]), ["אחד שתיים שלוש ארבע \u{2611} חמש"])
	}

	@Test func whitespace() async throws {
		let html = """
		<p>one   <b>two</b>
		three<i>four</i></p><p>a<br> b <br>c</p><p style='white-space:pre'>x  y

		 z</p><p><b>one</b> <a href='#x'>two</a> <i>three</i></p><p>no&nbsp;break\u{20}</p>
		"""
		for width in [600.0, 50.0] {
			expect(try await paragraphs(html, width: width, scripts: [Self.hebrew]),
			       ["one two threefour", "a\nb\nc", "x  y\n\n z", "one two three", "no\u{A0}break"])
		}
	}

	@Test func spaceBesideLinkIsNotInIt() async throws {
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: "<p>go <a href='#x'>here now</a> please</p>", options: RenderOptions(compressStreams: false)))
		#expect(try pdf.outline(of: try #require(pdf.elements("P").first).0) == ["go ", "<Link>here now", " please"])
	}

	/// A hyphen that only ends a line is no part of the word; one in the text is.
	@Test func hyphenationAndEmergencyBreaks() async throws {
		let html = "<p>extra&shy;ordi&shy;nary well-known</p><p lang='en' style='hyphens:auto'>representation</p>"
			+ "<p style='overflow-wrap:break-word'>unbreakableword</p>"
		expect(try await paragraphs(html, width: 90, scripts: [Self.hebrew]), ["extraordinary well-known", "representation", "unbreakableword"])
	}

	/// Synthesised small capitals draw other letters than the text has.
	@Test func smallCapitals() async throws {
		expect(try await paragraphs("<p style='font-variant:small-caps'>Straße Name</p>", scripts: [Self.hebrew]), ["Straße Name"])
	}

	/// What the font cannot show is still there to be read.
	@Test func charactersWithoutGlyph() async throws {
		var options = RenderOptions(compressStreams: false)
		options.pageHeightPx = 400
		let fonts = FontBook()
		fonts.systemFallbackEnabled = false
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: "<p>x → 漢字</p>", fonts: fonts, options: options))
		try pdf.validate()
		#expect(try pdf.extractedText(of: try #require(pdf.elements("P").first).0) == "x → 漢字")
	}
}

@Suite struct TaggedDeclarationTests {
	private let options = RenderOptions(pageWidthPx: 300, pageHeightPx: 220, pageMarginPx: 24, compressStreams: false, imageLoader: nil)

	private func boxes(_ html: String) async throws -> BlockBox {
		let builder = try await DomBuilder(html: Data(html.utf8), baseURL: nil)
		let styled = StyledElement.build(domElement: try #require(builder.root), resolver: StyleResolver())
		return try #require(BoxTreeBuilder.build(from: styled) as? BlockBox)
	}

	private func page(_ root: BlockBox, semantics: SemanticTree, in pdf: PDF) -> Painter {
		let fonts = FontBook()
		LayoutEngine(fonts: fonts).layout(root: root, contentWidth: 300, originX: 0, originY: 0)
		let geometry = PageGeometry(pageWidthPx: 300, pageHeightPx: 300, marginPx: 0, columnTop: 0, sliceHeightPx: 300)
		let painter = Painter(geometry: geometry, fonts: fonts, builder: FontResourceBuilder(pdf: pdf), compress: false)
		painter.semanticTree = semantics
		painter.paint(root)
		painter.finishMarking()
		return painter
	}

	@Test func emptyDocumentIsComplete() async throws {
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: "", options: options))
		try pdf.validate()
		#expect(pdf.elements("Document").count == 1)
	}

	@Test func contentNobodyOwnsWithholdsTheDeclaration() async throws {
		let html = "<p>Known</p><p>Lost</p>"
		let root = try await boxes(html)
		// The structure of another tree knows none of this one's boxes.
		let foreign = SemanticTree(box: try await boxes(html), language: nil)
		let painter = page(root, semantics: foreign, in: PDF())
		#expect(!painter.isFullyMarked)
		let stream = String(decoding: painter.stream.data, as: UTF8.self)
		#expect(stream.contains("(Lost) Tj"))
		#expect(!stream.contains("/Artifact"))

		let complete = page(root, semantics: SemanticTree(box: root, language: nil), in: PDF())
		#expect(complete.isFullyMarked)
	}

	@Test func brokenMappingWithholdsTheDeclaration() async throws {
		func write(isCovered: Bool, addingStray: Bool) async throws -> TaggedPDF {
			let root = try await boxes("<p>One</p><p>Two</p>")
			let pdf = PDF()
			let semantics = SemanticTree(box: root, language: nil)
			var sequences = page(root, semantics: semantics, in: pdf).markedOwners
			if addingStray {
				sequences.insert(.init(node: .init("P", language: nil), place: .init(position: 1)), at: 0)
			}
			let object = PDFDictionary([("Type", "/Page"), ("Parent", pdf.pages.reference)])
			pdf.addPage(object)
			semantics.materialize(in: pdf, pages: [(object, sequences)], isCovered: isCovered)
			return TaggedPDF(pdf.write())
		}
		#expect(try await write(isCovered: true, addingStray: false).isDeclaredTagged)
		for (isCovered, addingStray) in [(false, false), (true, true)] {
			let pdf = try await write(isCovered: isCovered, addingStray: addingStray)
			#expect(!pdf.text.contains("/MarkInfo"))
			// What is known of the structure is still written, and still maps.
			let paragraphs = pdf.elements("P")
			#expect(paragraphs.count == 2)
			#expect(paragraphs[0].1.contains("/MCID \(addingStray ? 1 : 0)>>"))
		}
	}

	@Test func auditReadsNestedScopes() {
		func check(_ count: Int, _ build: (PDFStream) -> Void) -> Bool {
			let stream = PDFStream()
			build(stream)
			return MarkedContentAudit.isComplete(stream.stream, sequenceCount: count)
		}
		let span = PDFDictionary([("ActualText", PDFString("/MCID 0 BDC"))])
		#expect(check(0) { _ in })
		#expect(check(1) {
			$0.beginMarkedContent("P", mcid: 0)
			$0.beginMarkedContent("Span", properties: span)
			$0.showTextString("Text EMC")
			$0.endMarkedContent()
			$0.showTextString("More")
			$0.endMarkedContent()
			$0.beginMarkedContent("Artifact", properties: PDFDictionary([("Type", PDFName("Layout"))]))
			$0.fill()
			$0.endMarkedContent()
		})
		#expect(!check(0) { $0.stroke() })
		// Replacement text says how to read something, not what it belongs to.
		#expect(!check(0) { $0.beginMarkedContent("Span", properties: span); $0.showTextString("x"); $0.endMarkedContent() })
		#expect(!check(1) { $0.beginMarkedContent("P", mcid: 0) })
		#expect(!check(0) { $0.endMarkedContent() })
		#expect(!check(1) { $0.beginMarkedContent("P", mcid: 1); $0.endMarkedContent() })
		#expect(!check(2) { $0.beginMarkedContent("P", mcid: 0); $0.endMarkedContent() })
		#expect(!check(2) {
			$0.beginMarkedContent("P", mcid: 0); $0.beginMarkedContent("P", mcid: 1); $0.endMarkedContent(); $0.endMarkedContent()
		})
	}
}
