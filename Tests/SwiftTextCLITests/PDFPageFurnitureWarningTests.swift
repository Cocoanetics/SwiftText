#if os(macOS)
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import SwiftTextCLI
@testable import SwiftTextHTML

@Suite("WebKit page furniture warnings")
@MainActor
struct PDFPageFurnitureWarningTests {
	@Test("Omissions warn once across pages and edges", arguments: [(0.0, 0.0), (0, 56), (56, 0), (56, 56)])
	func omissionWarning(top: Double, bottom: Double) throws {
		var warnings: [String] = []
		let margins = Array(repeating: PDFPageMargins(top: top, right: 56, bottom: bottom, left: 56), count: 3)
		let data = try PDFPageFurniture.add(to: blankPDF(), pageNumbers: true, title: "Running head", margins: margins,
		                                   headings: [], warningHandler: { warnings.append($0) })
		let document = try #require(PDFDocument(data: data))
		#expect(warnings.count == (top >= 14 && bottom >= 14 ? 0 : 1))
		if let warning = warnings.first {
			#expect(warning.contains("Headers or footers were omitted"))
			#expect(warning.contains("@page top/bottom margins"))
		}
		#expect(document.findString("Running head", withOptions: []).count == (top >= 14 ? 3 : 0))
		for index in 0..<3 {
			let page = try #require(document.page(at: index))
			#expect((page.string ?? "").contains(String(index + 1)) == (bottom >= 14))
		}
	}

	@Test("Blank pages and disabled furniture do not report omissions", arguments: [false, true])
	func noUnrequestedWarning(enabled: Bool) throws {
		var warnings: [String] = []
		let margins = Array(repeating: PDFPageMargins(top: 0, right: 0, bottom: 0, left: 0), count: 3)
		_ = try PDFPageFurniture.add(to: blankPDF(), pageNumbers: enabled, title: enabled ? "Running head" : nil, margins: margins,
		                            headings: [], blankPages: enabled ? [0, 1, 2] : [], warningHandler: { warnings.append($0) })
		#expect(warnings.isEmpty)
	}

	private func blankPDF() throws -> Data {
		let data = NSMutableData()
		var box = CGRect(x: 0, y: 0, width: 595, height: 842)
		let consumer = try #require(CGDataConsumer(data: data))
		let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
		for _ in 0..<3 {
			context.beginPDFPage(nil)
			context.endPDFPage()
		}
		context.closePDF()
		return data as Data
	}
}
#endif
