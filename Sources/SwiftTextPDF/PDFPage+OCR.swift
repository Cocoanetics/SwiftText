//
//  PDFPage+OCR.swift
//  SwiftTextPDF
//
//  Created by Oliver Drobnik on 05.12.24.
//

import Foundation
import ImageIO
import PDFKit
import SwiftTextOCR
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif
#if canImport(Vision)
import Vision
#endif

/// Recursive so a caller that redirects fd 2 itself (the tests) can hold it
/// around a nested `withStderrSilenced`.
let stderrRedirectLock = NSRecursiveLock()

/// One of PDFKit's debug lines: an os_log-style timestamp and process tag (the name may contain spaces), then
/// `attributedStringScaled <name>: <value>`. Matching the whole shape (not just
/// the token) removes only that text, so a partial write from another thread
/// glued onto the front of it, or an application line that merely mentions the
/// token, is kept.
private let pdfKitDebugLine =
	#"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+ [^\n\[]+\[\d+:\d+\] attributedStringScaled [^\n]*\n?"#

/// Runs `body` with file descriptor 2 pointed at a scratch file, then forwards
/// everything written meanwhile except PDFKit's `attributedStringScaled …` debug
/// lines, which it prints straight to stderr and which would otherwise leak into
/// every text-layer extraction.
///
/// Fd 2 is process-wide, so other threads writing to stderr during `body` land in
/// the scratch file too. They are not lost: their bytes are forwarded to the real
/// stderr afterwards, only delayed until `body` returns (and ordered after it).
/// Only the PDFKit diagnostic text itself is dropped.
func withStderrSilenced<T>(_ body: () -> T) -> T {
	// Overlapping calls must not save an already-redirected fd.
	stderrRedirectLock.lock()
	defer { stderrRedirectLock.unlock() }
	fflush(stderr)
	guard let scratch = tmpfile() else { return body() }
	let saved = dup(STDERR_FILENO)
	guard saved >= 0 else {
		fclose(scratch)
		return body()
	}
	dup2(fileno(scratch), STDERR_FILENO)
	let result = body()
	fflush(stderr)
	dup2(saved, STDERR_FILENO)
	close(saved)

	rewind(scratch)
	var captured = Data()
	var buffer = [UInt8](repeating: 0, count: 4096)
	while true {
		let count = fread(&buffer, 1, buffer.count, scratch)
		if count == 0 { break }
		captured.append(buffer, count: count)
	}
	fclose(scratch)

	// Latin-1 maps every byte to one character, so the round trip is lossless.
	let text = String(data: captured, encoding: .isoLatin1) ?? ""
	let filtered = text.replacingOccurrences(of: pdfKitDebugLine, with: "", options: .regularExpression)
	let forwarded = filtered.data(using: .isoLatin1) ?? captured
	if !forwarded.isEmpty {
		forwarded.withUnsafeBytes { raw in
			var offset = 0
			while offset < raw.count {
				let written = write(STDERR_FILENO, raw.baseAddress! + offset, raw.count - offset)
				if written <= 0 { break }
				offset += written
			}
		}
	}
	return result
}

extension PDFPage {
	/// Renders the PDF page into a bitmap image at the specified DPI and returns the created CGImage with the page's logical size.
	@available(iOS 13.0, tvOS 13.0, macOS 10.15, visionOS 1.0, *)
	public func renderedPageImage(dpi: CGFloat = 300) throws -> (CGImage, CGSize) {
		let pageBounds = self.bounds(for: .mediaBox)
		let scale = dpi / 72.0 // PDF default resolution is 72 DPI
		let targetSize = CGSize(width: pageBounds.width * scale, height: pageBounds.height * scale)

		let colorSpace = CGColorSpaceCreateDeviceRGB()
		guard let context = CGContext(
			data: nil,
			width: Int(targetSize.width),
			height: Int(targetSize.height),
			bitsPerComponent: 8,
			bytesPerRow: 0,
			space: colorSpace,
			bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
		) else {
			throw OCRError.failedToCreateContext
		}

		context.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
		context.fill(CGRect(origin: .zero, size: targetSize))
		context.scaleBy(x: scale, y: scale)
		draw(with: .mediaBox, to: context)

		guard let cgImage = context.makeImage() else {
			throw OCRError.failedToCreateCGImage
		}

		return (cgImage, targetSize)
	}

