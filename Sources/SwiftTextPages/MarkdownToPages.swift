import Foundation
import Markdown
import SwiftTextMarkdown

/// Converts Markdown text to a Pages (`.pages`) file, backed by swift-markdown's
/// parser — the Pages counterpart to `MarkdownToDocx`.
///
/// ```swift
/// try MarkdownToPages.convert(markdownString, to: outputURL)
/// ```
public enum MarkdownToPages {
	/// The two on-disk forms Pages can save (Advanced ▸ Change File Type):
	/// a single flat zip, or a directory bundle (`Index.zip` + loose `Metadata/`/previews).
	public enum Packaging: Sendable {
		case singleFile
		case package
	}

	/// Converts Markdown text to a `.pages` file at the given URL.
	///
	/// `packaging` selects the single-file (flat zip, the default) or directory-package
	/// form. The package form is produced by writing the flat document and re-emitting it
	/// through ``IWAPackage`` (`Index/*` into a nested `Index.zip`, everything else loose),
	/// so both forms share the same content.
	/// - Parameter baseURL: the directory Markdown image paths are resolved against
	///   (typically the source `.md` file's folder). When `nil`, images fall back to
	///   alt-text placeholders.
	/// - Parameter pageBreakBeforeHeadingLevel: when set (1–6), every heading of that
	///   level starts a new page (set on the heading's paragraph style, so it stays
	///   editable in Pages; levels 4–6 share the Heading 4 style).
	/// - Parameter alertColors: the colours of alert boxes, e.g. read from the stylesheet
	///   the HTML and EPUB outputs use (``MarkdownAlertColors/init(css:)``).
	/// - Parameter textAlignment: the alignment of body paragraphs and list items, e.g.
	///   read from that stylesheet (``MarkdownTextAlignment/init(css:)``); set on the Body
	///   style, so it stays editable in Pages. Headings, tables and alert boxes keep theirs.
	public static func convert(_ markdown: String, to url: URL, packaging: Packaging = .singleFile, baseURL: URL? = nil,
	                           pageBreakBeforeHeadingLevel: Int? = nil, alertColors: MarkdownAlertColors = .builtIn,
	                           textAlignment: MarkdownTextAlignment = .none) throws {
		let paragraphs = MarkdownPagesBuilder.paragraphs(from: markdown)
		switch packaging {
		case .singleFile:
			try PagesWriter().write(paragraphs: paragraphs, baseURL: baseURL,
			                        pageBreakBeforeHeadingLevel: pageBreakBeforeHeadingLevel, alertColors: alertColors,
			                        textAlignment: textAlignment, to: url)
		case .package:
			let temp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(UUID().uuidString).pages")
			defer { try? FileManager.default.removeItem(at: temp) }
			try PagesWriter().write(paragraphs: paragraphs, baseURL: baseURL,
			                        pageBreakBeforeHeadingLevel: pageBreakBeforeHeadingLevel, alertColors: alertColors,
			                        textAlignment: textAlignment, to: temp)
			guard let pkg = IWAPackage.read(zip: [UInt8](try Data(contentsOf: temp))) else {
				throw PagesWriteError.malformedTemplate("flat package")
			}
			try? FileManager.default.removeItem(at: url)
			try pkg.writeDirectoryPackage(to: url)
		}
	}

	/// Parses Markdown into the body paragraphs the writer renders.
	static func paragraphs(_ markdown: String) -> [BodyParagraph] {
		MarkdownPagesBuilder.paragraphs(from: markdown)
	}
}

/// Walks a swift-markdown AST into `BodyParagraph` values, mirroring
/// `MarkdownDocxBuilder` so Pages output supports the same Markdown features the
/// DOCX writer does. Everything flattens into the document's single text storage,
/// styled via run tables.
enum MarkdownPagesBuilder {
	static func paragraphs(from markdown: String) -> [BodyParagraph] {
		// Footnote definitions (`[^id]: …`) aren't parsed by swift-markdown — extract them
		// (and strip them from the source) so `[^id]` references can become real footnotes.
		let (cleaned, definitions) = extractFootnoteDefinitions(markdown)
		let document = MarkdownAttributes.prepare(Document(parsing: cleaned, options: [.disableSmartOpts]), strippingAttributes: true)
		var visitor = BlockVisitor()
		visitor.footnoteDefinitions = definitions
		visitor.visit(document)
		return visitor.paragraphs
	}

