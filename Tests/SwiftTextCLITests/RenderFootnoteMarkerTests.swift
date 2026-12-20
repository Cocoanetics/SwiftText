//  RenderFootnoteMarkerTests.swift
//  SwiftTextCLITests

#if os(macOS)
import Foundation
import PDFKit
import Testing
@testable import SwiftTextCLI

@Suite("render footnote markers", .serialized)
@MainActor
struct RenderFootnoteMarkerTests {
	/// Line breaking allows a break between "." and "[", so a marker that ends a
	/// full line used to start the next one on its own. Paragraphs of growing
	/// length put "passen.[1]" at every position of a narrow line.
	/// The second rule lets links break anywhere, which must not split the marker.
	@Test("A footnote marker stays with the word before it", .timeLimit(.minutes(2)),
	      arguments: ["swift", "webkit"], ["", "a { word-break: break-all; }"])
	func markerStaysWithPrecedingWord(engine: String, linkRule: String) async throws {
		let paragraphs = (0..<40).map { index in
			(Array(repeating: "Wort", count: index / 4) + Array(repeating: "ab", count: index % 4)
				+ ["Der Vergütungscode der einzelnen Betrauung muss dazu passen.[^1]"]).joined(separator: " ")
		}
		let markdown = paragraphs.joined(separator: "\n\n") + "\n\n[^1]: Note.\n"
		let css = "body { max-width: 14em !important; } \(linkRule)"
		let lines = try await renderedLines(markdown, css: css, engine: engine)

		#expect(lines.filter { $0.hasSuffix("passen.[1]") }.count == 40, "a marker left its word: \(lines)")
		#expect(!lines.contains("[1]"), "a marker starts a line on its own")
		#expect(!lines.contains { $0.hasSuffix("[") }, "a marker was split")
	}

	private func renderedLines(_ markdown: String, css: String, engine: String) async throws -> [String] {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("notes.md")
		let stylesheet = directory.appendingPathComponent("notes.css")
		let output = directory.appendingPathComponent("notes.pdf")
		try markdown.write(to: input, atomically: true, encoding: .utf8)
		try css.write(to: stylesheet, atomically: true, encoding: .utf8)
		let command = try Render.parse([input.path, "-o", output.path, "--engine", engine, "--css", stylesheet.path,
		                                "--language", "de"])
		try await command.run()
		let document = try #require(PDFDocument(data: Data(contentsOf: output)))
		let ignored = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{2060}"))
		return (0..<document.pageCount).flatMap { index in
			(document.page(at: index)?.string ?? "").components(separatedBy: .newlines).map {
				$0.unicodeScalars.filter { !ignored.contains($0) || $0 == " " }.map(String.init).joined()
					.trimmingCharacters(in: .whitespaces)
			}
		}
	}
}
#endif
