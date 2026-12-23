#if os(macOS)
import CoreGraphics
import Foundation
import PDFKit

/// Moves each page's content sideways, which is how `@page :left` and `:right`
/// margins reach a PDF whose pages WebKit laid out against a single set of margins.
enum PDFPageShift {
	/// Redraws every page translated by `shift(pageIndex)` points, keeping its links,
	/// web and internal (moved along), and its size. Returns `data` untouched when no page moves.
	static func apply(to data: Data, shift: (Int) -> Double) -> Data {
		guard let document = PDFDocument(data: data), (0 ..< document.pageCount).contains(where: { shift($0) != 0 }),
		      let provider = CGDataProvider(data: data as CFData), let source = CGPDFDocument(provider) else { return data }
		let output = NSMutableData()
		guard let consumer = CGDataConsumer(data: output), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { return data }
		let links = internalLinks(in: document)
		for index in 0 ..< document.pageCount {
			guard let page = document.page(at: index), let reference = source.page(at: index + 1) else { continue }
			var bounds = page.bounds(for: .mediaBox)
			let dx = shift(index)
			context.beginPage(mediaBox: &bounds)
			context.saveGState()
			context.translateBy(x: dx, y: 0)
			context.drawPDFPage(reference)
			context.restoreGState()
			for annotation in page.annotations {
				var box = annotation.bounds
				box.origin.x += dx
				if let url = annotation.url { context.setURL(url as CFURL, for: box) }
			}
			for link in links {
				if link.targetPage == index {
					context.addDestination(link.name as CFString, at: CGPoint(x: link.point.x + dx, y: link.point.y))
				}
				if link.sourcePage == index { context.setDestination(link.name as CFString, for: link.bounds.offsetBy(dx: dx, dy: 0)) }
			}
			context.endPage()
		}
		context.closePDF()
		return output as Data
	}

	private struct InternalLink {
		let name: String
		let sourcePage: Int
		let bounds: CGRect
		let targetPage: Int
		let point: CGPoint
	}

	/// The links WebKit already wrote as jumps inside the document; redrawing a page drops them.
	private static func internalLinks(in document: PDFDocument) -> [InternalLink] {
		var links: [InternalLink] = []
		for index in 0 ..< document.pageCount {
			for annotation in document.page(at: index)?.annotations ?? [] {
				guard let destination = (annotation.action as? PDFActionGoTo)?.destination ?? annotation.destination,
				      let target = destination.page else { continue }
				var point = destination.point
				// "Unspecified" is a huge number, which must not be shifted or written out.
				if point.x == kPDFDestinationUnspecifiedValue { point.x = 0 }
				if point.y == kPDFDestinationUnspecifiedValue { point.y = target.bounds(for: .mediaBox).maxY }
				links.append(InternalLink(name: "SwiftText-shift-\(links.count)", sourcePage: index, bounds: annotation.bounds,
				                          targetPage: document.index(for: target), point: point))
			}
		}
		return links
	}
}
#endif
