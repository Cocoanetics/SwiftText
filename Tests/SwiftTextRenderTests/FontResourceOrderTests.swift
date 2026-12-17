import Foundation
import Testing
@testable import SwiftTextRender
import SwiftTextPDFWriter

@Suite("PDF font resource order")
struct FontResourceOrderTests {
	@Test("standard font resources and objects follow sorted font keys")
	func standardFonts() throws {
		try checkOrder([
			.standard(.helvetica(bold: false, italic: false)),
			.standard(.helvetica(bold: true, italic: false)),
			.standard(.helvetica(bold: false, italic: true)),
			.standard(.helvetica(bold: true, italic: true))
		])
	}

	@Test("embedded font resources and objects follow sorted font keys")
	func embeddedFonts() throws {
		let faces = try FontBook().registerCollection(data: FontCollectionTests.makeCollection(), family: "Test Serif")
		try checkOrder(faces.map { .embedded($0) })
	}

	private func checkOrder(_ fonts: [Font]) throws {
		let pdf = PDF()
		let builder = FontResourceBuilder(pdf: pdf)
		var names: [String: String] = [:]
		for font in fonts {
			names[font.key] = builder.resourceName(for: font)
			builder.recordGlyph(1, scalar: "A", fontKey: font.key)
		}
		builder.finalize()
		let fontDictionaries = pdf.objects.compactMap { ($0 as? PDFDictionary)?["Font"] as? PDFDictionary }
		let resources = try #require(fontDictionaries.first)
		let expected = fonts.sorted { $0.key < $1.key }.map { names[$0.key]! }
		#expect(resources.keys == expected)
		let references = expected.compactMap { resources[$0] as? Data }
		let numbers = references.compactMap { Int(String(decoding: $0, as: UTF8.self).split(separator: " ").first ?? "") }
		#expect(numbers.count == fonts.count)
		#expect(numbers == numbers.sorted())
	}

	@Test("fresh renderers emit identical font subsets and object bytes")
	func repeatedEmbeddedRender() async throws {
		func render() async throws -> Data {
			let fonts = FontBook()
			try fonts.registerCollection(data: FontCollectionTests.makeCollection(), family: "Test Serif")
			var options = RenderOptions()
			options.metadataDate = Date(timeIntervalSince1970: 1_700_000_000)
			return try await HTMLRenderer.renderPDF(html: "<p style=\"font-family: 'Test Serif'\">AB <b>AB</b> <i>BA</i></p>", fonts: fonts, options: options)
		}
		let first = try await render()
		#expect(try await first == render())
		let text = String(decoding: first, as: UTF8.self)
		#expect(text.contains("/CreationDate (D:20231114221320Z)"))
		#expect(text.contains("/ModDate (D:20231114221320Z)"))
	}
}
