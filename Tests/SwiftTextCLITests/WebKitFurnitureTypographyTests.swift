#if os(macOS)
import AppKit
import Foundation
import PDFKit
import SwiftTextRender
import Testing
@testable import SwiftTextCLI
@testable import SwiftTextHTML

/// The fonts are read from the header and footer text itself: the body may use the same family.
@Suite("WebKit furniture typography", .serialized)
@MainActor
struct WebKitFurnitureTypography {
	private struct Run {
		let font: String
		let size: Double
		let color: NSColor?
	}

	private func render(css: String, arguments: [String] = []) async throws -> PDFDocument {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("book.md")
		let output = directory.appendingPathComponent("book.pdf")
		let stylesheet = directory.appendingPathComponent("book.css")
		try "# Eins\n\nFirst body.\n\n# Zwei\n\nSecond body.\n\n# Drei\n\nThird body.\n".write(to: input, atomically: true, encoding: .utf8)
		try css.write(to: stylesheet, atomically: true, encoding: .utf8)
		let command = try Render.parse([input.path, "-o", output.path, "--engine", "webkit", "--title", "Ein Buch", "--page-break-before", "h1",
		                                "--running-heads", "--css", stylesheet.path] + arguments)
		try await command.run()
		let document = try #require(PDFDocument(data: Data(contentsOf: output)))
		try #require(document.pageCount == 3)
		return document
	}

	/// The attributes of `text` in the top or bottom 50pt of page `index`.
	private func run(_ text: String, top: Bool, page index: Int, of document: PDFDocument) throws -> Run {
		let page = try #require(document.page(at: index))
		let bounds = page.bounds(for: .mediaBox)
		let band = CGRect(x: bounds.minX, y: top ? bounds.maxY - 50 : bounds.minY, width: bounds.width, height: 50)
		let line = try #require(page.selection(for: band)?.attributedString)
		let range = (line.string as NSString).range(of: text)
		try #require(range.location != NSNotFound, "\(text) is missing from page \(index + 1)")
		let attributes = line.attributes(at: range.location, effectiveRange: nil)
		let font = try #require(attributes[.font] as? NSFont)
		return Run(font: font.fontName, size: font.pointSize, color: (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB))
	}

	@Test("heads and numbers use the font, size and color of their margin boxes", .timeLimit(.minutes(1)))
	func explicitMarginBoxFont() async throws {
		let document = try await render(css: """
		@page {
			margin: 25mm;
			@top-left { font-family: Georgia; font-style: italic; font-size: 12pt; color: #ff0000; }
			@bottom-center { font-family: Missing Family, georgia; font-size: 11pt; }
		}
		body { font-family: Helvetica; }
		""")
		for index in 0..<document.pageCount {
			let title = try run("Ein Buch", top: true, page: index, of: document)
			#expect(title.font == "Georgia-Italic")
			#expect(abs(title.size - 12) < 0.1)
			let color = try #require(title.color)
			#expect(color.redComponent > 0.9 && color.greenComponent < 0.2 && color.blueComponent < 0.2)
			let number = try run(String(index + 1), top: false, page: index, of: document)
			#expect(number.font == "Georgia")
			#expect(abs(number.size - 11) < 0.1)
			// Its box is not styled, so the chapter keeps the default.
			let chapter = try run(["Eins", "Zwei", "Drei"][index], top: true, page: index, of: document)
			#expect(!chapter.font.contains("Georgia"))
			#expect(abs(chapter.size - 9) < 0.1)
		}
	}

	@Test("a body font or an inactive margin box leaves the default", .timeLimit(.minutes(1)))
	func defaultFont() async throws {
		let document = try await render(css: "body { font-family: Georgia; }\n@page { margin: 25mm; @bottom-right { font-family: Georgia; } }")
		for run in [try run("Ein Buch", top: true, page: 0, of: document), try run("1", top: false, page: 0, of: document)] {
			#expect(!run.font.contains("Georgia"))
			#expect(abs(run.size - 9) < 0.1)
		}
	}

	@Test("rem sizes use the document root under print styles", .timeLimit(.minutes(1)))
	func rootRelativeSize() async throws {
		let document = try await render(css: """
		html { font-size: 20px; }
		@media print { html { font-size: 32px; } }
		body { font-size: 12px; }
		@page { margin: 25mm; @bottom-center { font-size: 1rem; } @top-left { font-family: Georgia; } }
		""")
		for index in 0..<document.pageCount {
			let number = try run(String(index + 1), top: false, page: index, of: document)
			#expect(abs(number.size - 24) < 0.1)
			let title = try run("Ein Buch", top: true, page: index, of: document)
			#expect(abs(title.size - 9) < 0.1)
		}
	}

