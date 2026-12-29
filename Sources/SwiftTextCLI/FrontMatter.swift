//
//  FrontMatter.swift
//  SwiftText
//
//  The title page and contents page that `render` puts in front of HTML and PDF
//  output (`--title-page`, `--toc`), mirroring the EPUB's title page and nav.
//

import Foundation
import SwiftTextEPUB
import SwiftTextHTML
import SwiftTextMarkdown

/// What `markdownToHTML` emits ahead of the body.
struct FrontMatter {
	struct TitlePage {
		var title: String
		var subtitle: String?
		/// Series name, shown between the subtitle and the author. Nil when the book isn't in a series.
		var series: String?
		var authors: [String]
		/// The anchor of the body H1 the title page stands in for, so links to it still land.
		var id: String?

		init(title: String, subtitle: String? = nil, series: String? = nil, authors: [String], id: String? = nil) {
			self.title = title
			self.subtitle = subtitle
			self.series = series
			self.authors = authors
			self.id = id
		}
	}

	/// How the contents page shows page numbers.
	enum PageNumbers {
		/// No numbers (HTML output).
		case none
		/// Invisible fixed-width boxes, so a first PDF pass paginates like the last.
		case placeholder
		/// The physical page (1-based) of each heading id; a heading without one shows no number.
		case resolved([String: Int])
	}

	struct Contents {
		var chapterLevel: Int
		var depth: Int
		var heading: String
		var pageNumbers: PageNumbers
	}

	var titlePage: TitlePage?
	var contents: Contents?

	/// The contents heading for a BCP-47 language tag, as in the EPUB nav.
	static func contentsHeading(forLanguage language: String) -> String {
		EpubNavLabels.labels(forLanguage: language).tableOfContents
	}
}

/// One heading of the rendered body.
struct HeadingEntry: Equatable {
	var level: Int
	var id: String
	var text: String
	var isUnlisted = false
	/// The heading's classes; `part` makes it a part (see `BookParts`).
	var classes: [String] = []

	var isPart: Bool { BookParts.isPart(classes) }
}

/// Page numbers and running heads for the swift engine, as `@page` margin boxes.
enum SwiftPageFurniture {

	/// Typography defaults for generated areas, below author declarations.
	/// Mirrored furniture uses only the outside boxes on each page side.
	static func defaultsCSS(pageNumbers: Bool, heads: Bool, mirrored: Bool) -> String? {
		guard pageNumbers || heads else { return nil }
		func rule(_ selector: String, _ areas: [String]) -> String {
			"@page \(selector){ " + areas.map { "@\($0) { font-size: 9pt; color: #555; }" }.joined(separator: " ") + " }\n"
		}
		if mirrored {
			let left = (pageNumbers ? ["bottom-left"] : []) + (heads ? ["top-left"] : [])
			let right = (pageNumbers ? ["bottom-right"] : []) + (heads ? ["top-right"] : [])
			return rule(":left ", left) + rule(":right ", right)
		}
		let areas = (pageNumbers ? ["bottom-center"] : []) + (heads ? ["top-left", "top-right"] : [])
		return rule("", areas)
	}

	/// The stylesheet drawing the footer number and/or the header (book title left,
	/// current chapter right, from `headStrings`). The title page, when there is one, gets neither.
	static func css(pageNumbers: Bool, heads: Bool, hasTitlePage: Bool) -> String? {
		var boxes: [(area: String, content: String)] = []
		if pageNumbers { boxes.append(("bottom-center", "counter(page)")) }
		if heads {
			boxes.append(("top-left", "string(head-title)"))
			boxes.append(("top-right", "string(chapter)"))
		}
		guard !boxes.isEmpty else { return nil }
		var css = "@page { " + boxes.map { "@\($0.area) { content: \($0.content); }" }.joined(separator: " ") + " }\n"
		if hasTitlePage {
			css += "@page :first { " + boxes.map { "@\($0.area) { content: none; }" }.joined(separator: " ") + " }\n"
		}
		return css
	}

	/// The chapter heading current on each page: the last heading of `level` that starts on or
	/// before it. `anchorPages` are zero-based; the result has one entry per page up to the last heading.
	static func chapterTitles(_ headings: [HeadingEntry], level: Int, anchorPages: [String: Int]) -> [String] {
		var startsOnPage: [Int: String] = [:]
		for heading in headings where heading.level == level {
			if let page = anchorPages[heading.id] { startsOnPage[page] = heading.text }
		}
		var current = ""
		return (0...max(startsOnPage.keys.max() ?? 0, anchorPages.values.max() ?? 0)).map { page in
			current = startsOnPage[page] ?? current
			return current
		}
	}

