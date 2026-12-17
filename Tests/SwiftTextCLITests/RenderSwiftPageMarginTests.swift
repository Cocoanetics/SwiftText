//  RenderSwiftPageMarginTests.swift
//  SwiftTextCLITests

#if os(macOS)
import ArgumentParser
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import SwiftTextCLI

@Suite("render swift engine page margins", .serialized)
@MainActor
struct RenderSwiftPageMarginTests {

	@Test("Page furniture preserves the requested content box", .timeLimit(.minutes(2)),
	      arguments: ["10mm", "12mm 10mm", "25mm", "0mm", "1mm"], [[], ["--running-heads"], ["--no-page-numbers"]])
	func contentBox(margin: String, arguments: [String]) async throws {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("page.md")
		let stylesheet = directory.appendingPathComponent("page.css")
		let output = directory.appendingPathComponent("page.pdf")
		// A tall painted block has no line breaks: the first slice fills the
		// content box exactly, including its bottom edge.
		try "<div style=\"height: 2000px; background: #eee;\"></div>".write(to: input, atomically: true, encoding: .utf8)
		try "@page { margin: \(margin); }".write(to: stylesheet, atomically: true, encoding: .utf8)
		let command = try Render.parse([input.path, "-o", output.path, "--engine", "swift", "--css", stylesheet.path] + arguments)
		try await command.run()
		let document = try #require(PDFDocument(data: Data(contentsOf: output)))
		try #require(document.pageCount > 1)
		let page = try #require(document.page(at: 0))
		let dictionary = try #require(page.pageRef?.dictionary)
		var stream: CGPDFStreamRef?
		try #require(CGPDFDictionaryGetStream(dictionary, "Contents", &stream))
		let contentStream = try #require(stream)
		var dataFormat = CGPDFDataFormat.raw
		let contents = try #require(CGPDFStreamCopyData(contentStream, &dataFormat))
		let operators = String(decoding: contents as Data, as: UTF8.self)
		let match = try #require(operators.firstMatch(of: try Regex(#"([0-9.]+) ([0-9.]+) ([0-9.]+) ([0-9.]+) re\s+W"#)))
		let numbers = (1...4).compactMap { match.output[$0].substring.flatMap { Double($0) } }
		try #require(numbers.count == 4)
		// The stream's matrix scales CSS pixels to points by 0.75.
		let box = CGRect(x: numbers[0] * 0.75, y: numbers[1] * 0.75, width: numbers[2] * 0.75, height: numbers[3] * 0.75)
		let bounds = page.bounds(for: .mediaBox)
		let values = margin.split(separator: " ").compactMap { Double($0.dropLast(2)) }
		let vertical = try #require(values.first) * 72 / 25.4
		let horizontal = try #require(values.last) * 72 / 25.4
		#expect(abs(box.minX - horizontal) < 0.01)
		#expect(abs(bounds.maxX - box.maxX - horizontal) < 0.01)
		#expect(abs(bounds.maxY - box.maxY - vertical) < 0.01)
		#expect(abs(box.minY - vertical) < 0.01)
		if vertical < 3 {
			#expect((page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			        "furniture that cannot fit must be omitted, not drawn partly outside the page")
		} else if !arguments.contains("--no-page-numbers") {
			#expect(page.string?.contains("1") == true, "the footer number is still rendered")
		}
	}
}
#endif
