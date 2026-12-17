import ArgumentParser
import Foundation
import Testing
@testable import SwiftTextCLI
#if os(macOS)
import PDFKit
#endif

@Suite("PDF reproducibility policy")
struct PDFReproducibilityTests {
	@Test("ordinary renders preserve metadata and the flag uses the Unix epoch")
	func defaults() throws {
		#expect(try PDFReproducibility.date(deterministic: false, environment: [:]) == nil)
		#expect(try PDFReproducibility.date(deterministic: true, environment: [:]) == Date(timeIntervalSince1970: 0))
	}

	@Test("SOURCE_DATE_EPOCH takes precedence with or without the flag", arguments: [false, true])
	func sourceDateEpoch(flag: Bool) throws {
		#expect(try PDFReproducibility.date(deterministic: flag, environment: ["SOURCE_DATE_EPOCH": "1700000000"])
		        == Date(timeIntervalSince1970: 1_700_000_000))
	}

	@Test("invalid build epochs fail explicitly", arguments: ["", "-1", "1.5", "tomorrow", "253402300800", "9999999999999999999999"])
	func invalidEpoch(epoch: String) {
		#expect(throws: ValidationError.self) {
			try PDFReproducibility.date(deterministic: false, environment: ["SOURCE_DATE_EPOCH": epoch])
		}
	}
}

#if os(macOS)
@Suite("render deterministic PDFs", .serialized)
@MainActor
struct RenderDeterminismTests {
	@Test("identical Markdown produces identical bytes", .timeLimit(.minutes(3)), arguments: ["swift", "webkit"])
	func repeatedRender(engine: String) async throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("sample.md")
		let output = directory.appendingPathComponent("sample.pdf")
		try "# Sample Document\n\n> [!EXAMPLE]\n> First paragraph with **bold** and *italic* text.\n\n`Code`."
			.write(to: input, atomically: true, encoding: .utf8)
		let command = try Render.parse([input.path, "-o", output.path, "--engine", engine, "--paper", "a4",
		                                "--title", "Sample Document", "--author", "Author", "--language", "en-GB", "--smart", "--deterministic"])
		try await command.run()
		let first = try Data(contentsOf: output)
		// Cross a whole second so unnormalized Quartz dates cannot pass by chance.
		try await Task.sleep(for: .milliseconds(1100))
		try await command.run()
		let second = try Data(contentsOf: output)
		#expect(first == second)
		let document = try #require(PDFDocument(data: second))
		#expect(document.pageCount > 0)
		#expect(document.string?.contains("First paragraph") == true)
		#expect(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Sample Document")
		#expect(document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "Author")
		let expectedDate = try PDFReproducibility.date(deterministic: true)
		#expect(document.documentAttributes?[PDFDocumentAttribute.creationDateAttribute] as? Date == expectedDate)
	}

	@Test("normalization pins dates and hashes content, preserving streams and xrefs")
	func normalization() throws {
		let first = fixture(date: "D:20260101010101Z", identifier: String(repeating: "a", count: 32))
		let second = fixture(date: "D:20261217121212Z", identifier: String(repeating: "b", count: 32))
		let date = Date(timeIntervalSince1970: 1_700_000_000)
		let normalized = try PDFCatalogLanguage.normalizingMetadata(in: first, date: date)
		#expect(try normalized == PDFCatalogLanguage.normalizingMetadata(in: second, date: date))
		#expect(normalized.count == first.count)
		let text = String(decoding: normalized, as: UTF8.self)
		#expect(text.contains("/CreationDate (D:20231114221320Z)"))
		#expect(text.contains("/ModDate (D:20231114221320Z)"))
		#expect(text.contains("/Title (Literal /CreationDate \\(unchanged\\))"))
		#expect(text.contains("stream\n/ID [<aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa><aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa>]\nendstream"))
		#expect(try normalized == PDFCatalogLanguage.normalizingMetadata(in: normalized, date: date))
		let changed = fixture(date: "D:20260101010101Z", identifier: String(repeating: "a", count: 32), title: "Changed")
		#expect(try normalized != PDFCatalogLanguage.normalizingMetadata(in: changed, date: date))
	}

	private func fixture(date: String, identifier: String, title: String = "Literal /CreationDate \\(unchanged\\)") -> Data {
		let stream = "/ID [<aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa><aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa>]"
		var pdf = "%PDF-1.7\n"
		var offsets: [Int] = []
		for body in ["<< /Type /Catalog >>", "<< /Title (\(title)) /CreationDate (\(date)) /ModDate (\(date)) >>",
		             "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream"] {
			offsets.append(pdf.utf8.count)
			pdf += "\(offsets.count) 0 obj\n\(body)\nendobj\n"
		}
		let xref = pdf.utf8.count
		pdf += "xref\n0 4\n0000000000 65535 f \n"
		for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
		pdf += "\ntrailer\n<< /Size 4 /Root 1 0 R /Info 2 0 R /ID [<\(identifier)><\(identifier)>] >>\nstartxref\n\(xref)\n%%EOF\n"
		return Data(pdf.utf8)
	}
}
#endif
