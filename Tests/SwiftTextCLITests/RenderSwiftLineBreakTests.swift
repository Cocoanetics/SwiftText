//  RenderSwiftLineBreakTests.swift
//  SwiftTextCLITests
//
//  `render --engine swift` breaks lines where UAX #14 allows it, and a style
//  change is no such place: the mark after emphasis stays with the word.

#if os(macOS)
import ArgumentParser
import Foundation
import PDFKit
import Testing
@testable import SwiftTextCLI

@Suite("render swift engine line breaks", .serialized)
@MainActor
struct RenderSwiftLineBreakTests {
	/// The page and book from the report: each paragraph's word fits on the
	/// line only without the mark after it.
	private static let css = """
	@page { size: 100mm 200mm; margin: 8mm; }
	p { font-family: Courier, monospace; font-size: 12pt; hyphens: none; -webkit-hyphens: none; margin: 0; }
	"""
	private static let book = """
	MMMMMMMMMMMMMMMMMMMMMMMMMM **clause**.

	MMMMMMMMMMMMMMMMMMMMMMMMM **someone**:

	MMMMMMMMMMMMMMMMMMMMMMMMMMMM *name*,
	"""

	@Test("punctuation after emphasis stays on the line with the word", .timeLimit(.minutes(1)))
	func punctuationAfterEmphasis() async throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("book.md")
		let css = directory.appendingPathComponent("page.css")
		let output = directory.appendingPathComponent("book.pdf")
		try Self.book.write(to: input, atomically: true, encoding: .utf8)
		try Self.css.write(to: css, atomically: true, encoding: .utf8)
		let command = try Render.parse([input.path, "-o", output.path, "--engine", "swift", "--css", css.path,
		                                "--no-page-numbers", "--title", "T"])
		try await command.run()
		let document = try #require(PDFDocument(data: Data(contentsOf: output)))
		let lines = (0 ..< document.pageCount).flatMap { index in
			(document.page(at: index)?.string ?? "").components(separatedBy: .newlines)
				.map { $0.trimmingCharacters(in: .whitespaces) }
		}
		for pair in ["clause.", "someone:", "name,"] {
			#expect(lines.contains(pair), "\(pair) is not on one line: \(lines)")
		}
		#expect(!lines.contains { [".", ":", ","].contains($0) }, "a mark sits alone on a line: \(lines)")
	}
}
#endif
