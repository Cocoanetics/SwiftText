//  RenderImageWidthTests.swift
//  SwiftTextCLITests

#if os(macOS)
import ArgumentParser
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import SwiftTextCLI

/// Issue #328: how wide an image is painted in the PDF, in points (a CSS pixel
/// is 0.75 pt). The printable width of A4 inside the 2 cm margins is 481.9 pt.
@Suite("render image widths", .serialized)
@MainActor
struct RenderImageWidthTests {
	private nonisolated static let printableWidth = 595.28 - 2 * 2 * 72 / 2.54
	private nonisolated static let threeCentimetres = 3 * 72 / 2.54

	private nonisolated static let authoredWidths: [(value: String, points: Double)] = [
		("25%", printableWidth / 4),
		("120", 90),
		("120px", 90),
		("3cm", threeCentimetres),
		("30mm", threeCentimetres),
		("120q", threeCentimetres),
		("2in", 144),
		("100pt", 100),
		("9pc", 108)
	]

	// MARK: - Through the CLI's print stylesheet

	@Test("An authored width is the painted width", .timeLimit(.minutes(2)), arguments: ["swift", "webkit"], authoredWidths)
	func authoredWidth(engine: String, width: (value: String, points: Double)) async throws {
		let painted = try await renderMarkdown("![A](red.png){width=\(width.value)}", engine: engine)
		#expect(abs(painted - width.points) < 2, "\(engine) \(width.value): painted \(painted) pt, expected \(width.points) pt")
	}

	@Test("An unsized image fills the printable width", .timeLimit(.minutes(2)), arguments: ["swift", "webkit"])
	func unsizedWidth(engine: String) async throws {
		let painted = try await renderMarkdown("![A](red.png)", engine: engine)
		#expect(abs(painted - Self.printableWidth) < 2, "\(engine): painted \(painted) pt")
	}

	@Test("Print media rules apply and screen rules do not", .timeLimit(.minutes(2)), arguments: ["swift", "webkit"])
	func printMedia(engine: String) async throws {
		let css = "@media print { img { width: 80px; } } @media screen { img { width: 40px; } }"
		let painted = try await renderMarkdown("![A](red.png)", engine: engine, css: css)
		#expect(abs(painted - 60) < 2, "\(engine): painted \(painted) pt")
	}

	@Test("An inline style width wins over the print stylesheet", .timeLimit(.minutes(2)), arguments: ["swift", "webkit"], authoredWidths)
	func inlineStyleWidth(engine: String, width: (value: String, points: Double)) async throws {
		let css = width.value == "120" ? "120px" : width.value
		let painted = try await renderMarkdown("<p><img src=\"red.png\" alt=\"A\" style=\"width: \(css)\"></p>", engine: engine)
		#expect(abs(painted - width.points) < 2, "\(engine) \(css): painted \(painted) pt, expected \(width.points) pt")
	}

	// MARK: - The width attribute on its own

	/// The same `<img>` without the `width: 100%` rule, so the engine's reading of
	/// the attribute shows.
	@Test("The width attribute knows pixels and percent only", .timeLimit(.minutes(2)), arguments: ["swift", "webkit"], authoredWidths.prefix(4))
	func widthAttribute(engine: String, width: (value: String, points: Double)) async throws {
		// 3cm is read as 3 pixels.
		let expected = width.value == "3cm" ? 2.25 : width.points
		let painted = try await renderHTML(width: width.value, engine: engine)
		#expect(abs(painted - expected) < 1, "\(engine) \(width.value): painted \(painted) pt, expected \(expected) pt")
	}

	// MARK: - Helpers

	private func renderMarkdown(_ markdown: String, engine: String, css: String? = nil) async throws -> Double {
		try await withImageDirectory { directory, output in
			let input = directory.appendingPathComponent("image.md")
			try markdown.write(to: input, atomically: true, encoding: .utf8)
			var arguments = [input.path, "-o", output.path, "--engine", engine, "--no-page-numbers"]
			if let css {
				let stylesheet = directory.appendingPathComponent("image.css")
				try css.write(to: stylesheet, atomically: true, encoding: .utf8)
				arguments += ["--css", stylesheet.path]
			}
			let command = try Render.parse(arguments)
			try await command.run()
		}
	}

	private func renderHTML(width: String, engine: String) async throws -> Double {
		try await withImageDirectory { directory, output in
			let input = directory.appendingPathComponent("image.html")
			try """
			<!DOCTYPE html>
			<html><head><meta charset="utf-8"><style>
			@page { size: A4; margin: 2cm; }
			body { margin: 0; }
			img { display: block; max-width: 100%; height: auto; }
			</style></head><body><img src="red.png" alt="A" width="\(width)"></body></html>
			""".write(to: input, atomically: true, encoding: .utf8)
			let command = try PDF.parse([input.path, "-o", output.path, "--engine", engine])
			try await command.run()
		}
	}

	/// Runs `render` beside a red 200 × 100 pixel `red.png` and returns the painted width.
	private func withImageDirectory(_ render: (_ directory: URL, _ output: URL) async throws -> Void) async throws -> Double {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		try writeRedPNG(to: directory.appendingPathComponent("red.png"))
		let output = directory.appendingPathComponent("image.pdf")
		try await render(directory, output)
		let document = try #require(PDFDocument(data: Data(contentsOf: output)))
		try #require(document.pageCount == 1)
		return try paintedWidth(on: #require(document.page(at: 0)))
	}

	private func writeRedPNG(to url: URL) throws {
		let context = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 800,
		                                    space: CGColorSpaceCreateDeviceRGB(),
		                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
		context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
		let image = try #require(context.makeImage())
		let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
		CGImageDestinationAddImage(destination, image, nil)
		try #require(CGImageDestinationFinalize(destination))
	}

	/// The width of the red pixels, drawn at four bitmap pixels to the point.
	private func paintedWidth(on page: PDFPage) throws -> Double {
		let scale = 4
		let reference = try #require(page.pageRef)
		let bounds = page.bounds(for: .mediaBox)
		let width = Int(bounds.width.rounded(.up)) * scale
		let height = Int(bounds.height.rounded(.up)) * scale
		let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
		                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
		                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
		context.drawPDFPage(reference)
		let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
		var left = width, right = -1
		for y in 0..<height {
			for x in 0..<width {
				let offset = (y * width + x) * 4
				// Half covered or more, whatever the colour space made of the red.
				if bytes[offset + 3] > 127 && bytes[offset] > 150 && bytes[offset + 1] < 100 && bytes[offset + 2] < 100 {
					left = min(left, x)
					right = max(right, x)
				}
			}
		}
		try #require(right >= left, "no red image was painted")
		return Double(right - left + 1) / Double(scale)
	}
}
#endif
