import Foundation
import Testing
@testable import SwiftTextCLI
#if os(macOS)
import PDFKit
#endif

@Suite("render parts", .serialized)
struct RenderPartTests {
	/// The issue's book: two parts, three chapters, and back matter after the last part.
	static let book = """
	# Part I: Beginnings {.part}

	# Chapter 1: First

	Text one.

	# Chapter 2: Second

	Text two.

	# Part II: Endings {.part}

	# Chapter 3: Third

	Text three.

	# Notes {.backmatter}

	Notes.
	"""

	@Test("the contents nest each part's chapters under it")
	func contents() throws {
		var frontMatter = FrontMatter()
		frontMatter.contents = .init(chapterLevel: 1, depth: 0, heading: "Contents", pageNumbers: .none)
		let html = markdownToHTML(Self.book, paper: .a4, landscape: false, pageBreakBefore: .h1, frontMatter: frontMatter)
		let start = try #require(html.range(of: "<nav class=\"toc\""))
		let nav = html[start.lowerBound...]
		var rows: [String] = []
		var rest = nav[...]
		while let match = rest.range(of: #"<tr( class="toc-part")?><td class="toc-text toc-depth-\d"><a [^>]*>[^<]*"#, options: .regularExpression) {
			let row = rest[match]
			let depth = row[row.range(of: "toc-depth-")!.upperBound...].prefix(1)
			rows.append("\(depth)\(row.contains("toc-part") ? "P" : "") \(row[row.range(of: ">", options: .backwards)!.upperBound...])")
			rest = rest[match.upperBound...]
		}
		#expect(rows == ["0P Part I: Beginnings", "1 Chapter 1: First", "1 Chapter 2: Second", "0P Part II: Endings", "1 Chapter 3: Third", "0 Notes"])
		// The whole row is padded, so the page number lines up with the part's title.
		#expect(html.contains("nav.toc tr.toc-part td { font-weight: 600; padding-top: 0.6em; }"))
	}

	@Test("a part opens its own page, on the side --chapter-start asks for, and so does every chapter after it")
	func partPageCSS() {
		let right = markdownToHTML(Self.book, paper: .a4, landscape: false, chapterStart: .right)
		#expect(right.contains("h6.part {\n    text-align: center; border: none; padding-top: 6cm; page-break-before: always; break-before: right;"))
		// Chapters in a fenced div after the part break too.
		#expect(right.contains("h1.part ~ h1, h1.part ~ * h1, h2.part ~ h2"))
		#expect(right.contains(#"<h1 id="part-i-beginnings" class="part"><span class="part-label">Part I<span class="part-separator">"#))
		let plain = markdownToHTML(Self.book, paper: .a4, landscape: false)
		#expect(plain.contains("page-break-before: always; break-before: page;"))
	}

	@Test("a part opening the body keeps the title page from adding a blank page")
	func titlePageBeforePart() {
		var frontMatter = FrontMatter()
		frontMatter.titlePage = .init(title: "Ein Buch", authors: [])
		let html = markdownToHTML(Self.book, paper: .a4, landscape: false, frontMatter: frontMatter)
		#expect(html.contains(".titlepage { page-break-after: auto; break-after: auto; }"))
	}

	@Test("part pages have no running head; the swift engine's head strings leave them blank")
	func swiftHeadStrings() {
		let headings = [HeadingEntry(level: 1, id: "p", text: "Part I", classes: ["part"]), HeadingEntry(level: 1, id: "c", text: "One")]
		let strings = SwiftPageFurniture.headStrings(headings, level: 1, anchorPages: ["p": 1, "c": 2], pageCount: 4, title: "Buch")
		#expect(strings["head-title"] == ["Buch", "", "Buch", "Buch"])
		#expect(strings["chapter"] == ["", "", "One", "One"])
		let book = SwiftPageFurniture.bookStrings(headings, level: 1, anchorPages: ["p": 1, "c": 2], pageCount: 4, title: "Buch",
		                                          mirrored: false, numberFrom: 0, firstHeadPage: 0)
		#expect(book["head-title"]?[1] == "" && book["head-chapter"]?[1] == "")
	}

	#if os(macOS)
	@MainActor
	private func render(engine: String, arguments: [String]) async throws -> PDFDocument {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("book.md")
		let output = directory.appendingPathComponent("book.pdf")
		try Self.book.write(to: input, atomically: true, encoding: .utf8)
		let command = try Render.parse([input.path, "-o", output.path, "--engine", engine, "--title", "Ein Buch"] + arguments)
		try await command.run()
		return try #require(PDFDocument(data: Data(contentsOf: output)))
	}

	private func outline(of document: PDFDocument) -> [String] {
		var result: [String] = []
		func walk(_ item: PDFOutline, depth: Int) {
			for index in 0..<item.numberOfChildren {
				guard let child = item.child(at: index) else { continue }
				result.append("\(depth) \(child.label ?? "")")
				walk(child, depth: depth + 1)
			}
		}
		if let root = document.outlineRoot { walk(root, depth: 0) }
		return result
	}

	private func band(_ page: PDFPage, from bottom: CGFloat, to top: CGFloat) -> String {
		let bounds = page.bounds(for: .mediaBox)
		let rect = CGRect(x: bounds.minX, y: bounds.minY + bottom * bounds.height, width: bounds.width, height: (top - bottom) * bounds.height)
		return (page.selection(for: rect)?.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
	}

	@MainActor
	@Test("PDF: the outline nests chapters under their part; a part opens a right-hand page with no running head",
	      .timeLimit(.minutes(3)), arguments: ["swift", "webkit"])
	func pdf(engine: String) async throws {
		let document = try await render(engine: engine, arguments: ["--toc", "--page-break-before", "h1", "--chapter-start", "right", "--running-heads"])
		#expect(outline(of: document) == ["0 Part I: Beginnings", "1 Chapter 1: First", "1 Chapter 2: Second",
		                                  "0 Part II: Endings", "1 Chapter 3: Third", "0 Notes"])
		for (part, chapter) in [("Beginnings", "Text one."), ("Endings", "Text three.")] {
			let partIndex = try #require((0..<document.pageCount).first { band(document.page(at: $0)!, from: 0.08, to: 0.92).contains(part) && $0 > 0 })
			let page = try #require(document.page(at: partIndex))
			#expect(partIndex.isMultiple(of: 2), "\(part) opens a right-hand page, got page \(partIndex + 1)")
			#expect(band(page, from: 0.92, to: 1).isEmpty, "the \(part) page has no running head")
			#expect(!band(page, from: 0.08, to: 0.92).contains(chapter), "the \(part) page holds the part alone")
			let chapterIndex = try #require((0..<document.pageCount).first { band(document.page(at: $0)!, from: 0.08, to: 0.92).contains(chapter) })
			#expect(chapterIndex == partIndex + 2, "the first chapter of \(part) opens on the next right-hand page")
			#expect(band(try #require(document.page(at: chapterIndex)), from: 0.92, to: 1).contains("Ein Buch"))
		}
		let contents = band(try #require(document.page(at: 0)), from: 0.08, to: 0.92)
		#expect(contents.contains("Part I: Beginnings") && contents.contains("Chapter 1: First"), "contents: \(contents)")
	}
	#endif
}