	/// Pulls `[^id]: text` definition blocks out of the Markdown source (with 4-space- or
	/// tab-indented continuation lines), returning the cleaned source and `id → text`.
	static func extractFootnoteDefinitions(_ markdown: String) -> (cleaned: String, definitions: [String: String]) {
		var definitions = [String: String]()
		var keptLines = [Substring]()
		let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
		var index = 0
		while index < lines.count {
			let line = lines[index]
			if line.first == "[", let colon = line.range(of: "]:"), line.hasPrefix("[^") {
				let id = String(line[line.index(line.startIndex, offsetBy: 2)..<colon.lowerBound])
				var text = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
				// Gather indented continuation lines.
				var next = index + 1
				while next < lines.count, lines[next].hasPrefix("    ") || lines[next].hasPrefix("\t") {
					text += " " + lines[next].trimmingCharacters(in: .whitespaces)
					next += 1
				}
				if !id.isEmpty { definitions[id] = text }
				index = next
				continue
			}
			keptLines.append(line)
			index += 1
		}
		return (keptLines.joined(separator: "\n"), definitions)
	}
}

// MARK: - Inline → text + style runs

/// Flattens an inline container into a paragraph's text plus its styled runs,
/// tracking UTF-16 offsets (the units the run tables and reader use).
private struct InlineCollector {
	private(set) var text = ""
	private(set) var runs: [BodyParagraph.StyledRun] = []
	private(set) var links: [BodyParagraph.LinkSpan] = []
	private(set) var footnoteRefs: [BodyParagraph.FootnoteRef] = []
	private var style: InlineStyle
	private var underlineDepth = 0
	/// `[^id]: …` definitions; a `[^id]` reference to a defined id becomes a footnote.
	private let footnoteDefinitions: [String: String]

	init(base: InlineStyle = InlineStyle(), footnoteDefinitions: [String: String] = [:]) {
		self.style = base
		self.footnoteDefinitions = footnoteDefinitions
	}

	mutating func collect(from container: Markup) {
		for child in container.children { visit(child) }
	}

	/// Appends literal text outside any inline markup (e.g. a separator).
	mutating func appendLiteral(_ string: String) {
		append(string, style: style)
	}

	private mutating func visit(_ markup: Markup) {
		switch markup {
		case let text as Text:
			appendText(text.string)
		case let emphasis as Emphasis:
			withStyle({ $0.italic = true }) { $0.collect(from: emphasis) }
		case let strong as Strong:
			withStyle({ $0.bold = true }) { $0.collect(from: strong) }
		case is Strikethrough:
			withStyle({ $0.strikethrough = true }) { $0.collect(from: markup) }
		case let inlineCode as InlineCode:
			var codeStyle = style
			codeStyle.code = true
			append(inlineCode.code, style: codeStyle)
		case let link as Link:
			// Underline the link text (Link char style) and record the span so the
			// serializer can attach a clickable hyperlink object to that range.
			let start = text.utf16.count
			withStyle({ $0.link = true }) { $0.collect(from: link) }
			let length = text.utf16.count - start
			if length > 0, let url = link.destination, !url.isEmpty {
				links.append(.init(start: start, length: length, url: url))
			}
		case let image as Image:
			// Match the DOCX writer: images become italic placeholder text.
			let alt = swiftMarkdownPlainText(of: image)
			var imageStyle = style
			imageStyle.italic = true
			append(alt.isEmpty ? "[image]" : alt, style: imageStyle)
		case let inlineHTML as InlineHTML:
			switch inlineHTML.rawHTML.lowercased() {
			case "<u>":
				underlineDepth += 1
				style.underline = true
			case "</u>":
				underlineDepth = max(underlineDepth - 1, 0)
				style.underline = underlineDepth > 0
			default:
				append(inlineHTML.rawHTML, style: style)
			}
		case is SoftBreak:
			append(" ", style: style)          // join soft-wrapped lines with a space
		case is LineBreak:
			append("\u{2028}", style: style)    // hard break: line separator within the paragraph
		default:
			collect(from: markup)
		}
	}

