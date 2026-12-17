#if os(macOS) || os(iOS)
import Foundation
import SwiftTextMarkdown
import WebKit

/// A heading's text and its occurrence in document order, used to locate its
/// printed page without estimating WebKit's fragmentation offsets.
package struct PDFChapterHeading: Decodable {
	package let title: String
	package let searchText: String
	package let occurrence: Int
	/// A part heading (`{.part}`): its page carries no running head.
	package let isPart: Bool
}

/// A heading for the PDF outline, located in the printed PDF like ``PDFChapterHeading``.
package struct PDFOutlineHeading: Decodable {
	/// The outline level: one deeper inside a part (see `BookParts`).
	package let level: Int
	package let title: String
	package let searchText: String
	package let occurrence: Int
}

/// A heading as the page script reports it, before part nesting.
private struct OutlineHeadingRecord: Decodable {
	let level: Int
	let title: String
	let searchText: String
	let occurrence: Int
	let classes: [String]
}

@available(macOS 10.15, iOS 13.0, *)
extension WebKitBrowser {
	/// Every listed `h1`…`h6` with text, in document order, for the PDF outline,
	/// the chapters of a part nested under it.
	@MainActor
	package func outlineHeadings() async throws -> [PDFOutlineHeading] {
		let webView = try await loadedWebView()
		let script = """
		(function() {
			\(PDFTextLocator.occurrenceScript)
			const normalize = s => s.replace(/\\s+/g, ' ').trim();
			const result = [];
			for (const heading of Array.from(document.querySelectorAll('h1,h2,h3,h4,h5,h6'))) {
				const title = normalize(heading.textContent || '');
				const searchText = title.slice(0, 40).trim();
				if (!searchText) continue;
				result.push({ level: Number(heading.tagName.slice(1)), title, searchText, occurrence: occurrencesBefore(heading, searchText),
					classes: Array.from(heading.classList) });
			}
			return JSON.stringify(result);
		})();
		"""
		guard let json = try await webView.evaluateJavaScript(script) as? String, let data = json.data(using: .utf8) else {
			throw WebKitBrowserError.printFailed
		}
		// Unlisted headings still end a part, so they are dropped after nesting.
		let records = try JSONDecoder().decode([OutlineHeadingRecord].self, from: data)
		let levels = BookParts.nestedLevels(records.map { ($0.level, $0.classes) })
		return zip(records, levels).filter { !$0.0.classes.contains("unlisted") }.map { record, level in
			PDFOutlineHeading(level: level, title: record.title, searchText: record.searchText, occurrence: record.occurrence)
		}
	}
}
#endif