	/**
	 Extracts all text lines from the PDF page as `TextLine` objects. Each `TextLine` represents a logical line of text, preserving vertical alignment and reading order.
	 
	 - Returns: An array of `TextLine` objects representing recognized text lines from the page.
	 - Discussion:
	   This method first attempts to extract text using the PDFKit text selection mechanism. If no selectable text is found, it falls back to OCR using Apple's Vision framework.

	   Recognition failures are logged to standard error and reported as an empty
	   result. Call ``textLinesThrowing(forceOCR:dpi:languages:)`` to receive Vision's error instead.
	 */
	public func textLines(forceOCR: Bool = false, dpi: CGFloat = 300, languages: [String] = []) -> [TextLine] {
		do {
			return try textLinesThrowing(forceOCR: forceOCR, dpi: dpi, languages: languages)
		} catch {
			logTextRecognitionFailure(error)
			return []
		}
	}

	/**
	 Extracts all text lines from the PDF page as `TextLine` objects.

	 - Throws: An `OCRError` if rendering or text recognition fails. A page on which nothing is recognised returns an empty array.
	 - Discussion:
	   This method first attempts to extract text using the PDFKit text selection mechanism. If no selectable text is found, it falls back to OCR using Apple's Vision framework.
	 */
	public func textLinesThrowing(forceOCR: Bool = false, dpi: CGFloat = 300, languages: [String] = []) throws -> [TextLine] {
		if forceOCR {
			// Ignore the text layer: a scanner's own layer can be worse than a fresh pass.
			if #available(iOS 13.0, tvOS 13.0, macOS 10.15, visionOS 1.0, *) {
				return try performOCR(dpi: dpi, languages: languages) ?? []
			}
			return []
		}

		if let selectionLines = textLinesFromSelections(), !selectionLines.isEmpty {
			return selectionLines
		}