	private mutating func append(_ string: String, style: InlineStyle) {
		guard !string.isEmpty else { return }
		let start = text.utf16.count
		text += string
		if !style.isPlain {
			runs.append(.init(start: start, length: string.utf16.count, style: style))
		}
	}

	/// Appends text, turning each `[^id]` whose id has a definition into a footnote: a
	/// `U+000E` reference character (the writer styles it + anchors the note). swift-markdown
	/// doesn't parse footnote syntax, so the `[^id]` survives in the `Text` node verbatim.
	private mutating func appendText(_ string: String) {
		guard !footnoteDefinitions.isEmpty, string.contains("[^") else { append(string, style: style); return }
		var rest = Substring(string)
		while let open = rest.range(of: "[^") {
			append(String(rest[rest.startIndex..<open.lowerBound]), style: style)
			let afterOpen = rest[open.upperBound...]
			if let close = afterOpen.firstIndex(of: "]") {
				let id = String(afterOpen[afterOpen.startIndex..<close])
				if let definition = footnoteDefinitions[id] {
					footnoteRefs.append(.init(offset: text.utf16.count, text: definition))
					text += "\u{0E}"                              // footnote reference character
					rest = afterOpen[afterOpen.index(after: close)...]
					continue
				}
			}
			append("[^", style: style)                          // not a footnote — emit literally
			rest = afterOpen
		}
		append(String(rest), style: style)
	}

	private mutating func withStyle(_ apply: (inout InlineStyle) -> Void, _ body: (inout InlineCollector) -> Void) {
		let saved = style
		apply(&style)
		body(&self)
		style = saved
	}
}

// MARK: - Blocks → [BodyParagraph]

private struct BlockVisitor: MarkupVisitor {
	typealias Result = Void

	var paragraphs: [BodyParagraph] = []
	var footnoteDefinitions: [String: String] = [:]
	private var listDepth = 0
	private var nextListInstance = 1
	private var blockQuoteDepth = 0
	/// The kind of the alert whose body is being visited (`> [!NOTE]` …), if any: its
	/// paragraphs take the kind's callout style instead of the block-quote style.
	private var calloutKind: String?
	/// Block quotes nested inside an alert: italic text in the alert's style, since a
	/// second frame or indent would break the box apart.
	private var calloutQuoteDepth = 0

	/// The callout role for a body paragraph emitted now (nil outside alerts).
	private var calloutBodyRole: BodyParagraph.CalloutRole? {
		calloutKind.map { BodyParagraph.CalloutRole(kind: $0, role: .body) }
	}

	mutating func defaultVisit(_ markup: Markup) {
		for child in markup.children { visit(child) }
	}

	mutating func visitDocument(_ document: Document) {
		for child in document.children { visit(child) }
	}

	mutating func visitParagraph(_ paragraph: Paragraph) {
		// A paragraph that is solely an image becomes an inline-image attachment
		// (a single U+FFFC the writer embeds + anchors). Images mixed with text still
		// fall back to alt-text placeholders (see InlineCollector).
		let children = Array(paragraph.children)
		if children.count == 1, let image = children.first as? Image,
		   let source = image.source, !source.isEmpty {
			paragraphs.append(BodyParagraph(
				text: "\u{FFFC}",
				paragraphStyle: PagesStyleID.body,
				image: BodyParagraph.ImageRef(source: source, alt: swiftMarkdownPlainText(of: image))
			))
			return
		}
		var collector = InlineCollector(base: InlineStyle(italic: calloutQuoteDepth > 0), footnoteDefinitions: footnoteDefinitions)
		collector.collect(from: paragraph)
		var bodyParagraph = BodyParagraph(
			text: collector.text,
			paragraphStyle: PagesStyleID.body,
			blockQuote: blockQuoteDepth > 0,
			callout: calloutBodyRole,
			runs: collector.runs,
			links: collector.links
		)
		bodyParagraph.footnoteRefs = collector.footnoteRefs
		paragraphs.append(bodyParagraph)
	}

