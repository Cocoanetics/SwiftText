#if os(macOS)
import AppKit
import PDFKit
import SwiftTextHTML
import SwiftTextRender

/// Stamps searchable text and writes the outline after WebKit has settled the page
/// count. Links are rebuilt because drawing a CGPDFPage copies content, not annotations.
enum PDFPageFurniture {
	static func add(to data: Data, pageNumbers: Bool, title: String?, margins: [PDFPageMargins], typography: MarginBoxTypography = MarginBoxTypography(),
	                pageNames: [String?] = [], mirrored: Bool = false, numberFromChapter: Bool = false,
	                headings: [PDFChapterHeading], titleSection: (start: PDFChapterHeading, end: PDFChapterHeading?)? = nil,
	                outline: [PDFOutlineBuilder.Entry] = [], blankPages: Set<Int> = [], warningHandler: ((String) -> Void)? = nil) throws -> Data {
		guard pageNumbers || title != nil || !outline.isEmpty else { return data }
		guard let source = PDFDocument(data: data) else { throw WebKitBrowserError.printFailed }
		let locator = PDFTextLocator(document: source)
		var chapters: [Int: String] = [:]
		// A part's page is like a chapter opener, but never has a running head.
		var partPages: Set<Int> = []
		for heading in headings {
			guard let found = locator.locate(heading.searchText, occurrence: heading.occurrence) else { continue }
			// When several chapters start on one page, the last one is current.
			chapters[found.pageIndex] = heading.title
			if heading.isPart { partPages.insert(found.pageIndex) }
		}
		// The generated title section may span several pages, or follow a page the
		// authored CSS inserted, so its range comes from where it actually lands.
		func page(of heading: PDFChapterHeading) -> Int? {
			locator.locate(heading.searchText, occurrence: heading.occurrence)?.pageIndex
		}
		var bare = 0..<0
		if let titleSection, let start = page(of: titleSection.start) {
			// Nothing after the title section means it runs to the end; a successor
			// that cannot be located must not blank the whole document.
			let end = titleSection.end.map { page(of: $0) ?? start + 1 } ?? source.pageCount
			bare = start..<max(start + 1, end)
		}
		let output = NSMutableData()
		guard let consumer = CGDataConsumer(data: output), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
			throw WebKitBrowserError.printFailed
		}
		let links = internalLinks(in: source)
		// Pages before the first located chapter get no running head; if no chapter could be located, the title alone is drawn.
		let firstChapter = chapters.keys.filter { !bare.contains($0) }.min() ?? 0
		var chapter = ""
		var omittedFurniture = false
		for index in 0..<source.pageCount {
			guard let page = source.page(at: index), let reference = page.pageRef else { throw WebKitBrowserError.printFailed }
			guard margins.indices.contains(index) else { throw WebKitBrowserError.printFailed }
			let margin = margins[index]
			var bounds = page.bounds(for: .mediaBox)
			context.beginPage(mediaBox: &bounds)
			context.saveGState()
			context.drawPDFPage(reference)
			context.restoreGState()
			for annotation in page.annotations {
				if let url = annotation.url { context.setURL(url as CFURL, for: annotation.bounds) }
			}
			for link in links {
				if link.targetPage == index { context.addDestination(link.name as CFString, at: link.point) }
				if link.sourcePage == index { context.setDestination(link.name as CFString, for: link.bounds) }
			}
			// The title section's own heading is not a chapter: pages before the first real one get no running head.
			if !bare.contains(index) { chapter = chapters[index] ?? chapter }
			NSGraphicsContext.saveGraphicsState()
			NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
			// Blank pages inserted for a left/right chapter start are counted but carry no furniture.
			let furnished = !bare.contains(index) && !blankPages.contains(index)
			// Pages are counted from one, so even indices are the right (odd) pages.
			let isLeft = !index.isMultiple(of: 2)
			let drawsNumber = pageNumbers && furnished && (!numberFromChapter || index >= firstChapter)
			let drawsHead = title != nil && furnished && index >= firstChapter && !partPages.contains(index) && !(mirrored && chapters[index] != nil)
			let pageName = pageNames.indices.contains(index) ? pageNames[index] : nil
			func stamp(_ text: String, _ area: MarginBoxArea, x: CGFloat, width: CGFloat, alignment: NSTextAlignment) {
				let strip = area.isTop ? CGRect(x: x, y: bounds.maxY - margin.top, width: width, height: margin.top)
					: CGRect(x: x, y: bounds.minY, width: width, height: margin.bottom)
				let style = typography.style(for: area, pageIndex: index, pageName: pageName)
				if !draw(text, in: strip, style: style, alignment: alignment) { omittedFurniture = true }
			}
			let contentWidth = bounds.width - margin.left - margin.right
			if drawsNumber {
				let number = String(index + 1 - (numberFromChapter ? firstChapter : 0))
				let area: MarginBoxArea = mirrored ? (isLeft ? .bottomLeft : .bottomRight) : .bottomCenter
				let alignment: NSTextAlignment = mirrored ? (isLeft ? .left : .right) : .center
				stamp(number, area, x: bounds.minX + margin.left, width: contentWidth, alignment: alignment)
			}
			if let title, drawsHead {
				let width = max(0, (contentWidth - 24) / 2)
				if !mirrored || isLeft {
					stamp(title, .topLeft, x: bounds.minX + margin.left, width: width, alignment: .left)
				}
				if !mirrored || !isLeft {
					stamp(chapter, .topRight, x: bounds.maxX - margin.right - width, width: width, alignment: .right)
				}
			}
			NSGraphicsContext.restoreGraphicsState()
			context.endPage()
		}
		if omittedFurniture {
			warningHandler?("Headers or footers were omitted because the page margins are too small for their font height. "
				+ "Increase the @page top/bottom margins or reduce the margin-box font size.")
		}
		// PDFKit drops an `outlineRoot` set on a document read from data when writing it
		// out, but keeps an outline already in the file, so it is written here.
		if let dictionary = PDFOutlineBuilder.dictionary(for: outline) { CGPDFContextSetOutline(context, dictionary) }
		context.closePDF()
		guard let result = PDFDocument(data: output as Data) else { throw WebKitBrowserError.printFailed }
		result.documentAttributes = source.documentAttributes
		guard let resultData = result.dataRepresentation() else { throw WebKitBrowserError.printFailed }
		return resultData
	}

	/// The text box of furniture in the default font and size.
	private static let defaultHeight: CGFloat = 14

	/// Draws one line centered in the height of `strip`, or returns `false` when it is too tall for it.
	private static func draw(_ text: String, in strip: CGRect, style: MarginBoxTypography.Style, alignment: NSTextAlignment) -> Bool {
		// Nothing to draw is nothing omitted, such as the chapter of a book without headings.
		guard !text.isEmpty, style.pointSize > 0 else { return true }
		let paragraph = NSMutableParagraphStyle()
		paragraph.alignment = alignment
		paragraph.lineBreakMode = .byTruncatingTail
		let color = style.color.map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha) } ?? .darkGray
		let line = NSAttributedString(string: text, attributes: [.font: font(for: style), .foregroundColor: color, .paragraphStyle: paragraph])
		// Measured from the text itself, as a fallback font may be taller than the requested one.
		let isDefaultFont = style.families.isEmpty && style.pointSize == MarginBoxTypography.Style().pointSize
		let height = isDefaultFont ? defaultHeight : line.size().height.rounded(.up)
		guard height <= strip.height else { return false }
		line.draw(in: CGRect(x: strip.minX, y: strip.minY + (strip.height - height) / 2, width: strip.width, height: height))
		return true
	}

	/// The first installed family of the style's list, or the system font.
	private static func font(for style: MarginBoxTypography.Style) -> NSFont {
		let manager = NSFontManager.shared
		let bold: NSFontTraitMask = style.isBold ? .boldFontMask : []
		let traits = style.isItalic ? bold.union(.italicFontMask) : bold
		var system: NSFont { NSFont.systemFont(ofSize: style.pointSize, weight: style.isBold ? .bold : .regular) }
		for name in style.families {
			let family: String
			switch name.lowercased() {
			case "serif": family = "Times New Roman"
			case "sans-serif": family = "Helvetica"
			case "monospace": family = "Courier New"
			case "system-ui", "ui-sans-serif", "-apple-system", "blinkmacsystemfont":
				return style.isItalic ? manager.convert(system, toHaveTrait: .italicFontMask) : system
			default:
				// CSS family names are case-insensitive.
				guard let installed = manager.availableFontFamilies.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { continue }
				family = installed
			}
			// A family without the slant or weight is still the one asked for.
			for candidate in [traits, bold, []] {
				if let font = manager.font(withFamily: family, traits: candidate, weight: style.isBold ? 9 : 5, size: style.pointSize) { return font }
			}
		}
		return style.isItalic ? manager.convert(system, toHaveTrait: .italicFontMask) : system
	}

	private struct InternalLink {
		let name: String
		let sourcePage: Int
		let bounds: CGRect
		let targetPage: Int
		let point: CGPoint
	}

	private static func internalLinks(in source: PDFDocument) -> [InternalLink] {
		var links: [InternalLink] = []
		for index in 0..<source.pageCount {
			guard let page = source.page(at: index) else { continue }
			for annotation in page.annotations {
				guard let destination = (annotation.action as? PDFActionGoTo)?.destination ?? annotation.destination,
				      let target = destination.page else { continue }
				links.append(InternalLink(name: "SwiftText-link-\(links.count)", sourcePage: index, bounds: annotation.bounds,
				                          targetPage: source.index(for: target), point: destination.point))
			}
		}
		return links
	}
}