	@Test("print grouping rules style furniture in source order", .timeLimit(.minutes(1)), arguments: ["print", "all"])
	func groupedRules(medium: String) async throws {
		let document = try await render(css: """
		@page { margin: 25mm; @top-left { font-size: 10pt; } }
		@media \(medium) {
			@page { @top-left { font-family: Georgia; font-size: 12pt; color: red; } }
			@supports (display: block) {
				@page { @bottom-center { font-family: Georgia; font-size: 11pt; } }
				@page :first { @bottom-center { font-size: 13pt; } }
			}
		}
		@media screen { @page { @top-left { font-size: 30pt; } @bottom-center { font-size: 30pt; } } }
		@supports (swifttext-unknown-property: unsupported) { @page { @top-left { font-size: 30pt; } } }
		@media print { @media screen { @page { @bottom-center { font-size: 30pt; } } } }
		""")
		for index in 0..<document.pageCount {
			let title = try run("Ein Buch", top: true, page: index, of: document)
			#expect(title.font == "Georgia")
			#expect(abs(title.size - 12) < 0.1)
			let color = try #require(title.color)
			#expect(color.redComponent > 0.9 && color.greenComponent < 0.2 && color.blueComponent < 0.2)
			let number = try run(String(index + 1), top: false, page: index, of: document)
			#expect(number.font == "Georgia")
			#expect(abs(number.size - (index == 0 ? 13 : 11)) < 0.1)
		}
	}

	@Test("mirrored numbers use the outside corner's box", .timeLimit(.minutes(1)))
	func mirroredBoxes() async throws {
		let document = try await render(css: """
		@page { margin: 25mm; @bottom-left { font-family: Georgia; font-style: italic; } @bottom-right { font-family: Georgia; font-weight: bold; } }
		""", arguments: ["--mirrored-heads"])
		#expect(try run("1", top: false, page: 0, of: document).font == "Georgia-Bold")
		#expect(try run("2", top: false, page: 1, of: document).font == "Georgia-Italic")
	}

	@Test("the omission check uses the height of the authored font", arguments: [(8.0, 12.0, true), (24, 20, false), (24, 40, true)])
	func fitsRealFontHeight(size: Double, strip: Double, fits: Bool) throws {
		let source = NSMutableData()
		var box = CGRect(x: 0, y: 0, width: 595, height: 842)
		let consumer = try #require(CGDataConsumer(data: source))
		let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
		context.beginPDFPage(nil)
		context.endPDFPage()
		context.closePDF()
		var warnings: [String] = []
		let css = "@page { @top-left { font-family: Georgia; font-size: \(size)pt; } @top-right { font-family: Georgia; font-size: 8pt; } }"
		let data = try PDFPageFurniture.add(to: source as Data, pageNumbers: false, title: "Running head",
		                                   margins: [PDFPageMargins(top: strip, right: 56, bottom: 0, left: 56)],
		                                   typography: MarginBoxTypography(css: css), headings: [], warningHandler: { warnings.append($0) })
		let document = try #require(PDFDocument(data: data))
		let found = document.findString("Running head", withOptions: [])
		#expect(found.count == (fits ? 1 : 0))
		#expect(warnings.count == (fits ? 0 : 1))
		if let page = document.page(at: 0), let head = found.first {
			#expect(head.bounds(for: page).minY >= 842 - strip - 1)
		}
	}

	@Test("page selectors, named pages and importance choose the style")
	func cascade() {
		let typography = MarginBoxTypography(css: """
		@page { @top-left { font-family: Georgia; font-size: 10pt !important; } }
		@page :first { @top-left { font-size: 20pt; font-style: italic; } }
		@page wide { @top-left { font-family: Palatino; } }
		""")
		let first = typography.style(for: .topLeft, pageIndex: 0)
		#expect(first.families == ["Georgia"])
		#expect(first.isItalic)
		#expect(abs(first.pointSize - 10) < 0.001)
		#expect(first.color == nil)
		#expect(!typography.style(for: .topLeft, pageIndex: 1).isItalic)
		#expect(typography.style(for: .topLeft, pageIndex: 1, pageName: "wide").families == ["Palatino"])
		#expect(typography.style(for: .topRight, pageIndex: 0) == MarginBoxTypography.Style())
	}
}
#endif