	mutating func visitHeading(_ heading: Heading) {
		// Inside an alert a heading would break the box: it becomes a bold body line.
		var collector = InlineCollector(base: InlineStyle(bold: calloutKind != nil), footnoteDefinitions: footnoteDefinitions)
		collector.collect(from: heading)
		var bodyParagraph = BodyParagraph(
			text: collector.text,
			paragraphStyle: calloutKind == nil ? PagesStyleID.heading(level: heading.level) : PagesStyleID.body,
			callout: calloutBodyRole,
			runs: collector.runs,
			links: collector.links
		)
		bodyParagraph.footnoteRefs = collector.footnoteRefs
		paragraphs.append(bodyParagraph)
	}

	mutating func visitCodeBlock(_ codeBlock: CodeBlock) {
		var code = codeBlock.code
		if code.hasSuffix("\n") { code.removeLast() }
		// The whole block is ONE paragraph in the dedicated "Code Block" style, its lines
		// joined by soft line breaks (U+2028) rather than paragraph breaks. That keeps the
		// lines tight while the style's space-before/after becomes a margin around the
		// block (not a gap between every line). Monospace + code color live in the style.
		let lines = code.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
		if calloutKind != nil {
			// Inside an alert the code block's own frame would break the box apart: its
			// lines stay in the box as one monospace paragraph (as in the DOCX writer).
			var collector = InlineCollector(base: InlineStyle(code: true))
			collector.appendLiteral(lines.joined(separator: "\u{2028}"))
			paragraphs.append(BodyParagraph(
				text: collector.text,
				paragraphStyle: PagesStyleID.body,
				callout: calloutBodyRole,
				runs: collector.runs,
				links: collector.links
			))
			return
		}
		paragraphs.append(BodyParagraph(text: lines.joined(separator: "\u{2028}"), paragraphStyle: PagesStyleID.codeBlock))
	}

	mutating func visitBlockQuote(_ blockQuote: BlockQuote) {
		// An alert (`> [!NOTE]`, `> [!WARNING] Watch out`, …) becomes a callout box: a
		// title paragraph and its body paragraphs in the kind's callout styles, which
		// Pages draws as one framed, tinted box (see PagesWriter's "Callout" styles).
		if calloutKind == nil, let alert = MarkdownAlertBlock.detect(in: blockQuote) {
			paragraphs.append(BodyParagraph(
				text: alert.title,
				paragraphStyle: PagesStyleID.body,
				callout: BodyParagraph.CalloutRole(kind: alert.kind, role: .title)
			))
			calloutKind = alert.kind
			defer { calloutKind = nil }
			for child in alert.body { visit(child) }
			return
		}
		if calloutKind != nil {
			calloutQuoteDepth += 1
			defer { calloutQuoteDepth -= 1 }
			for child in blockQuote.children { visit(child) }
			return
		}
		blockQuoteDepth += 1
		defer { blockQuoteDepth -= 1 }
		for child in blockQuote.children { visit(child) }
	}

	mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) {
		// A native rule: an empty paragraph in the "Rule" style, whose bottom border
		// spans the text column (Pages' Borders & Rules), like HTML's <hr>.
		paragraphs.append(BodyParagraph(text: "", paragraphStyle: PagesStyleID.rule, isRule: true))
	}

	mutating func visitUnorderedList(_ unorderedList: UnorderedList) {
		emitListItems(in: unorderedList, ordered: false, listInstance: nil)
	}

	mutating func visitOrderedList(_ orderedList: OrderedList) {
		let listInstance = nextListInstance
		nextListInstance += 1
		emitListItems(in: orderedList, ordered: true, listInstance: listInstance, start: Int(orderedList.startIndex))
	}

	private mutating func emitListItems(in list: ListItemContainer, ordered: Bool, listInstance: Int?, start: Int = 1) {
		let level = listDepth
		for child in list.children {
			guard let item = child as? ListItem else { continue }
			emit(listItem: item, ordered: ordered, level: level, listInstance: listInstance, start: start)
		}
	}

	private mutating func emit(listItem: ListItem, ordered: Bool, level: Int, listInstance: Int?, start: Int) {
		var inlineParagraphs: [Paragraph] = []
		var nestedLists: [Markup] = []
		for child in listItem.children {
			if let paragraph = child as? Paragraph {
				inlineParagraphs.append(paragraph)
			} else if child is UnorderedList || child is OrderedList {
				nestedLists.append(child)
			}
		}

		var collector = InlineCollector()
		for (index, paragraph) in inlineParagraphs.enumerated() {
			if index > 0 { collector.appendLiteral(" ") }
			collector.collect(from: paragraph)
		}
		paragraphs.append(BodyParagraph(
			text: collector.text,
			paragraphStyle: PagesStyleID.body,
			listStyle: ordered ? PagesStyleID.numberedList : PagesStyleID.bulletList,
			listLevel: level,
			listInstance: ordered ? listInstance : nil,
			listStart: start,
			callout: calloutBodyRole,
			runs: collector.runs,
			links: collector.links
		))

		listDepth = level + 1
		defer { listDepth = level }
		for nested in nestedLists { visit(nested) }
	}

	mutating func visitTable(_ table: Table) {
		let headerCells = Array(table.head.cells)
		let bodyRows: [[Table.Cell]] = table.body.rows.map { Array($0.cells) }
		let columns = max(headerCells.count, bodyRows.map(\.count).max() ?? 0)

		// Every table renders as a native iWork grid; an empty table degrades to text.
		guard columns > 0 else {
			appendTabSeparated(header: headerCells, body: bodyRows)
			return
		}

		func cellContent(_ cell: Table.Cell?) -> (text: String, runs: [BodyParagraph.StyledRun]) {
			guard let cell else { return ("", []) }
			var collector = InlineCollector()
			collector.collect(from: cell)
			return (collector.text, collector.runs)
		}
		var cells = [String]()
		var cellRuns = [[BodyParagraph.StyledRun]]()
		func append(_ cell: Table.Cell?) { let c = cellContent(cell); cells.append(c.text); cellRuns.append(c.runs) }
		for column in 0..<columns { append(column < headerCells.count ? headerCells[column] : nil) }
		for row in bodyRows {
			for column in 0..<columns { append(column < row.count ? row[column] : nil) }
		}

		let alignments: [PagesColumnAlignment] = (0..<columns).map { column in
			switch column < table.columnAlignments.count ? table.columnAlignments[column] : nil {
			case .center: return .center
			case .right: return .right
			default: return .left   // .left and unspecified both render left
			}
		}
		var pagesTable = PagesTable(rows: 1 + bodyRows.count, columns: columns, cells: cells)
		pagesTable.cellRuns = cellRuns
		pagesTable.alignments = alignments
		paragraphs.append(BodyParagraph(
			text: "\u{FFFC}",
			paragraphStyle: PagesStyleID.body,
			attachment: PagesTableTemplate.attachmentID,
			table: pagesTable
		))
	}

	/// Tab-separated rendering (header bold) — the fallback for tables beyond the
	/// first, preserving all cell content and inline styling.
	private mutating func appendTabSeparated(header: [Table.Cell], body: [[Table.Cell]]) {
		func appendRow(_ cells: [Table.Cell], header: Bool) {
			var collector = InlineCollector(base: header ? InlineStyle(bold: true) : InlineStyle())
			for (index, cell) in cells.enumerated() {
				if index > 0 { collector.appendLiteral("\t") }
				collector.collect(from: cell)
			}
			paragraphs.append(BodyParagraph(text: collector.text, paragraphStyle: PagesStyleID.body, runs: collector.runs, links: collector.links))
		}
		appendRow(header, header: true)
		for row in body { appendRow(row, header: false) }
	}

	mutating func visitHTMLBlock(_ htmlBlock: HTMLBlock) {
		// Not representable; the DOCX writer drops these too.
	}
}
