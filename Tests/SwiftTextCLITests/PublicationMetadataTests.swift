import Foundation
import Testing
@testable import SwiftTextCLI

#if canImport(PDFKit)
import PDFKit
#endif

@Suite("render publication metadata")
struct PublicationMetadataTests {

	@Test("render accepts the publication flags")
	func parsesFlags() throws {
		let command = try Render.parse([
			"--identifier", "urn:uuid:2b9c1d84-7a3e-4f65-b0d1-6c8e4a7f9e12",
			"--isbn", "978-3-16-148410-0",
			"--publisher", "ELRIXEN Books",
			"--rights", "Copyright 2026",
			"--description", "A sample",
			"--series", "Legal English",
			"--series-index", "1",
			"--access-mode", "textual",
			"--access-mode-sufficient", "textual",
			"--accessibility-feature", "tableOfContents",
			"--accessibility-feature", "structuralNavigation",
			"--accessibility-hazard", "none",
			"--accessibility-summary", "Text only.",
			"--conforms-to", "EPUB Accessibility 1.1 - WCAG 2.1 Level AA",
			"--certified-by", "ELRIXEN Books",
			"--language", "en-GB"
		])
		#expect(command.identifier == "urn:uuid:2b9c1d84-7a3e-4f65-b0d1-6c8e4a7f9e12")
		#expect(command.isbn == "978-3-16-148410-0")
		#expect(command.publisher == "ELRIXEN Books")
		#expect(command.rights == "Copyright 2026")
		#expect(command.publicationDescription == "A sample")
		#expect(command.series == "Legal English")
		#expect(command.seriesIndex == "1")
		#expect(command.accessMode == ["textual"])
		#expect(command.accessModeSufficient == ["textual"])
		#expect(command.accessibilityFeature == ["tableOfContents", "structuralNavigation"])
		#expect(command.accessibilityHazard == ["none"])
		#expect(command.accessibilitySummary == "Text only.")
		#expect(command.conformsTo == "EPUB Accessibility 1.1 - WCAG 2.1 Level AA")
		#expect(command.certifiedBy == "ELRIXEN Books")
		#expect(command.language == "en-GB")
	}

	@Test("the swift engine writes --language into the catalog and keeps the title")
	func swiftPDFLanguage() async throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swifttext-lang-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("t.md")
		try "# Chapter\n\nText.\n".write(to: input, atomically: true, encoding: .utf8)
		let output = directory.appendingPathComponent("t.pdf")
		let command = try Render.parse([
			input.path, "-o", output.path, "--engine", "swift", "--language", "en-GB",
			"--title", "Sample", "--author", "A. Writer"
		])
		try await command.run()
		let text = String(decoding: try Data(contentsOf: output), as: UTF8.self)
		#expect(text.contains("/Lang (en-GB)"))
		#expect(text.contains("/Title (Sample)"))
		#expect(text.contains("/Author (A. Writer)"))
	}

	#if os(macOS) || os(Linux) || os(Windows)
	@Test("EPUB flags reach the package", .enabled(if: unzipAvailable))
	func epubFlagsReachThePackage() async throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swifttext-epub-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("t.md")
		try "# Chapter One\n\nText.\n".write(to: input, atomically: true, encoding: .utf8)
		let output = directory.appendingPathComponent("t.epub")
		let identifier = "urn:uuid:2b9c1d84-7a3e-4f65-b0d1-6c8e4a7f9e12"
		let command = try Render.parse([
			input.path, "-o", output.path, "--title", "Sample", "--author", "A. Writer", "--language", "en-GB",
			"--identifier", identifier, "--isbn", "978-3-16-148410-0", "--publisher", "ELRIXEN Books",
			"--series", "Legal English for Lawyers", "--series-index", "1",
			"--access-mode", "textual", "--certified-by", "ELRIXEN Books"
		])
		try await command.run()
		let opf = try unzipped(output, "OEBPS/content.opf")
		#expect(opf.contains("<dc:identifier id=\"pub-id\">\(identifier)</dc:identifier>"))
		#expect(opf.contains("scheme=\"onix:codelist5\">01</meta>"))
		#expect(opf.contains("<dc:identifier id=\"isbn\">978-3-16-148410-0</dc:identifier>"))
		#expect(opf.contains("<dc:publisher>ELRIXEN Books</dc:publisher>"))
		#expect(opf.contains("belongs-to-collection"))
		#expect(opf.contains("group-position\">1</meta>"))
		#expect(opf.contains("prefix=\"a11y: http://www.idpf.org/epub/vocab/package/a11y/#\""))
		let page = try unzipped(output, "OEBPS/text/titlepage.xhtml")
		#expect(page.contains("<p class=\"series\">Legal English for Lawyers</p>"))
		let ncx = try unzipped(output, "OEBPS/toc.ncx")
		#expect(ncx.contains("content=\"\(identifier)\""))
		#expect(opf.contains("<itemref idref=\"nav\"/>"))
	}

	@Test("--no-toc-page keeps the EPUB contents page out of the reading order", .enabled(if: unzipAvailable))
	func epubNoTocPage() async throws {
		#expect(try Render.parse([]).tocPage)
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swifttext-epub-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("t.md")
		try "# One\n\nText.\n\n# Two\n\nText.\n".write(to: input, atomically: true, encoding: .utf8)
		let output = directory.appendingPathComponent("t.epub")
		try await Render.parse([input.path, "-o", output.path, "--title", "Sample", "--no-toc-page"]).run()
		let opf = try unzipped(output, "OEBPS/content.opf")
		#expect(opf.contains("properties=\"nav\""))
		#expect(!opf.contains("<itemref idref=\"nav\""))
	}

	@Test("--toc-title names the EPUB contents page", .enabled(if: unzipAvailable))
	func epubTocTitle() async throws {
		#expect(try Render.parse([]).tocTitle == nil)
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("swifttext-epub-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("t.md")
		try "# One\n\nText.\n\n# Two\n\nText.\n".write(to: input, atomically: true, encoding: .utf8)
		let output = directory.appendingPathComponent("t.epub")
		try await Render.parse([input.path, "-o", output.path, "--title", "Sample", "--language", "de", "--toc-title", "Contents"]).run()
		let nav = try unzipped(output, "OEBPS/nav.xhtml")
		#expect(nav.contains("<title>Contents</title>"))
		#expect(nav.contains("<h1>Contents</h1>"))
		#expect(nav.contains("epub:type=\"toc\">Contents</a>"))
		#expect(!nav.contains("Inhalt"))
	}
	#endif
}

