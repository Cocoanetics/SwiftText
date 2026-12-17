//  PageMarginBoxFitTests.swift
//  SwiftTextRenderTests

import Foundation
import Testing
@testable import SwiftTextRender

@Suite("Page margin box fit")
struct PageMarginBoxFitTests {
	@Test("Each edge omits only furniture too tall for its authored margin",
	      arguments: [(0, 0), (1, 1), (0, 32), (32, 0), (32, 32)], [12, 80])
	func verticalFit(margins: (top: Int, bottom: Int), fontSize: Int) async throws {
		let css = """
		@page {
		    margin: \(margins.top)px 20px \(margins.bottom)px;
		    @top-center { content: "HEADER"; font-family: sans-serif; font-size: \(fontSize)px; }
		    @bottom-center { content: "FOOTER"; font-family: sans-serif; font-size: \(fontSize)px; }
		}
		"""
		let data = try await HTMLRenderer.renderPDF(html: "<p>Body</p>", css: [css],
		                                            options: RenderOptions(compressStreams: false, imageLoader: nil))
		// Check emitted drawing operators: text extraction alone can conceal
		// glyphs that were drawn outside the media box.
		let operators = String(decoding: data, as: UTF8.self)
		#expect(operators.contains("(HEADER) Tj") == (margins.top == 32 && fontSize == 12))
		#expect(operators.contains("(FOOTER) Tj") == (margins.bottom == 32 && fontSize == 12))
		#expect(operators.contains("(Body) Tj"))
	}
}
