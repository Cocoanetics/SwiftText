import Foundation
import Testing
@testable import SwiftTextRender

@Suite struct TaggedInlineStructureTests {
	private func render(_ html: String) async throws -> TaggedPDF {
		TaggedPDF(try await HTMLRenderer.renderPDF(html: html, options: RenderOptions(compressStreams: false, imageLoader: nil), warningHandler: { _ in }))
	}

	@Test func atomicHeadingAndColumn() async throws {
		let pdf = try await render("<h1 style='display:inline-block'>Title</h1><div style='display:inline-block;width:50%'><h2>Heading</h2><p>Text</p><ul><li>Item</li></ul></div>")
		try pdf.validate()
		for role in ["H1", "H2", "P", "L", "LI", "Lbl", "LBody"] { #expect(pdf.elements(role).count == 1) }
	}

	@Test(arguments: ["inline", "inline-block"])
	func inlineListItems(_ display: String) async throws {
		let pdf = try await render("<ul><li style='display:\(display)'>One <b>bold</b></li> <li style='display:\(display)'>Two</li></ul>")
		try pdf.validate()
		#expect(pdf.elements("L").count == 1)
		#expect(pdf.elements("LI").count == 2)
		#expect(pdf.elements("LBody").count == 2)
		let list = try #require(pdf.elements("L").first)
		#expect(!list.1.contains("/MCID"))
		for (_, item) in pdf.elements("LI") { #expect(pdf.children(of: item).count == 1) }
	}

	@Test(arguments: ["menu", "dir"])
	func legacyLists(_ tag: String) async throws {
		let pdf = try await render("<\(tag)><li><p>One</p></li><li>Two</li></\(tag)>")
		try pdf.validate()
		for role in ["L", "LI", "Lbl", "LBody"] { #expect(pdf.elements(role).count == (role == "L" ? 1 : 2)) }
	}

	@Test func anonymousParagraphAndHeadingFragments() async throws {
		let pdf = try await render("<p>Before<img style='display:block' src='missing.png'>After</p><h1>Title<img style='display:block' src='missing.png'></h1>")
		try pdf.validate()
		#expect(pdf.elements("P").count == 1)
		#expect(pdf.elements("H1").count == 1)
		let paragraph = try #require(pdf.elements("P").first)
		#expect(TaggedPDF.matches("/MCID", in: paragraph.1).count == 2)
	}

	@Test func mixedContentKeepsLogicalOrderAndPainting() async throws {
		let html = "<div>Before<h2 style='display:inline-block'>Heading</h2>After</div>"
		var options = RenderOptions(pageWidthPx: 240, pageHeightPx: 180, compressStreams: false)
		let marked = try await HTMLRenderer.renderPDFWithAnchors(html: html, options: options)
		options.emitsStructure = false
		let baseline = try await HTMLRenderer.renderPDFWithAnchors(html: html, options: options)
		let pdf = TaggedPDF(marked.data)
		try pdf.validate()
		let paragraph = try #require(pdf.elements("P").first)
		let heading = try #require(pdf.elements("H2").first)
		let kids = try #require(TaggedPDF.matches(#"/K \[(.*)\]"#, in: paragraph.1).first)
		let expected = #"^<</Type /MCR/.*>> "# + "\(heading.0) 0 R " + #"<</Type /MCR/.*>>$"#
		#expect(!TaggedPDF.matches(expected, in: kids[1]).isEmpty)
		let stripped = pdf.streams.map { $0.components(separatedBy: "\n").filter { !$0.hasSuffix("BDC") && $0 != "EMC" }.joined(separator: "\n") }
		#expect(stripped == TaggedPDF(baseline.data).streams)
		#expect(marked.pageCount == baseline.pageCount)
		#expect(marked.anchorPages == baseline.anchorPages)
	}

}