@Suite("PDF catalog language")
struct PDFCatalogLanguageTests {

	@Test("an incremental update sets /Lang, keeps the info dictionary, and a second pass is identical")
	func updatesCatalog() {
		let original = classicPDF(catalog: "<< /Type /Catalog /Pages 2 0 R /ViewerPreferences << /DisplayDocTitle true >> >>")
		let once = PDFCatalogLanguage.settingLanguage("en-GB", in: original)
		let text = String(decoding: once, as: UTF8.self)
		#expect(once != original)
		#expect(text.contains("/Lang (en-GB)"))
		#expect(text.contains("/ViewerPreferences"))
		#expect(text.contains("/DisplayDocTitle"))
		#expect(text.contains("/Title (Sample)"))
		#expect(text.contains("/Author (A. Writer)"))
		#expect(text.contains("/Info 3 0 R"))
		#expect(text.contains("/ID"))
		#expect(text.components(separatedBy: "/Lang").count == 2)
		#expect(PDFCatalogLanguage.settingLanguage("en-GB", in: once) == once)

		let changed = PDFCatalogLanguage.settingLanguage("de", in: once)
		let revised = String(decoding: changed, as: UTF8.self)
		#expect(changed.count > once.count)
		#expect(revised.contains("/Lang (de)"))
		#expect(revised.contains("/Title (Sample)"))
	}

	@Test("an existing /Lang is replaced, and a file without a catalog is left alone")
	func replacesOrLeaves() {
		let original = classicPDF(catalog: "<< /Type /Catalog /Lang (en) /Pages 2 0 R >>")
		let updated = PDFCatalogLanguage.settingLanguage("fr", in: original)
		let text = String(decoding: updated, as: UTF8.self)
		// The previous catalog stays in the file. The new root is the one that counts.
		let newCatalog = text.components(separatedBy: "4 0 obj\n").last ?? ""
		#expect(newCatalog.hasPrefix("<< /Type /Catalog /Lang (fr) /Pages 2 0 R >>"))
		#expect(text.contains("/Root 4 0 R"))
		#expect(text.contains("/Pages 2 0 R"))

		let garbage = Data("not a pdf".utf8)
		#expect(PDFCatalogLanguage.settingLanguage("en", in: garbage) == garbage)
		#expect(PDFCatalogLanguage.settingLanguage("  ", in: original) == original)
	}

	#if canImport(PDFKit)
	@Test("PDFKit's rewritten file keeps its title when /Lang is appended")
	func pdfKitRoundTrip() throws {
		let document = PDFDocument()
		document.insert(PDFPage(), at: 0)
		document.documentAttributes = [
			PDFDocumentAttribute.titleAttribute: "Kept",
			PDFDocumentAttribute.authorAttribute: "A. Writer"
		]
		let raw = try #require(document.dataRepresentation())
		let updated = PDFCatalogLanguage.settingLanguage("en-GB", in: raw)
		let text = String(decoding: updated, as: UTF8.self)
		#expect(text.contains("/Lang (en-GB)"))
		let opened = try #require(PDFDocument(data: updated))
		#expect(opened.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Kept")
		#expect(opened.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "A. Writer")
		#expect(PDFCatalogLanguage.settingLanguage("en-GB", in: updated) == updated)
	}
	#endif
}

#if os(macOS) || os(Linux) || os(Windows)
private let unzipAvailable = FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip")

private func unzipped(_ archive: URL, _ name: String) throws -> String {
	let process = Process()
	process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
	process.arguments = ["-p", archive.path, name]
	let pipe = Pipe()
	process.standardOutput = pipe
	process.standardError = Pipe()
	try process.run()
	process.waitUntilExit()
	let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
	try #require(process.terminationStatus == 0)
	return text
}
#endif

/// A one-page-less classic-xref PDF. `catalog` is object 1's dictionary, including `<< >>`.
private func classicPDF(catalog: String) -> Data {
	func object(_ number: Int, _ body: String) -> Data {
		Data("\(number) 0 obj\n\(body)\nendobj\n".utf8)
	}
	let objects = [
		object(1, catalog),
		object(2, "<< /Type /Pages /Count 0 /Kids [] >>"),
		object(3, "<< /Title (Sample) /Author (A. Writer) >>")
	]
	var body = Data("%PDF-1.4\n".utf8)
	var offsets: [Int] = []
	for object in objects {
		offsets.append(body.count)
		body.append(object)
	}
	let xrefAt = body.count
	var xref = "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
	for offset in offsets {
		xref += String(format: "%010d 00000 n \n", offset)
	}
	xref += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 3 0 R /ID [<0A> <0B>] >>\n"
	xref += "startxref\n\(xrefAt)\n%%EOF\n"
	body.append(Data(xref.utf8))
	return body
}
