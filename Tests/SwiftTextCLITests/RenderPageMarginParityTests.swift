//  RenderPageMarginParityTests.swift
//  SwiftTextCLITests

#if os(macOS)
import ArgumentParser
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import SwiftTextCLI

@Suite("render engine page margin parity", .serialized)
@MainActor
struct RenderPageMarginParityTests {

	@Test("Full-width tables use the authored page content box", .timeLimit(.minutes(2)),
	      arguments: ["swift", "webkit"], [10, 60])
	func tableContentBox(engine: String, rowCount: Int) async throws {
		let cases: [(css: String, vertical: Double, horizontal: Double, arguments: [String])] = [
			("10mm", 10, 10, []),
			("12mm 10mm", 12, 10, ["--running-heads"]),
			("25mm", 25, 25, ["--no-page-numbers"]),
			("2cm", 20, 20, []),
			("0mm", 0, 0, []),
			("1mm", 1, 1, ["--running-heads"])
		]
		for setup in cases {
			let document = try await renderTable(engine: engine, rowCount: rowCount, margin: setup.css, arguments: setup.arguments)
			#expect(rowCount == 10 ? document.pageCount == 1 : document.pageCount > 1)
			let vertical = setup.vertical * 72 / 25.4
			let horizontal = setup.horizontal * 72 / 25.4
			for index in 0..<document.pageCount {
				let page = try #require(document.page(at: index))
				let bounds = page.bounds(for: .mediaBox)
				let painted = try paintedBounds(on: page)
				#expect(abs(painted.minX - horizontal) < 2, "\(engine) \(setup.css) page \(index + 1): left edge \(painted)")
				#expect(abs(bounds.maxX - painted.maxX - horizontal) < 2, "\(engine) \(setup.css) page \(index + 1): right edge \(painted)")
				#expect(abs(bounds.maxY - painted.maxY - vertical) < 3, "\(engine) \(setup.css) page \(index + 1): top edge \(painted)")
				if index < document.pageCount - 1 {
					// Whole rows leave up to 24pt, plus print-rectangle rounding.
					#expect(painted.minY >= vertical - 2 && painted.minY < vertical + 29,
					        "\(engine) \(setup.css) page \(index + 1): bottom edge \(painted)")
				}
				let band = CGRect(x: 0, y: 0, width: bounds.width, height: vertical)
				let footer = (page.selection(for: band)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
				#expect(footer == (vertical >= 14 && !setup.arguments.contains("--no-page-numbers") ? String(index + 1) : ""),
				        "\(engine) \(setup.css): furniture must fit inside the authored margin")
			}
			for row in 1...rowCount {
				let marker = String(format: "Member-%03d", row)
				#expect(document.findString(marker, withOptions: []).count == 1, "\(engine) \(setup.css): row \(row) was lost or repeated")
			}
		}
	}

	@Test("WebKit tables fill the print content box with authored root zoom", .timeLimit(.minutes(2)), arguments: [0.8, 2.0])
	func authoredPrintZoom(zoom: Double) async throws {
		let short = try await renderTable(engine: "webkit", rowCount: 10, margin: "10mm", arguments: [], zoom: zoom)
		let long = try await renderTable(engine: "webkit", rowCount: 60, margin: "10mm", arguments: [], zoom: zoom)
		try #require(short.pageCount == 1 && long.pageCount > 1)
		let shortMatch = try #require(short.findString("Member-001", withOptions: []).first)
		let expectedWidth = shortMatch.bounds(for: try #require(shortMatch.pages.first)).width
		let longMatch = try #require(long.findString("Member-001", withOptions: []).first)
		let actualWidth = longMatch.bounds(for: try #require(longMatch.pages.first)).width
		#expect(abs(actualWidth - expectedWidth) / expectedWidth < 0.02, "table pagination must not shrink surrounding text")
		let margin = 10.0 * 72 / 25.4
		for index in 0..<long.pageCount {
			let page = try #require(long.page(at: index))
			let bounds = page.bounds(for: .mediaBox)
			let painted = try paintedBounds(on: page)
			#expect(abs(painted.minX - margin) < 2)
			#expect(abs(bounds.maxX - painted.maxX - margin) < 2, "zoom \(zoom), page \(index + 1): \(painted)")
			if index < long.pageCount - 1 {
				#expect(painted.minY >= margin - 2 && painted.minY < margin + 24 * zoom + 6,
				        "zoom \(zoom), page \(index + 1) ends early: \(painted)")
			}
			#expect(page.string?.contains("Name") == true, "every table page must repeat its header")
		}
	}

	private func renderTable(engine: String, rowCount: Int, margin: String, arguments: [String], zoom: Double = 1) async throws -> PDFDocument {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let input = directory.appendingPathComponent("table.md")
		let stylesheet = directory.appendingPathComponent("table.css")
		let output = directory.appendingPathComponent("table.pdf")
		let rows = (1...rowCount).map { "| \(String(format: "Member-%03d", $0)) | 12 | 12 | 10 | note |" }.joined(separator: "\n")
		try "| Name | 2026 | 2025 | 2024 | Note |\n|---|---|---|---|---|\n\(rows)\n"
			.write(to: input, atomically: true, encoding: .utf8)
		try """
		@page { margin: \(margin); }
		@media print { html { zoom: \(zoom); } }
		html, body { margin: 0; padding: 0; max-width: none; }
		table { width: 100%; max-width: none; margin: 0; border-collapse: collapse; border-spacing: 0; }
		th, td { height: 32px; padding: 0; border: 0; background: #ff0000; -webkit-print-color-adjust: exact; }
		""".write(to: stylesheet, atomically: true, encoding: .utf8)
		let command = try Render.parse([input.path, "-o", output.path, "--engine", engine, "--css", stylesheet.path] + arguments)
		try await command.run()
		return try #require(PDFDocument(data: Data(contentsOf: output)))
	}

	/// Measures only the red cell backgrounds, excluding text and page furniture.
	/// One bitmap pixel is one PDF point; tolerances allow raster and print rounding.
	private func paintedBounds(on page: PDFPage) throws -> CGRect {
		let reference = try #require(page.pageRef)
		let bounds = page.bounds(for: .mediaBox)
		let width = Int(bounds.width.rounded(.up))
		let height = Int(bounds.height.rounded(.up))
		let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
		                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
		                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		context.drawPDFPage(reference)
		let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
		var left = width, right = -1, bottom = height, top = -1
		for y in 0..<height {
			for x in 0..<width {
				let offset = (y * width + x) * 4
				if bytes[offset] > 200 && bytes[offset + 1] < 50 && bytes[offset + 2] < 50 {
					left = min(left, x)
					right = max(right, x)
					bottom = min(bottom, y)
					top = max(top, y)
				}
			}
		}
		try #require(right >= left && top >= bottom, "no red table cells were painted")
		// Bitmap scanlines start at the top; PDF coordinates start at the bottom.
		return CGRect(x: CGFloat(left), y: bounds.maxY - CGFloat(top + 1), width: CGFloat(right - left + 1), height: CGFloat(top - bottom + 1))
	}
}
#endif
