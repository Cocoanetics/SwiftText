import Foundation
import SwiftTextPDFWriter

enum PDFRenderMetadata {
	static func apply(to pdf: PDF, date: Date?, title: String?, authors: [String], language: String?) {
		if let date {
			let formatter = DateFormatter()
			formatter.locale = Locale(identifier: "en_US_POSIX")
			formatter.timeZone = TimeZone(secondsFromGMT: 0)
			formatter.dateFormat = "'D:'yyyyMMddHHmmss'Z'"
			pdf.info["CreationDate"] = PDFString(formatter.string(from: date))
			pdf.info["ModDate"] = PDFString(formatter.string(from: date))
		}
		if let title, !title.isEmpty { pdf.info["Title"] = PDFString(title) }
		if !authors.isEmpty { pdf.info["Author"] = PDFString(authors.joined(separator: "; ")) }
		if let language = language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty { pdf.catalog["Lang"] = PDFString(language) }
	}
}
