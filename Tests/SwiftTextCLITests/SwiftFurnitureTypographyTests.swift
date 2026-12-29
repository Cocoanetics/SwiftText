#if os(macOS)
import AppKit
import Foundation
import PDFKit
import Testing
@testable import SwiftTextCLI

@Suite("Swift furniture typography", .serialized)
@MainActor
struct SwiftFurnitureTypography {
	private func render(style: String, mirrored: Bool, numberFromChapter: Bool, extraCSS: String = "") async throws -> PDFDocument {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("book.md"), output = directory.appendingPathComponent("book.pdf")
		let stylesheet = directory.appendingPathComponent("book.css")
		let markdown = "Front matter.\n\n# Chapter\n\nBody.\n\n<p style=\"break-before: page\">Continuation.</p>\n\n<p style=\"break-before: page\">Last page.</p>"
		try markdown.write(to: input, atomically: true, encoding: .utf8)
		let areas = mirrored ? ["top-left", "top-right", "bottom-left", "bottom-right"] : ["top-left", "top-right", "bottom-center"]
		let boxes = areas.map { "@\($0) { font-family: Georgia; \(style) }" }.joined(separator: " ")
		try ("@page { margin: 25mm; \(boxes) }\n" + extraCSS).write(to: stylesheet, atomically: true, encoding: .utf8)
		var arguments = [input.path, "-o", output.path, "--engine", "swift", "--title", "Furniture Probe", "--running-heads",
		                 "--page-numbers", "--page-break-before", "h1", "--css", stylesheet.path]
		if mirrored { arguments.append("--mirrored-heads") }
		if numberFromChapter { arguments.append("--number-from-chapter") }
		try await Render.parse(arguments).run()
		let document = try #require(PDFDocument(url: output))
		try #require(document.pageCount == 4)
		return document
	}

	private func expectRun(_ text: String, top: Bool, page: PDFPage, size: Double, red: Bool, italic: Bool = false, gray: Double = 1.0 / 3) throws {
		let bounds = page.bounds(for: .mediaBox)
		let band = CGRect(x: 0, y: top ? bounds.maxY - 60 : 0, width: bounds.width, height: 60)
		let line = try #require(page.selection(for: band)?.attributedString)
		let range = (line.string as NSString).range(of: text)
		try #require(range.location != NSNotFound, "Missing furniture: \(text)")
		let attributes = line.attributes(at: range.location, effectiveRange: nil)
		let font = try #require(attributes[.font] as? NSFont)
		let color = try #require((attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB))
		#expect(font.fontName == (italic ? "Georgia-Italic" : "Georgia"))
		#expect(abs(font.pointSize - size) < 0.01)
		#expect(abs(color.redComponent - (red ? 1 : gray)) < 0.001)
		#expect(abs(color.greenComponent - (red ? 0 : gray)) < 0.001)
		#expect(abs(color.blueComponent - (red ? 0 : gray)) < 0.001)
	}

	@Test("Author size and color override generated defaults", arguments: [false, true], [false, true])
	func authorSizeAndColor(important: Bool, mirrored: Bool) async throws {
		let priority = important ? " !important" : ""
		for fromChapter in [false, true] {
			let document = try await render(style: "font-size: 12pt\(priority); color: #ff0000\(priority); font-style: italic;",
			                                mirrored: mirrored, numberFromChapter: fromChapter)
			for index in 2..<4 {
				let page = try #require(document.page(at: index))
				try expectRun(mirrored && index.isMultiple(of: 2) ? "Chapter" : "Furniture Probe", top: true, page: page, size: 12, red: true, italic: true)
				try expectRun(String(index + (fromChapter ? 0 : 1)), top: false, page: page, size: 12, red: true, italic: true)
			}
		}
	}

	@Test("Unauthored size and color keep 9pt gray", arguments: [false, true])
	func defaults(mirrored: Bool) async throws {
		for fromChapter in [false, true] {
			let document = try await render(style: "", mirrored: mirrored, numberFromChapter: fromChapter)
			try expectRun("Furniture Probe", top: true, page: #require(document.page(at: 3)), size: 9, red: false)
			try expectRun(fromChapter ? "3" : "4", top: false, page: #require(document.page(at: 3)), size: 9, red: false)
		}
	}

	@Test("Mirrored defaults leave opposite-side author boxes at 12pt black")
	func oppositeSideBoxes() async throws {
		let document = try await render(style: "", mirrored: true, numberFromChapter: false, extraCSS: """
		@page :right {
			@top-left { content: 'Author header'; font-family: Georgia; }
			@bottom-left { content: 'Copyright'; font-family: Georgia; }
		}
		@page :left {
			@top-right { content: 'Author header'; font-family: Georgia; }
			@bottom-right { content: 'Copyright'; font-family: Georgia; }
		}
		""")
		for index in 0..<4 {
			let page = try #require(document.page(at: index))
			try expectRun("Author header", top: true, page: page, size: 12, red: false, gray: 0)
			try expectRun("Copyright", top: false, page: page, size: 12, red: false, gray: 0)
			try expectRun(String(index + 1), top: false, page: page, size: 9, red: false)
		}
	}

	@Test("Defaults leave author-only boxes alone and generated normal content still wins")
	func contentAndInactiveBox() async throws {
		let document = try await render(style: "content: 'REPLACEMENT';", mirrored: false, numberFromChapter: false, extraCSS: """
		@page { @top-center { content: 'AUTHOR'; font-family: Georgia; } }
		""")
		let page = try #require(document.page(at: 0))
		try expectRun("AUTHOR", top: true, page: page, size: 12, red: false, gray: 0)
		try expectRun("Furniture Probe", top: true, page: page, size: 9, red: false)
		try expectRun("1", top: false, page: page, size: 9, red: false)
		#expect(!(document.string ?? "").contains("REPLACEMENT"))
	}
}
#endif