/// The PDF outline (bookmarks) for the webkit engine: every heading, nested by
/// level, as the swift engine writes it.
enum PDFOutlineBuilder {
	struct Entry {
		let level: Int
		let title: String
		let page: Int
		let point: CGPoint
	}

	/// Locates each heading in `data` — the PDF as WebKit printed it, before page
	/// furniture repeats chapter titles in the header. Headings not found are left out.
	static func entries(for headings: [PDFOutlineHeading], in data: Data) -> [Entry] {
		guard !headings.isEmpty, let document = PDFDocument(data: data) else { return [] }
		let locator = PDFTextLocator(document: document)
		return headings.compactMap { heading in
			guard let found = locator.locate(heading.searchText, occurrence: heading.occurrence) else { return nil }
			return Entry(level: heading.level, title: heading.title, page: found.pageIndex, point: CGPoint(x: 0, y: found.bounds.maxY + 4))
		}
	}

	/// The Core Graphics outline: each entry nested under the last one of a higher
	/// level, opening its page at the heading.
	static func dictionary(for entries: [Entry]) -> CFDictionary? {
		guard !entries.isEmpty else { return nil }
		// Children are gathered per entry first, as the dictionaries are values.
		var children: [[Int]] = Array(repeating: [], count: entries.count)
		var roots: [Int] = []
		var stack: [Int] = []
		for (position, entry) in entries.enumerated() {
			while let top = stack.last, entries[top].level >= entry.level { stack.removeLast() }
			if let parent = stack.last { children[parent].append(position) } else { roots.append(position) }
			stack.append(position)
		}
		func item(_ position: Int) -> [String: Any] {
			let entry = entries[position]
			var node: [String: Any] = [kCGPDFOutlineTitle as String: entry.title,
			                           kCGPDFOutlineDestination as String: entry.page + 1,
			                           kCGPDFOutlineDestinationRect as String: CGRect(origin: entry.point, size: .zero).dictionaryRepresentation]
			if !children[position].isEmpty { node[kCGPDFOutlineChildren as String] = children[position].map(item) }
			return node
		}
		return [kCGPDFOutlineChildren as String: roots.map(item)] as CFDictionary
	}
}
#endif
