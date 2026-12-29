import Foundation
import Testing
@testable import SwiftTextRender

@Suite struct TaggedFigureLinkTests {
	private func render(_ html: String) async throws -> TaggedPDF {
		TaggedPDF(try await HTMLRenderer.renderPDF(html: html,
			options: RenderOptions(pageWidthPx: 240, pageHeightPx: 180, pageMarginPx: 16,
			                       compressStreams: false, imageLoader: nil), warningHandler: { _ in }))
	}

	@Test func inlineAndBlockFigures() async throws {
		let pdf = try await render("""
		<p>Before <img src='missing.png' width='20' height='20' alt='A &amp; B'> after.</p>
		<img style='display:block' src='missing.png' width='20' height='20' alt='Block'>
		<img src='missing.png' width='20' height='20' alt=''>
		<img src='missing.png' width='20' height='20'>
		""")
		try pdf.validate()
		let figures = pdf.elements("Figure")
		#expect(figures.count == 4)
		#expect(figures[0].1.contains("/Alt (A & B)"))
		#expect(figures[1].1.contains("/Alt (Block)"))
		#expect(figures[2].1.contains("/Alt ()"))
		#expect(!figures[3].1.contains("/Alt"))
		for (_, figure) in figures { #expect(figure.contains("/Type /MCR/")) }
	}

	@Test func logicalLinksAcrossPagesAndSameURL() async throws {
		let pdf = try await render("<p><a href='https://example.com'>" + String(repeating: "One <b>bold</b> link continues. ", count: 60)
			+ "</a> <a href='https://example.com'>Separate</a></p>")
		try pdf.validate()
		#expect(pdf.pages.count > 1)
		#expect(pdf.elements("Link").count == 2)
		try validateAnnotations(pdf)
	}

	@Test func linkedImagesAndSplitLink() async throws {
		let pdf = try await render("""
		<p><a href='#end'>Before<img style='display:block' src='missing.png' width='20' height='20' alt='Block'>
		After<img src='missing.png' width='20' height='20' alt='Inline'></a></p><p id='end'>End</p>
		""")
		try pdf.validate()
		#expect(pdf.elements("Link").count == 1)
		#expect(pdf.elements("Figure").count == 2)
		try validateAnnotations(pdf)
		#expect(pdf.objects.values.contains { $0.contains("/S /GoTo") })
	}

	@Test func nestedInlineLanguages() async throws {
		let pdf = try await render("""
		<p lang='en'>English <span lang='de'>Deutsch <b>weiter</b> <span lang=''>unknown</span>
		<span lang='en'>English again</span></span> English <a href='https://example.com' lang='fr'>bonjour</a></p>
		""")
		try pdf.validate()
		let spans = pdf.elements("Span")
		#expect(spans.count == 3)
		#expect(spans.contains { $0.1.contains("/Lang (de)") })
		#expect(spans.contains { $0.1.contains("/Lang ()") })
		#expect(spans.contains { $0.1.contains("/Lang (en)") })
		let link = try #require(pdf.elements("Link").first)
		#expect(link.1.contains("/Lang (fr)"))
		try validateAnnotations(pdf)
	}

	@Test(arguments: [nil, "", "fr"] as [String?])
	func splitLinkPreservesAnchorLanguage(_ language: String?) async throws {
		let attribute = language.map { " lang='\($0)'" } ?? ""
		let pdf = try await render("""
		<a href='https://example.com'\(attribute)><div lang='de'>Deutsch</div><div>English</div></a>
		""")
		try pdf.validate()
		#expect(pdf.elements("Link").count == 1)
		let link = try #require(pdf.elements("Link").first)
		if let language {
			#expect(link.1.contains("/Lang (\(language))"))
		} else {
			#expect(!link.1.contains("/Lang"))
		}
		let paragraphs = pdf.children(of: link.1).compactMap { pdf.objects[$0] }.filter { $0.contains("/S /P/") }
		#expect(paragraphs.count == 2)
		let german = try #require(paragraphs.first)
		let english = try #require(paragraphs.last)
		#expect(german.contains("/Lang (de)"))
		#expect(!english.contains("/Lang"))
		try validateAnnotations(pdf)
	}

	@Test func taggingPreservesPaintedContent() async throws {
		let html = """
		<p>Before <a href='https://example.com' lang='de'>Ein <b>Link</b>
		<svg width='20' height='20' alt='Square'><rect width='20' height='20' fill='red'/></svg></a> after.</p>
		"""
		var options = RenderOptions(pageWidthPx: 240, pageHeightPx: 180, compressStreams: false)
		let marked = try await HTMLRenderer.renderPDFWithAnchors(html: html, options: options)
		options.emitsStructure = false
		let baseline = try await HTMLRenderer.renderPDFWithAnchors(html: html, options: options)
		let pdf = TaggedPDF(marked.data)
		try pdf.validate()
		try validateAnnotations(pdf)
		#expect(pdf.elements("Figure").count == 1)
		let stripped = pdf.streams.map {
			$0.components(separatedBy: "\n").filter { !$0.hasSuffix("BDC") && $0 != "EMC" }.joined(separator: "\n")
		}
		#expect(stripped == TaggedPDF(baseline.data).streams)
		#expect(marked.pageCount == baseline.pageCount)
		#expect(marked.anchorPages == baseline.anchorPages)
	}

	private func validateAnnotations(_ pdf: TaggedPDF) throws {
		let catalog = try #require(pdf.objects.values.first { $0.contains("/Type /Catalog") })
		let rootID = try pdf.reference("StructTreeRoot", in: catalog)
		let root = try #require(pdf.objects[rootID])
		let parentID = try pdf.reference("ParentTree", in: root)
		let parents = try #require(pdf.objects[parentID])
		let annotations = pdf.objects.filter { $0.value.contains("/Subtype /Link/") }
		#expect(!annotations.isEmpty)
		for (id, annotation) in annotations {
			let key = try #require(TaggedPDF.matches(#"/StructParent (\d+)"#, in: annotation).first)
			let entry = try #require(TaggedPDF.matches(" " + key[1] + #" (\d+) 0 R"#, in: parents).first)
			let ownerID = try #require(Int(entry[1]))
			let owner = try #require(pdf.objects[ownerID])
			#expect(owner.contains("/S /Link/"))
			#expect(owner.contains("/Obj \(id) 0 R"))
			let objr = try #require(TaggedPDF.matches(#"<</Type /OBJR/Pg (\d+) 0 R/Obj "# + "\(id) 0 R>>", in: owner).first)
			let pageID = try #require(Int(objr[1]))
			let page = try #require(pdf.objects[pageID])
			#expect(page.contains("\(id) 0 R"))
		}
	}
}
