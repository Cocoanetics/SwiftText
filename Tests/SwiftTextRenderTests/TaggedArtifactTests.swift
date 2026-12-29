import Foundation
import Testing
@testable import SwiftTextRender

@Suite struct TaggedArtifactTests {
	@Test func markingPreservesPainting() async throws {
		let html = """
		<h1 id="title">Title</h1><p style="background:yellow;border:1px solid red"><u>Several words wrap
		onto lines and interrupt the paragraph with decorations.</u><s>Deleted words</s>
		<span style="display:inline-block;background:blue">Atomic <b>text</b></span>
		<img src="missing.png" width="20" height="20"><input type="checkbox" checked></p><hr>
		<ol><li><p>First item</p><ul><li>Nested item</li></ul>Loose text</li></ol>
		<p>Reference<a href="#fn-1">1</a></p><div class="footnote-definition" id="fn-1"><u>Note words</u></div>
		<table style="border:1px solid"><thead><tr><th>Header</th></tr></thead><tbody>
		""" + String(repeating: "<tr><td>Table words</td></tr>", count: 15) + "</tbody></table>"
		let css = ["@page { @top-center { content: 'Head'; } @bottom-center { content: counter(page); } }"]
		var options = RenderOptions(pageWidthPx: 300, pageHeightPx: 260, pageMarginPx: 32, compressStreams: false, imageLoader: nil)
		options.pageFootnotes = true
		let tagged = try await HTMLRenderer.renderPDFWithAnchors(html: html, css: css, options: options)
		options.emitsStructure = false
		let baseline = try await HTMLRenderer.renderPDFWithAnchors(html: html, css: css, options: options)
		let pdf = TaggedPDF(tagged.data)
		let plain = TaggedPDF(baseline.data)
		try pdf.validate()
		#expect(pdf.pages.count == plain.pages.count)
		#expect(tagged.anchorPages == baseline.anchorPages)
		let drawing = pdf.streams.map { stream in
			stream.components(separatedBy: "\n").filter { !$0.hasSuffix("BDC") && $0 != "EMC" }.joined(separator: "\n")
		}
		#expect(drawing == plain.streams)
		#expect(!plain.text.contains("BDC"))
		#expect(pdf.text.contains("/Artifact <</Type /Background>> BDC"))
		#expect(pdf.text.contains("/Artifact <</Type /Layout>> BDC"))
		#expect(pdf.text.contains("/Type /Pagination/Subtype /Header/Attached [/Top]"))
		#expect(pdf.text.contains("/Type /Pagination/Subtype /Footer/Attached [/Bottom]"))
		// Line decorations interrupt this one paragraph repeatedly on one page.
		#expect(pdf.elements("P").contains { TaggedPDF.matches("/MCID", in: $0.1).count > 1 })
	}

	@Test func deferredContentDoesNotInheritTag() async throws {
		let html = """
		<p>Before <img src="missing.png" width="20" height="20"><input type="checkbox">
		<span style="display:inline-block">Atomic<table><tr><td>DeferredTable</td></tr></table>AfterTable</span> End</p>
		<table><tr><td style="background:yellow;border:1px solid">TableOnly</td></tr></table>
		<p>Ref<a href="#fn-1">1</a></p><div class="footnote-definition" id="fn-1">LiftedNote</div>
		"""
		var options = RenderOptions(compressStreams: false, imageLoader: nil)
		options.pageFootnotes = true
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: html, options: options))
		try pdf.validate()
		var tagged = false
		var found = 0
		for line in pdf.streams.joined(separator: "\n").components(separatedBy: "\n") {
			if line.hasSuffix("BDC") { tagged = line.contains("/MCID") }
			if line == "EMC" { tagged = false }
			if ["DeferredTable", "TableOnly", "LiftedNote"].contains(where: { line.contains($0) }) {
				#expect(!tagged)
				found += 1
			}
		}
		#expect(found == 3)
	}
}

extension TaggedArtifactTests {
	@Test(arguments: [
		("<p style='background:yellow'>Background</p>", "Background"),
		("<p style='border:1px solid'>Border</p>", "Layout"),
		("<hr>", "Layout"),
		("<p><u>Underline</u></p>", "Layout"),
		("<p><s>Strike</s></p>", "Layout"),
		("<table><tr><td style='border:1px solid'>Cell</td></tr></table>", "Layout")
	])
	func decorativeScopes(_ fixture: (String, String)) async throws {
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: fixture.0, options: RenderOptions(compressStreams: false)))
		#expect(pdf.streams.joined().contains("/Artifact <</Type /\(fixture.1)>> BDC"))
	}
}