	/// The zero-based pages where a part heading of `level` starts: a part page has no running head.
	static func partPages(_ headings: [HeadingEntry], level: Int, anchorPages: [String: Int]) -> Set<Int> {
		Set(headings.filter { $0.level == level && $0.isPart }.compactMap { anchorPages[$0.id] })
	}

	/// The per-page strings `css` reads, one entry per physical page (`pageCount`): the book
	/// title and the current chapter, both left out on a part's page.
	static func headStrings(_ headings: [HeadingEntry], level: Int, anchorPages: [String: Int], pageCount: Int, title: String) -> [String: [String]] {
		let chapters = chapterTitles(headings, level: level, anchorPages: anchorPages)
		let parts = partPages(headings, level: level, anchorPages: anchorPages)
		let pages = 0..<max(pageCount, chapters.count, 1)
		return ["head-title": pages.map { parts.contains($0) ? "" : title },
		        "chapter": pages.map { parts.contains($0) || chapters.isEmpty ? "" : chapters[min($0, chapters.count - 1)] }]
	}

	/// The classic book layout, for `--mirrored-heads` and `--number-from-chapter`, as margin boxes
	/// reading per-page strings: the book title on left (even) pages, the chapter on right (odd)
	/// ones, numbers on the outside edge, or centred when `mirrored` is off. The strings come from
	/// `bookStrings`, so a page with nothing to show (a chapter opener, the front matter) draws no box.
	static func bookCSS(mirrored: Bool, numbers: Bool, heads: Bool) -> String? {
		guard numbers || heads else { return nil }
		func box(_ area: String, _ content: String) -> String { "@\(area) { content: \(content); }" }
		if !mirrored {
			var boxes: [String] = []
			if numbers { boxes.append(box("bottom-center", "string(pnum)")) }
			if heads {
				boxes.append(box("top-left", "string(head-title)"))
				boxes.append(box("top-right", "string(head-chapter)"))
			}
			return "@page { " + boxes.joined(separator: " ") + " }\n"
		}
		var left: [String] = [], right: [String] = []
		if numbers {
			left.append(box("bottom-left", "string(pnum)"))
			right.append(box("bottom-right", "string(pnum)"))
		}
		if heads {
			left.append(box("top-left", "string(head-title)"))
			right.append(box("top-right", "string(head-chapter)"))
		}
		return "@page :left { " + left.joined(separator: " ") + " }\n@page :right { " + right.joined(separator: " ") + " }\n"
	}

	/// The zero-based page of the first heading of `level`: where the body starts.
	static func firstChapterPage(_ headings: [HeadingEntry], level: Int, anchorPages: [String: Int]) -> Int? {
		headings.first { $0.level == level && anchorPages[$0.id] != nil }.flatMap { anchorPages[$0.id] }
	}

	/// The printed number of every heading id: its physical page (1-based) less the `offset`
	/// pages before the first numbered one. Headings in front of that page show none.
	static func printedPages(_ anchorPages: [String: Int], offset: Int) -> [String: Int] {
		anchorPages.compactMapValues { $0 >= offset ? $0 - offset + 1 : nil }
	}

	/// The per-page strings `bookCSS` reads, one entry per physical page (`pageCount`), so that a
	/// page's furniture is decided once its number and the chapters starting on it are known.
	/// - `numberFrom`: the first page that is numbered (its number is 1); earlier pages carry none.
	/// - `firstHeadPage`: heads start here; the pages before are front matter.
	/// - With `mirrored`, a page where a heading of `level` starts has no head, and the title
	///   sits on left pages only, the chapter on right ones. Page 1 (index 0) is a right
	///   page, so left pages are the even physical pages, as in the engine's `:left` selector.
	static func bookStrings(_ headings: [HeadingEntry], level: Int, anchorPages: [String: Int], pageCount: Int, title: String,
	                        mirrored: Bool, numberFrom: Int, firstHeadPage: Int) -> [String: [String]] {
		let openers = Set(headings.filter { $0.level == level }.compactMap { anchorPages[$0.id] })
		let parts = partPages(headings, level: level, anchorPages: anchorPages)
		let chapters = chapterTitles(headings, level: level, anchorPages: anchorPages)
		var numbers: [String] = [], titles: [String] = [], chapterHeads: [String] = []
		for page in 0..<max(pageCount, 1) {
			numbers.append(page >= numberFrom ? String(page - numberFrom + 1) : "")
			let headed = page >= firstHeadPage && !parts.contains(page) && !(mirrored && openers.contains(page))
			let isLeft = !page.isMultiple(of: 2)
			let chapter = chapters.isEmpty ? "" : chapters[min(page, chapters.count - 1)]
			titles.append(headed && (isLeft || !mirrored) ? title : "")
			chapterHeads.append(headed && (!isLeft || !mirrored) ? chapter : "")
		}
		return ["pnum": numbers, "head-title": titles, "head-chapter": chapterHeads]
	}
}

