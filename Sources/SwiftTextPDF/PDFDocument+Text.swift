//
//  PDFDocument+Text.swift
//  SwiftTextPDF
//
//  Created by Oliver Drobnik on 29.11.24.
//

import PDFKit
import SwiftTextOCR
#if canImport(Vision)
import Vision
#endif

public extension PDFDocument {
	/**
	 Extracts all text lines from the PDF document as `TextLine` objects. Each `TextLine` represents a logical line of text, preserving vertical alignment and reading order.
	 
	 - Returns: An array of `TextLine` objects representing recognized text lines from the entire document.
	 - Discussion:
	   This method processes each page, first attempting to extract text using the PDFKit text selection mechanism. If no selectable text is found, it falls back to OCR using Apple's Vision framework.
	 */
	func textLines(forceOCR: Bool = false, dpi: CGFloat = 300, languages: [String] = []) -> [TextLine] {
		var allLines = [TextLine]()

		for pageIndex in 0..<self.pageCount {
			guard let page = self.page(at: pageIndex) else { continue }
			do {
				allLines.append(contentsOf: try page.textLinesThrowing(forceOCR: forceOCR, dpi: dpi, languages: languages))
			} catch {
				logTextRecognitionFailure(OCRError.failedOnPage(page: pageIndex + 1, error))
			}
		}

		return allLines
	}

	/**
	 Extracts all text lines from the PDF document as `TextLine` objects.

	 - Throws: An `OCRError` if text recognition fails. The error names the 1-based page. A page on which nothing is recognised contributes no lines.
	 - Discussion:
	   This method processes each page, first attempting to extract text using the PDFKit text selection mechanism. If no selectable text is found, it falls back to OCR using Apple's Vision framework.
	 */
	func textLinesThrowing(forceOCR: Bool = false, dpi: CGFloat = 300, languages: [String] = []) throws -> [TextLine] {
		var allLines = [TextLine]()

		for pageIndex in 0..<self.pageCount {
			guard let page = self.page(at: pageIndex) else { continue }
			do {
				allLines.append(contentsOf: try page.textLinesThrowing(forceOCR: forceOCR, dpi: dpi, languages: languages))
			} catch {
				throw OCRError.failedOnPage(page: pageIndex + 1, error)
			}
		}

		return allLines
	}

	#if canImport(Vision)
	@available(iOS 13.0, tvOS 13.0, macOS 10.15, visionOS 1.0, *)
	package func textLinesThrowing(
		forceOCR: Bool = false,
		dpi: CGFloat = 300,
		languages: [String] = [],
		recognizer: some TextRecognizing
	) throws -> [TextLine] {
		var allLines = [TextLine]()

		for pageIndex in 0..<self.pageCount {
			guard let page = self.page(at: pageIndex) else { continue }
			do {
				allLines.append(contentsOf: try page.textLinesThrowing(
					forceOCR: forceOCR, dpi: dpi, languages: languages, recognizer: recognizer))
			} catch {
				throw OCRError.failedOnPage(page: pageIndex + 1, error)
			}
		}

		return allLines
	}
	#endif

	/**
	 Extracts all text from the PDF document organized into lines, preserving logical line breaks.
	 
	 - Returns: An array of `String` objects, where each string represents a line of text extracted from the document.
	 - Discussion:
	   This computed property simply maps the `TextLine` objects returned by `textLines()` into their combined textual representation.
	 */
	var stringsFromLines: [String] {
		return textLines().map { $0.combinedText }
	}

	/// Same as ``stringsFromLines``, throwing when recognition fails on a page.
	func stringsFromLinesThrowing() throws -> [String] {
		try textLinesThrowing().map { $0.combinedText }
	}

	/**
	 Extracts all text from the PDF document as a single string, preserving vertical spacing and page breaks.
	 
	 - Returns: A `String` containing all extracted text from the document.
	 */
	func extractText() -> String {
		return textLines().string()
	}

	/// Same as ``extractText()``, throwing when recognition fails on a page.
	/// The error names the 1-based page.
	func extractTextThrowing() throws -> String {
		try textLinesThrowing().string()
	}

	/**
	 Enumerates each page in the PDF document, extracting text lines and calling the provided closure.
	 
	 - Parameter body: A closure that receives the page and its extracted text lines. The closure can return `false` to stop enumeration.
	 - Discussion:
	 This method processes each page sequentially, first attempting to extract text using PDFKit's text selection mechanism. If no selectable text is found, it falls back to OCR using Apple's Vision framework.
	 
	 Example:
	 ```swift
	 pdfDocument.enumeratePages { page, textLines in
	 print("Page text: \(textLines.map { $0.combinedText }.joined(separator: "\n"))")
	 return true // Continue to next page
	 }
	 ```
	 */
	func enumeratePages(_ body: (PDFPage, [TextLine]) -> Bool) {
		for pageIndex in 0..<self.pageCount {
			guard let page = self.page(at: pageIndex) else { continue }

			let textLines = page.textLines()

			if !body(page, textLines) {
				break
			}
		}
	}
}