		return try textLinesFromOCR(dpi: dpi, languages: languages) ?? []
	}

	#if canImport(Vision)
	@available(iOS 13.0, tvOS 13.0, macOS 10.15, visionOS 1.0, *)
	package func textLinesThrowing(
		forceOCR: Bool = false,
		dpi: CGFloat = 300,
		languages: [String] = [],
		recognizer: some TextRecognizing
	) throws -> [TextLine] {
		if forceOCR {
			return try performOCR(dpi: dpi, languages: languages, recognizer: recognizer)
		}

		if let selectionLines = textLinesFromSelections(), !selectionLines.isEmpty {
			return selectionLines
		}

		return try performOCR(dpi: dpi, languages: languages, recognizer: recognizer)
	}
	#endif

	public func textLinesFromSelections() -> [TextLine]? {
		let pageBounds = bounds(for: .mediaBox)
		let pageHeight = pageBounds.height
		guard let pageSelection = selection(for: pageBounds) else {
			return nil
		}

		let selectionsByLine = pageSelection.selectionsByLine()
		guard !selectionsByLine.isEmpty else { return nil }

		// The page's attributed string is indexed like `string`, so a fragment's
		// range in one addresses the fonts in the other. That is where a text
		// layer keeps the emphasis and heading sizes the plain string drops.
		let attributed = withStderrSilenced { attributedString }

		var fragments = [TextFragment]()

		for lineSelection in selectionsByLine {
			fragments.append(contentsOf: selectionFragments(
				from: lineSelection, pageHeight: pageHeight, attributed: attributed))
		}

		return fragments.isEmpty ? nil : fragments.assembledLines(splitVerticalFragments: true)
	}

	func textLinesFromOCR(dpi: CGFloat = 300, languages: [String] = []) throws -> [TextLine]? {
		if #available(iOS 13.0, tvOS 13.0, macOS 10.15, visionOS 1.0, *) {
			return try performOCR(dpi: dpi, languages: languages)
		}

		return nil
	}

	/**
	 Performs OCR (Optical Character Recognition) on the current PDF page.
	 
	 - Returns: An array of `TextLine` objects representing the recognized text lines on the page.
	 - Throws: An `OCRError` if rendering, OCR processing, or text recognition fails.
	 - Discussion:
	 This method renders the PDF page at a high resolution (300 DPI) and uses Apple's Vision framework to recognize text within the rendered image. The recognized text is then organized into lines, preserving the relative positioning.
	 
	 The coordinate system is adjusted to match the PDF's coordinate system, ensuring accurate mapping of recognized text to the PDF page.
	 
	 - Note: This method requires iOS 13.0+, tvOS 13.0+, or macOS 10.15+. On earlier versions, this method will not be available.
	 
	 Example:
	 ```swift
	 do {
	 if let ocrLines = try page.performOCR() {
	 for line in ocrLines {
	 print(line.combinedText)
	 }
	 }
	 } catch {
	 print("OCR failed: \(error)")
	 }
	 ```
	 */
	@available(iOS 13.0, tvOS 13.0, macOS 10.15, visionOS 1.0, *)
	public func performOCR(dpi: CGFloat = 300, languages: [String] = []) throws -> [TextLine]? {
		let pageBounds = self.bounds(for: .mediaBox)
		let (cgImage, _) = try renderedPageImage(dpi: dpi)
		return try cgImage.performOCR(imageSize: pageBounds.size, languages: languages)
	}

	#if canImport(Vision)
	@available(iOS 13.0, tvOS 13.0, macOS 10.15, visionOS 1.0, *)
	package func performOCR(
		dpi: CGFloat = 300,
		languages: [String] = [],
		recognizer: some TextRecognizing
	) throws -> [TextLine] {
		let pageBounds = self.bounds(for: .mediaBox)
		let (cgImage, _) = try renderedPageImage(dpi: dpi)
		return try cgImage.performOCR(imageSize: pageBounds.size, languages: languages, recognizer: recognizer)
	}
	#endif

	/// How a font found in a page's text layer is set.
	///
	/// A font's family carries what CSS splits across `font-weight` and
	/// `font-style` — `Helvetica-Bold` is one family member, not Helvetica with
	/// a weight — so the traits are read from the font rather than parsed out of
	/// its name.
	static func textStyle(from value: Any?) -> TextStyle? {
		#if canImport(AppKit)
		guard let font = value as? NSFont else { return nil }
		return textStyle(of: font as CTFont)
		#elseif canImport(UIKit)
		guard let font = value as? UIFont else { return nil }
		let traits = font.fontDescriptor.symbolicTraits
		return TextStyle(
			fontSize: font.pointSize,
			isBold: traits.contains(.traitBold),
			isItalic: traits.contains(.traitItalic),
			isMonospaced: traits.contains(.traitMonoSpace))
		#else
		return nil
		#endif
	}

	#if canImport(AppKit)
	/// Reads the style from the font's own CoreText traits.
	///
	/// `NSFontManager.traits(of:)` resolves the font again by its PostScript
	/// name, which for the system font is a private `.SFNS-…` name CoreText
	/// refuses (logging a note and substituting Times New Roman). The traits of
	/// the font object itself need no lookup.
	static func textStyle(of font: CTFont) -> TextStyle {
		let traits = CTFontGetSymbolicTraits(font)
		return TextStyle(
			fontSize: CTFontGetSize(font),
			isBold: traits.contains(.traitBold),
			isItalic: traits.contains(.traitItalic),
			isMonospaced: traits.contains(.traitMonoSpace))
	}
	#endif

	/// The style runs covering `range` of the page's attributed string.
	///
	/// A font's family carries what CSS splits across `font-weight` and
	/// `font-style`, so the traits are read through the font descriptor rather
	/// than guessed from the PostScript name.
	private func styleRuns(in range: NSRange, of attributed: NSAttributedString?) -> [StyleRun] {
		guard let attributed, range.length > 0,
		      NSMaxRange(range) <= attributed.length else { return [] }
		let source = attributed.string as NSString
		var runs: [StyleRun] = []
		attributed.enumerateAttribute(.font, in: range) { value, runRange, _ in
			runs.append(StyleRun(
				text: source.substring(with: runRange),
				style: Self.textStyle(from: value)))
		}
		return runs.coalesced()
	}

	private func selectionFragments(
		from lineSelection: PDFSelection,
		pageHeight: CGFloat,
		attributed: NSAttributedString? = nil
	) -> [TextFragment] {
		guard let pageString = string, !pageString.isEmpty else {
			return fragmentsFromFallbackSelection(lineSelection, pageHeight: pageHeight)
		}

		let nsString = pageString as NSString
		let rangeCount = lineSelection.numberOfTextRanges(on: self)
		guard rangeCount > 0 else {
			return fragmentsFromFallbackSelection(lineSelection, pageHeight: pageHeight)
		}

		let lineBounds = flippedRect(from: lineSelection.bounds(for: self), pageHeight: pageHeight)
		var fragments = [TextFragment]()

		for rangeIndex in 0..<rangeCount {
			let nsRange = lineSelection.range(at: rangeIndex, on: self)
			fragments.append(
				contentsOf: selectionFragments(
					in: nsRange,
					from: nsString,
					pageHeight: pageHeight,
					lineBounds: lineBounds,
					attributed: attributed
				)
			)
		}

		if fragments.isEmpty {
			return fragmentsFromFallbackSelection(lineSelection, pageHeight: pageHeight)
		}

		return fragments
	}

	private func selectionFragments(
		in range: NSRange,
		from sourceString: NSString,
		pageHeight: CGFloat,
		lineBounds: CGRect,
		attributed: NSAttributedString? = nil
	) -> [TextFragment] {
		guard range.length > 0 else { return [] }

		var result = [TextFragment]()
		let upperBound = range.location + range.length
		var currentStart: Int?
		var currentLength = 0
		var currentBounds = CGRect.null
		var previousCharacterBounds: CGRect?
		var hadWhitespaceGap = false

		func flushCurrent() {
			guard let start = currentStart, currentLength > 0 else { return }
			let fragmentRange = NSRange(location: start, length: currentLength)
			let rawText = sourceString.substring(with: fragmentRange)
			let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty else {
				currentStart = nil
				currentLength = 0
				currentBounds = .null
				return
			}

			guard !currentBounds.isNull else {
				currentStart = nil
				currentLength = 0
				currentBounds = .null
				return
			}

			let flipped = flippedRect(from: currentBounds, pageHeight: pageHeight)
			let aligned = alignedRect(flipped, to: lineBounds)
			// `trimmed` dropped whitespace from both ends of the raw text, so the
			// runs are read from the range that is actually kept.
			let leading = rawText.prefix { $0.isWhitespace }.utf16.count
			let trimmedRange = NSRange(location: start + leading, length: trimmed.utf16.count)
			result.append(TextFragment(
				bounds: aligned,
				string: trimmed,
				styleRuns: styleRuns(in: trimmedRange, of: attributed)))
			currentStart = nil
			currentLength = 0
			currentBounds = .null
		}

		var index = range.location
		while index < upperBound {
			let charCode = sourceString.character(at: index)
			let scalar = UnicodeScalar(charCode)
			let isWhitespace = scalar.map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false

			if currentStart == nil {
				if isWhitespace {
					index += 1
					continue
				}
				currentStart = index
				currentBounds = .null
				currentLength = 0
			}

			let bounds = resolvedBoundsForCharacter(at: index)
			let hasBounds = !(bounds.isNull || bounds.isEmpty)

			if !isWhitespace, hasBounds {
				if let previous = previousCharacterBounds,
				   hadWhitespaceGap,
				   shouldSplit(after: previous, before: bounds) {
					flushCurrent()
					previousCharacterBounds = nil
					hadWhitespaceGap = false
					currentStart = index
					currentBounds = .null
					currentLength = 0
				}

				hadWhitespaceGap = false
				currentBounds = currentBounds.isNull ? bounds : currentBounds.union(bounds)
				previousCharacterBounds = bounds
			} else if isWhitespace {
				hadWhitespaceGap = true
			}

			currentLength += 1
			index += 1
		}

		flushCurrent()
		return result
	}

	private func fragmentsFromFallbackSelection(_ selection: PDFSelection, pageHeight: CGFloat) -> [TextFragment] {
		guard
			let rawString = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
			!rawString.isEmpty
		else {
			return []
		}

		let bounds = flippedRect(from: selection.bounds(for: self), pageHeight: pageHeight)
		return [TextFragment(bounds: bounds, string: rawString)]
	}

	private func flippedRect(from rect: CGRect, pageHeight: CGFloat) -> CGRect {
		return CGRect(
			x: rect.minX,
			y: pageHeight - rect.maxY,
			width: rect.width,
			height: rect.height
		)
	}

	private func shouldSplit(after previous: CGRect, before current: CGRect) -> Bool {
		let medianHeight = max((previous.height + current.height) / 2.0, 1)
		let widthLimit = max(medianHeight * 3, 12)
		let effectivePreviousWidth = min(previous.width, widthLimit)
		let effectiveCurrentWidth = min(current.width, widthLimit)
		let medianWidth = max((effectivePreviousWidth + effectiveCurrentWidth) / 2.0, 1)
		let gapThreshold = max(medianWidth * 1.5, medianHeight * 0.6, 4)

		let adjustedPreviousMaxX = previous.minX + effectivePreviousWidth
		let gap = current.minX - adjustedPreviousMaxX
		return gap > gapThreshold
	}

	private func resolvedBoundsForCharacter(at index: Int) -> CGRect {
		guard index >= 0 else { return .null }
		let range = NSRange(location: index, length: 1)
		if let selection = selection(for: range) {
			let bounds = selection.bounds(for: self)
			if !bounds.isNull && !bounds.isEmpty {
				return bounds
			}
		}
		return characterBounds(at: index)
	}

	private func alignedRect(_ rect: CGRect, to lineBounds: CGRect) -> CGRect {
		let deltaY = lineBounds.midY - rect.midY
		return CGRect(
			x: rect.minX,
			y: rect.minY + deltaY,
			width: rect.width,
			height: rect.height
		)
	}
}