enum FrontMatterHTML {

	/// Every `<h1>`…`<h6>` that carries an `id`, in document order, with its plain text.
	static func headings(in html: String) -> [HeadingEntry] {
		var result: [HeadingEntry] = []
		var remainder = html[...]
		while let range = remainder.range(of: #"<h([1-6])\s[^>]*?id="([^"]*)"[^>]*>(.*?)</h\1>"#, options: .regularExpression) {
			let match = String(remainder[range])
			remainder = remainder[range.upperBound...]
			guard let level = match.dropFirst(2).first.flatMap({ Int(String($0)) }),
			      let idRange = match.range(of: #"id="([^"]*)""#, options: .regularExpression),
			      let open = match.firstIndex(of: ">"), let close = match.range(of: "</h", options: .backwards) else { continue }
			let id = String(match[idRange].dropFirst(4).dropLast())
			let tag = String(match[..<open])
			let classRange = tag.range(of: #"\bclass="[^"]*""#, options: .regularExpression)
			let classes = classRange.map { tag[$0].dropFirst(7).dropLast().split(whereSeparator: \.isWhitespace) } ?? []
			let inner = String(match[match.index(after: open)..<close.lowerBound])
			// An image contributes its alt text, which is escaped inside the attribute.
			let withAlt = inner.replacingOccurrences(of: ##"<img\b[^>]*?\balt="([^"]*)"[^>]*>"##, with: "$1", options: .regularExpression)
			let text = unescape(withAlt.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
				.trimmingCharacters(in: .whitespacesAndNewlines)
			if !id.isEmpty && !text.isEmpty {
				result.append(HeadingEntry(level: level, id: id, text: text, isUnlisted: classes.contains("unlisted"), classes: classes.map(String.init)))
			}
		}
		return result
	}

	/// The headings the contents lists: those of `chapterLevel` and up to `depth`
	/// levels below them, starting at the first chapter heading (like the EPUB nav).
	/// Inside a part, an entry's `level` is one deeper, so its chapters nest under it.
	static func contentsEntries(_ headings: [HeadingEntry], chapterLevel: Int, depth: Int) -> [HeadingEntry] {
		var started = false
		let levels = BookParts.nestedLevels(headings.map { ($0.level, $0.classes) })
		return zip(headings, levels).compactMap { heading, level in
			if heading.level == chapterLevel { started = true }
			guard started && !heading.isUnlisted && heading.level >= chapterLevel && heading.level <= chapterLevel + depth else { return nil }
			var entry = heading
			entry.level = level
			return entry
		}
	}

	/// The opening fence of a code block: its character and length.
	private static func fenceOpening(_ line: Substring) -> (mark: Character, length: Int)? {
		let trimmed = line.drop { $0 == " " }
		// Any indent: a fence can sit inside a list item.
		guard let mark = trimmed.first, mark == "`" || mark == "~" else { return nil }
		let length = trimmed.prefix { $0 == mark }.count
		guard length >= 3 else { return nil }
		// A backtick fence's info string cannot contain a backtick.
		if mark == "`", trimmed.dropFirst(length).contains("`") { return nil }
		return (mark, length)
	}

	/// Whether a line closes a fence: at least as long, same character, nothing else.
	private static func closesFence(_ line: Substring, _ fence: (mark: Character, length: Int)) -> Bool {
		guard let opening = fenceOpening(line), opening.mark == fence.mark, opening.length >= fence.length else { return false }
		return line.drop { $0 == " " }.dropFirst(opening.length).allSatisfy { $0 == " " || $0 == "\t" }
	}

	/// Whether a line is a contents marker: `<!-- toc -->` or `[TOC]` alone on it.
	private static func isContentsMarker(_ line: Substring) -> Bool {
		// Four spaces or a tab of indent make an indented code block, not a marker.
		guard !line.hasPrefix("    "), !line.hasPrefix("\t") else { return false }
		let trimmed = line.trimmingCharacters(in: .whitespaces)
		if trimmed.caseInsensitiveCompare("[TOC]") == .orderedSame { return true }
		guard trimmed.hasPrefix("<!--"), trimmed.hasSuffix("-->"), trimmed.count >= 7 else { return false }
		return trimmed.dropFirst(4).dropLast(3).trimmingCharacters(in: .whitespaces).lowercased() == "toc"
	}

	/// Replaces the first contents marker line (outside code fences) with a placeholder
	/// paragraph and drops any later ones, so none of them reaches the output as text.
	/// The placeholder is a word the Markdown does not contain, so authored text cannot
	/// be mistaken for it; `placeholder` is the paragraph it converts to, nil if no marker.
	/// With `keepFirst` false (EPUB, which has no printed contents page) all are dropped.
	static func placeContentsMarker(in markdown: String, keepFirst: Bool = true) -> (markdown: String, placeholder: String?) {
		var found = false
		var fence: (mark: Character, length: Int)?
		var token = "SWIFTTEXTCONTENTSMARKER"
		while markdown.contains(token) { token += "X" }
		var lines: [String] = []
		// "\r\n" is a single Character in Swift, so normalise before splitting on "\n".
		let markdown = markdown.replacingOccurrences(of: "\r\n", with: "\n")
		for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
			if let open = fence {
				if closesFence(line, open) { fence = nil }
			} else if let open = fenceOpening(line) {
				fence = open
			} else if isContentsMarker(line) {
				if !found {
					found = true
					if keepFirst { lines.append(contentsOf: ["", token, ""]) }
				}
				continue
			}
			lines.append(String(line))
		}
		guard found else { return (markdown, nil) }
		return (lines.joined(separator: "\n"), keepFirst ? "<p>\(token)</p>" : nil)
	}

	/// The body HTML without its opening H1 when that heading's text is `title`: the title
	/// page already shows it, so the body would repeat it. `markdown` is what `body` was
	/// converted from; its first block must be the heading, so a paragraph or a contents
	/// marker before it keeps it. The text is compared as `--title` is inferred, with a
	/// `{#id}` dropped. The heading is removed after conversion, so its id stays reserved
	/// and later headings keep their ids; `id` is that anchor, for the title page to carry.
	static func droppingTitleHeading(_ title: String, markdown: String, body: String) -> (body: String, id: String?) {
		guard let heading = MarkdownToHTML.openingHeading(markdown, stripHeadingID: true), heading.level == 1,
		      heading.text == title.trimmingCharacters(in: .whitespacesAndNewlines),
		      let open = body.range(of: #"^\s*<h1(\s[^>]*)?>"#, options: .regularExpression),
		      let close = body.range(of: "</h1>", range: open.upperBound..<body.endIndex) else { return (body, nil) }
		var rest = body[close.upperBound...]
		if rest.first == "\n" { rest = rest.dropFirst() }
		let tag = body[open]
		let id = tag.range(of: #"id="[^"]*""#, options: .regularExpression).map { unescape(String(tag[$0].dropFirst(4).dropLast())) }
		return (String(rest), id?.isEmpty == false ? id : nil)
	}

	static func titlePage(_ page: FrontMatter.TitlePage) -> String {
		// The anchor sits on the section: an `<h1 id>` would be read as a chapter by `headings(in:)`.
		let id = page.id.map { " id=\"\(escape($0, attribute: true))\"" } ?? ""
		var html = "<section class=\"titlepage\"\(id)>\n<h1 class=\"title\">\(escape(keepingNumericRangesTogether(page.title)))</h1>\n"
		if let subtitle = page.subtitle, !subtitle.isEmpty {
			html += "<p class=\"subtitle\">\(escape(keepingNumericRangesTogether(subtitle)))</p>\n"
		}
		if let series = page.series?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty {
			html += "<p class=\"series\">\(escape(keepingNumericRangesTogether(series)))</p>\n"
		}
		for author in page.authors where !author.isEmpty {
			html += "<p class=\"author\">\(escape(author))</p>\n"
		}
		return html + "</section>"
	}

	static func contents(_ contents: FrontMatter.Contents, headings: [HeadingEntry]) -> String {
		let entries = contentsEntries(headings, chapterLevel: contents.chapterLevel, depth: contents.depth)
		var html = "<nav class=\"toc\" role=\"doc-toc\">\n<p class=\"toc-title\">\(escape(contents.heading))</p>\n"
		html += list(entries[...], pageNumbers: contents.pageNumbers)
		return html + "</nav>"
	}

	/// One table row per entry, indented by level: the text cell on the left and the page
	/// number in a right-aligned column. A table, not flexbox, so the swift engine (which
	/// has no flex layout) draws it too, and not a list, so no list marker can appear.
	private static func list(_ entries: ArraySlice<HeadingEntry>, pageNumbers: FrontMatter.PageNumbers) -> String {
		guard !entries.isEmpty else { return "" }
		let top = entries.map(\.level).min() ?? 1
		var html = "<table class=\"toc-list\">\n"
		for entry in entries {
			let indent = max(entry.level - top, 0)
			// On the row, so the page cell lines up with the part's title.
			html += entry.isPart ? "<tr class=\"toc-part\">" : "<tr>"
			html += "<td class=\"toc-text toc-depth-\(indent)\"><a href=\"#\(escape(entry.id, attribute: true))\">\(escape(keepingNumericRangesTogether(entry.text)))</a></td>"
			switch pageNumbers {
			case .none:
				html += "</tr>\n"
			case .placeholder:
				html += "<td class=\"toc-page toc-pending\">000</td></tr>\n"
			case .resolved(let pages):
				html += "<td class=\"toc-page\">\(pages[entry.id].map(String.init) ?? "")</td></tr>\n"
			}
		}
		return html + "</table>\n"
	}

	static let css = """
	.titlepage { padding-top: 6cm; text-align: center; page-break-after: always; break-after: page; }
	.titlepage h1.title { font-size: 2.6em; border: none; margin: 0 0 0.4em; page-break-before: auto; break-before: auto; text-wrap: balance; }
	.titlepage .subtitle { font-size: 1.4em; color: #555; margin: 0 0 0.6em; text-wrap: balance; }
	.titlepage .series { font-size: 1.05em; letter-spacing: 0.08em; margin: 0.2em 0 2.2em; }
	/* The subtitle's old 2.5em gap before the author. Margins collapse, so this
	   keeps that gap when no series line sits between them. */
	.titlepage .subtitle + .author { margin-top: 2.5em; }
	.titlepage .author { font-size: 1.15em; margin: 0.2em 0; }
	nav.toc { page-break-after: always; break-after: page; }
	nav.toc .toc-title { font-size: 2em; font-weight: 600; margin: 0 0 0.8em; }
	nav.toc table { width: 100%; border-collapse: collapse; border: none; margin: 0; }
	nav.toc td { border: none; padding: 0.15em 0; background: none; vertical-align: top; }
	nav.toc a { color: inherit; text-decoration: none; }
	nav.toc .toc-depth-1 { padding-left: 1.5em; }
	nav.toc .toc-depth-2 { padding-left: 3em; }
	nav.toc .toc-depth-3 { padding-left: 4.5em; }
	nav.toc .toc-depth-4 { padding-left: 6em; }
	nav.toc .toc-depth-5 { padding-left: 7.5em; }
	nav.toc .toc-depth-6 { padding-left: 9em; }
	nav.toc tr.toc-part td { font-weight: 600; padding-top: 0.6em; }
	nav.toc .toc-page { width: 2.5em; text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
	nav.toc .toc-pending { visibility: hidden; }
	"""

	/// A word joiner removes the break opportunity after an en dash between digits.
	private static func keepingNumericRangesTogether(_ value: String) -> String {
		value.replacingOccurrences(of: #"(?<=\d)–(?=\d)"#, with: "–\u{2060}", options: .regularExpression)
	}

	private static func escape(_ value: String, attribute: Bool = false) -> String {
		escapeHTMLMetadata(value, attribute: attribute)
	}

	private static func unescape(_ value: String) -> String {
		value.replacingOccurrences(of: "&lt;", with: "<")
			.replacingOccurrences(of: "&gt;", with: ">")
			.replacingOccurrences(of: "&quot;", with: "\"")
			.replacingOccurrences(of: "&#39;", with: "'")
			.replacingOccurrences(of: "&amp;", with: "&")
	}
}
