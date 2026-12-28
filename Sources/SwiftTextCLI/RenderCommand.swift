//
//  MarkdownCommand.swift
//  SwiftText
//
//  Created by Oliver Drobnik on 24.02.26.
//

import ArgumentParser
import Foundation
import SwiftTextDOCX
import SwiftTextEPUB
import SwiftTextHTML
import SwiftTextMarkdown
import SwiftTextPages
import SwiftTextRender
#if os(macOS)
import PDFKit
#endif

enum RenderOutputFormat: String, ExpressibleByArgument, CaseIterable {
	case html
	case pdf
	case docx
	case pages
	case epub
}

/// Heading level before which a page break is forced (PDF/HTML print output and
/// Pages), also reused as the EPUB chapter-split level.
enum HeadingBreakLevel: String, ExpressibleByArgument, CaseIterable {
	case h1, h2, h3, h4, h5, h6

	/// The numeric level 1–6.
	var numericLevel: Int { Int(rawValue.dropFirst()) ?? 1 }
}

/// The side of the spread each chapter heading starts on in PDF output; a blank
/// page is inserted when the previous chapter ended on the same side.
enum ChapterStart: String, ExpressibleByArgument, CaseIterable {
	case right, left
}

/// Where footnote definitions go in HTML and PDF output.
enum FootnotePlacement: String, ExpressibleByArgument, CaseIterable {
	/// One block at the end of the document, numbered continuously.
	case end
	/// Each definition block stays where the source puts it, numbering restarting per block.
	case section
	/// PDF: each note at the foot of the page that holds its reference.
	case page
}

/// What a footnote's label shows in HTML and PDF output.
enum FootnoteLabels: String, ExpressibleByArgument, CaseIterable {
	/// The running number, in order of first reference.
	case numbered
	/// The number written in the id (`[^31]`, `[^k2-31]`), where it has one.
	case source
}

@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct Render: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "render",
		abstract: "Render a Markdown file to HTML, PDF, DOCX, Pages, or EPUB. Output format is inferred from -o extension or set via --format."
	)

	@Argument(help: "Path to a .md/.markdown file (HTML input is not supported). Omit when using --stdin.")
	var input: String?

	@Flag(name: .long, help: "Read Markdown from standard input instead of a file.")
	var stdin: Bool = false

	@Option(name: .shortAndLong, help: "Output path (.html, .pdf, .docx, .pages, or .epub). If omitted, defaults to input filename with the chosen extension (or output.html when using --stdin).")
	var output: String?

	@Option(name: .long, help: "Override output format (html|pdf|docx|pages|epub). If omitted, inferred from output extension; defaults to html.")
	var format: RenderOutputFormat?

	@Option(name: .long, help: "Paper size for PDF/HTML print CSS: a4, letter (default: a4).")
	var paper: PaperSize = .a4

	@Flag(name: .long, help: "Use landscape orientation (default: portrait).")
	var landscape: Bool = false

	@Flag(name: .long, inversion: .prefixedNo, help: "For PDF output, draw page numbers in the footer (default: on). Use --no-page-numbers to disable.")
	var pageNumbers: Bool = true

	@Flag(name: .long, help: "For PDF output, draw the document title and current chapter in the header. Chapters use --page-break-before, or h1 by default.")
	var runningHeads: Bool = false

	@Flag(name: .long, help: ArgumentHelp("For PDF output, classic book furniture: the book title on left (even) pages and the chapter on right (odd) pages, "
	                        + "page numbers on the outside edge, no running head on a page that opens a chapter."))
	var mirroredHeads: Bool = false

	@Flag(name: .long, help: ArgumentHelp("For PDF output, start page numbering at the first chapter heading (see --running-heads for the level): "
	                        + "the title page, imprint and contents carry no number, the first chapter page is 1, and the contents list those numbers."))
	var numberFromChapter: Bool = false

	@Option(name: .long, help: "For PDF, HTML, and Pages output, force a page break before every heading of this level (h1–h6). Use h2 to start each chapter on its own page. Omit to disable.")
	var pageBreakBefore: HeadingBreakLevel?

	@Option(name: .long, help: ArgumentHelp("For PDF output, start each chapter on a right (odd) or left (even) page, adding a blank page when needed "
	                        + "(counted, no running head or number). Level: --page-break-before, else --chapter-level."))
	var chapterStart: ChapterStart?

	@Flag(name: .long, help: "For Pages output, write a directory-package bundle instead of a single file.")
	var package: Bool = false

	@Option(name: .long, help: "For PDF output, the rendering engine: webkit (macOS only, full CSS) or swift (cross-platform, no WebKit). Defaults to webkit on macOS, swift elsewhere.")
	var engine: RenderEngine = .platformDefault

	@Flag(name: .long, help: ArgumentHelp("For PDF output, use fixed dates and a content-derived WebKit file ID. "
	                        + "SOURCE_DATE_EPOCH pins the dates when set; otherwise --deterministic uses the Unix epoch. Default: preserve engine metadata."))
	var deterministic: Bool = false

	@Option(name: .long, help: "For PDF output (swift engine), a TrueType/OpenType file used instead of the default sans-serif and serif. One file for bold and italic too; @font-face for families.")
	var font: String?

	@Flag(name: .long, help: "For HTML, PDF and EPUB output, make numeric citations clickable: a list item starting with [n] gets id=\"citation-n\" and every other [n] links to it.")
	var linkCitations: Bool = false

	@Option(name: .long, help: "For HTML and PDF output, footnote placement: section = per source block (default); end = all at the end; page = foot of the page (PDF).")
	var footnotes: FootnotePlacement = .section

	@Option(name: .long, help: "For HTML and PDF output, the footnote label: numbered = running number (default); source = the number in the id, so [^31] and [^k2-31] show 31.")
	var footnoteLabels: FootnoteLabels = .numbered

	@Flag(name: .long, help: "Typographic punctuation: curly quotes (style per --language), -- en dash, --- em dash, ... ellipsis. Code, URLs and footnote/citation markers stay as typed.")
	var smart: Bool = false

	// MARK: EPUB / shared options

	@Option(name: .long, help: ArgumentHelp("Custom CSS file for HTML, PDF, and EPUB (appended after the built-in styles, so its rules win). "
		+ "DOCX and Pages take its alert-box colours; Pages also takes text alignment and, for classes, the space above and title-page colours "
		+ "and font-weight (normal/bold keywords only; numeric weights are ignored)."))
	var css: String?

	@Option(name: .long, help: "For EPUB output, a cover image file (JPEG/PNG). Apple Books wants at least 1400px wide.")
	var cover: String?

	@Option(name: .long, help: "Document title for HTML, PDF, DOCX, and EPUB output. Defaults to the first top-level heading, or the input filename.")
	var title: String?

	@Flag(name: .long, help: """
		For HTML and PDF output, start with a title page built from --title, --subtitle, --series and --author \
		(like the EPUB title page). An opening H1 with the same text as the title is then left out of the body.
		""")
	var titlePage: Bool = false

	@Flag(name: .long, help: "For HTML and PDF output, add a contents page (after the title page, or at a `<!-- toc -->` line): the --chapter-level headings and --toc-depth levels below, as links.")
	var toc: Bool = false

	@Flag(name: .long, inversion: .prefixedNo, help: """
		For EPUB output, page through the contents after the title page (default). --no-toc-page leaves it out of the reading order; \
		the reading system's own contents list, built from the same nav document, still lists every chapter.
		""")
	var tocPage: Bool = true

	@Option(name: .long, help: ArgumentHelp("Contents title for HTML and PDF (with --toc) and EPUB output, such as Contents. "
	                        + "Defaults to the --language label, Table of Contents in English; the EPUB contents page's heading defaults to the book title."))
	var tocTitle: String?

	@Option(name: .long, help: "A subtitle shown under the title on the title page (EPUB, or HTML/PDF with --title-page) and added to the EPUB package metadata.")
	var subtitle: String?

	@Option(name: .long, help: "Document author for HTML, PDF, DOCX, and EPUB output. Repeat for multiple authors.")
	var author: [String] = []

	@Option(name: .long, help: ArgumentHelp("BCP-47 language tag: dc:language for EPUB, the PDF catalog /Lang, <html lang> and the --toc heading for HTML/PDF, "
	                        + "and the quote style for --smart (en “…”, de „…“, fr «…»). Default: en."))
	var language: String = "en"

	@Option(name: .long, help: "Stable EPUB identifier (dc:identifier). A later build with the same value is an update of this book. Default: a fresh urn:uuid:.")
	var identifier: String?

	@Option(name: .long, help: "ISBN-13, a second EPUB identifier (ONIX identifier-type 15). Example: 978-3-16-148410-0.")
	var isbn: String?

	@Option(name: .long, help: "Publisher (dc:publisher) for EPUB.")
	var publisher: String?

	@Option(name: .long, help: "Rights statement (dc:rights) for EPUB.")
	var rights: String?

	@Option(name: .customLong("description"), help: "Publication description (dc:description) for EPUB.")
	var publicationDescription: String?

	@Option(name: .long, help: "Series name. EPUB package metadata, and the title page (EPUB, or HTML/PDF with --title-page) between the subtitle and the author.")
	var series: String?

	@Option(name: .long, help: "Position of this book in --series (EPUB group-position), such as 1. Ignored without --series.")
	var seriesIndex: String?

	@Option(name: .long, help: "EPUB schema:accessMode. Repeat for each value, such as textual.")
	var accessMode: [String] = []

	@Option(name: .long, help: "EPUB schema:accessModeSufficient. Repeat for each value, such as textual.")
	var accessModeSufficient: [String] = []

	@Option(name: .long, help: "EPUB schema:accessibilityFeature. Repeat for each value, such as tableOfContents.")
	var accessibilityFeature: [String] = []

	@Option(name: .long, help: "EPUB schema:accessibilityHazard. Repeat for each value, such as none.")
	var accessibilityHazard: [String] = []

	@Option(name: .long, help: "EPUB schema:accessibilitySummary.")
	var accessibilitySummary: String?

	@Option(name: .long, help: "EPUB conformance claim (dcterms:conformsTo). Example: EPUB Accessibility 1.1 - WCAG 2.1 Level AA.")
	var conformsTo: String?

	@Option(name: .long, help: "Who certifies --conforms-to (a11y:certifiedBy) for EPUB.")
	var certifiedBy: String?

	@Option(name: .long, help: "The heading level (h1–h6) that starts each chapter file in EPUB output and is listed first in the HTML/PDF --toc. Default: h1.")
	var chapterLevel: HeadingBreakLevel = .h1

	@Option(name: .long, help: "How many heading levels below --chapter-level to nest under each chapter in the EPUB table of contents or the HTML/PDF --toc (0–5). Default: 0.")
	var tocDepth: Int = 0

	func run() async throws {
		#if os(macOS)
		guard #available(macOS 12.0, *) else {
			throw ValidationError("The render command requires macOS 12 or newer.")
		}
		#else
		if engine == .webkit {
			throw ValidationError("The webkit engine is only available on macOS; use --engine swift.")
		}
		#endif

		let rawMarkdown: String
		let baseURL: URL?

		if stdin {
			guard input == nil else {
				throw ValidationError("Provide either an input path or --stdin, not both.")
			}
			rawMarkdown = readAllStdin()
			baseURL = nil
		} else {
			guard let input else {
				throw ValidationError("Provide an input path, or use --stdin.")
			}
			let fileURL = resolvedFileURL(input)
			try Self.validateMarkdownInput(fileURL)
			guard FileManager.default.fileExists(atPath: fileURL.path) else {
				throw ValidationError("File not found: \(fileURL.path)")
			}
			rawMarkdown = try String(contentsOf: fileURL, encoding: .utf8)
			baseURL = fileURL.deletingLastPathComponent()
		}
		let markdownText = smart ? SmartPunctuation.apply(to: rawMarkdown, language: language) : rawMarkdown

		let chosenFormat = try resolvedFormat()
		let outputURL = try resolvedOutputURL(format: chosenFormat)
		let userCSS = try loadUserCSS()
		if linkCitations, chosenFormat == .docx || chosenFormat == .pages {
			FileHandle.standardError.write(Data("warning: --link-citations has no effect for \(extensionForFormat(chosenFormat)) output (HTML, PDF and EPUB only).\n".utf8))
		}
		if titlePage || toc, chosenFormat == .docx || chosenFormat == .pages {
			FileHandle.standardError.write(Data("warning: --title-page and --toc have no effect for \(extensionForFormat(chosenFormat)) output (HTML and PDF only).\n".utf8))
		}
		warnAboutUnusedPublicationOptions(format: chosenFormat)
		if chosenFormat == .html || chosenFormat == .pdf || chosenFormat == .epub {
			guard (0...5).contains(tocDepth) else {
				throw ValidationError("--toc-depth must be between 0 and 5, got \(tocDepth).")
			}
		}
		let resolvedTitle = title ?? inferTitle(from: markdownText, stripHeadingID: true)
			?? (input.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "Untitled")

		switch chosenFormat {
		case .html:
			let html = printHTML(markdownText, userCSS: userCSS, title: resolvedTitle, pageNumbers: .none)
			try writeString(html, to: outputURL)
			print(outputURL.path)
		case .pdf:
			let metadataDate = try PDFReproducibility.date(deterministic: deterministic)
			let warnings = RenderWarningReporter()
			let reportWarning: @Sendable (String) -> Void = { warnings.report($0) }
			// The contents' page numbers and the running chapter need the pagination:
			// render once with fixed-width placeholders, read where each heading
			// landed, then render again with the numbers (same layout, so the pages
			// don't move; margin boxes sit outside the body).
			let swiftHeads = engine == .swift && runningHeads
			let bookLayout = mirroredHeads || numberFromChapter
			let needsSecondPass = toc || swiftHeads || (engine == .swift && bookLayout)
			var rendered = try await renderPDF(html: printHTML(markdownText, userCSS: userCSS, title: resolvedTitle, pageNumbers: toc ? .placeholder : .none),
			                                   baseURL: baseURL, title: resolvedTitle, authors: author, userCSS: userCSS, warningHandler: reportWarning)
			if needsSecondPass {
				let level = runningHeadLevel
				let html0 = printHTML(markdownText, userCSS: userCSS, title: resolvedTitle, pageNumbers: .none)
				let headings = FrontMatterHTML.headings(in: html0)
				let chapterPage = SwiftPageFurniture.firstChapterPage(headings, level: level, anchorPages: rendered.anchorPages) ?? 0
				// The logical page counter is separate from the physical page: numbering
				// can start at the first chapter, and the contents list those numbers.
				let numberFrom = numberFromChapter ? chapterPage : 0
				let pages = SwiftPageFurniture.printedPages(rendered.anchorPages, offset: numberFrom)
				let html = printHTML(markdownText, userCSS: userCSS, title: resolvedTitle, pageNumbers: toc ? .resolved(pages) : .none)
				var strings: [String: [String]] = [:]
				if engine == .swift && bookLayout {
					strings = SwiftPageFurniture.bookStrings(headings, level: level, anchorPages: rendered.anchorPages, pageCount: rendered.pageCount,
					                                         title: resolvedTitle, mirrored: mirroredHeads, numberFrom: numberFrom,
					                                         firstHeadPage: mirroredHeads || numberFromChapter ? chapterPage : (titlePage ? 1 : 0))
				} else if swiftHeads {
					strings = SwiftPageFurniture.headStrings(FrontMatterHTML.headings(in: html), level: level, anchorPages: rendered.anchorPages,
					                                         pageCount: rendered.pageCount, title: resolvedTitle)
				}
				rendered = try await renderPDF(html: html, baseURL: baseURL, title: resolvedTitle, authors: author, userCSS: userCSS,
				                               pageStrings: strings, warningHandler: reportWarning)
			}
			#if os(macOS)
			if engine == .webkit, let metadataDate {
				rendered.data = try PDFCatalogLanguage.normalizingMetadata(in: rendered.data, date: metadataDate)
			}
			#else
			_ = metadataDate
			#endif
			try writeData(rendered.data, to: outputURL)
			print(outputURL.path)
		case .docx:
			try MarkdownToDocx.convert(markdownText, to: outputURL, pageSetup: docxPageSetup(), baseURL: baseURL,
			                           title: resolvedTitle, authors: author, alertColors: alertColors(from: userCSS))
			print(outputURL.path)
		case .pages:
			try MarkdownToPages.convert(markdownText, to: outputURL, packaging: package ? .package : .singleFile, baseURL: baseURL,
			                            pageBreakBeforeHeadingLevel: pageBreakBefore?.numericLevel, alertColors: alertColors(from: userCSS),
			                            textAlignment: userCSS.map(MarkdownTextAlignment.init(css:)) ?? .none,
			                            blockStyles: userCSS.map(MarkdownBlockStyles.init(css:)) ?? .none)
			print(outputURL.path)
		case .epub:
			try renderEPUB(markdownText, baseURL: baseURL, outputURL: outputURL, userCSS: userCSS, title: resolvedTitle)
			print(outputURL.path)
		}
	}

	// MARK: - HTML / PDF

	/// The heading level that starts a chapter: where the running head changes. With
	/// `--chapter-start` it is the level that heading break uses, `--chapter-level` by default.
	private var runningHeadLevel: Int {
		(chapterStart == nil ? pageBreakBefore?.numericLevel : (pageBreakBefore ?? chapterLevel).numericLevel) ?? 1
	}

	/// The print HTML, with the title page and contents when asked for.
	/// With `--title-page`, an opening H1 that reads the same as the title is left out of the body.
	func printHTML(_ markdown: String, userCSS: String?, title: String, pageNumbers: FrontMatter.PageNumbers) -> String {
		var frontMatter = FrontMatter()
		if titlePage {
			frontMatter.titlePage = FrontMatter.TitlePage(title: title, subtitle: subtitle, series: series, authors: author)
		}
		if toc {
			frontMatter.contents = FrontMatter.Contents(chapterLevel: chapterLevel.numericLevel, depth: tocDepth,
			                                            heading: filled(tocTitle) ?? FrontMatter.contentsHeading(forLanguage: language), pageNumbers: pageNumbers)
		}
		return markdownToHTML(markdown, paper: paper, landscape: landscape, passThroughRawHTML: true, pageBreakBefore: pageBreakBefore,
		                      chapterStart: chapterStart, chapterLevel: chapterLevel,
		                      extraCSS: userCSS, title: title, authors: author, linkCitations: linkCitations, footnotes: footnotes,
		                      footnoteLabels: footnoteLabels, language: language, frontMatter: titlePage || toc ? frontMatter : nil)
	}

	// MARK: - EPUB

	private func renderEPUB(_ markdown: String, baseURL: URL?, outputURL: URL, userCSS: String?, title: String) throws {
		var coverData: Data?
		var coverFilename: String?
		if let cover {
			let coverURL = resolvedFileURL(cover)
			guard FileManager.default.fileExists(atPath: coverURL.path) else {
				throw ValidationError("Cover image not found: \(coverURL.path)")
			}
			coverData = try Data(contentsOf: coverURL)
			coverFilename = coverURL.lastPathComponent
		}

		let metadata = epubMetadata(title: title, coverData: coverData, coverFilename: coverFilename)
		let options = EpubOptions(chapterLevel: chapterLevel.numericLevel, tocDepth: tocDepth, userCSS: userCSS, linkCitations: linkCitations,
		                          baseURL: baseURL, tocPage: tocPage, tocTitle: tocTitle)
		try MarkdownToEpub.convert(FrontMatterHTML.placeContentsMarker(in: markdown, keepFirst: false).markdown, to: outputURL, metadata: metadata, options: options)
	}

	/// Package metadata for an EPUB, including only the publication fields that were set.
	private func epubMetadata(title: String, coverData: Data?, coverFilename: String?) -> EpubMetadata {
		var metadata = EpubMetadata(
			title: title,
			subtitle: subtitle,
			authors: author,
			language: language,
			identifier: filled(identifier),
			coverImage: coverData,
			coverImageFilename: coverFilename)
		if filled(identifier) != nil { metadata.identifierType = "01" }
		metadata.isbn = isbn
		metadata.publisher = publisher
		metadata.rights = rights
		metadata.description = publicationDescription
		metadata.series = series
		metadata.seriesPosition = filled(series) == nil ? nil : seriesIndex
		metadata.accessibility = EpubMetadata.Accessibility(
			accessModes: accessMode,
			accessModesSufficient: accessModeSufficient,
			features: accessibilityFeature,
			hazards: accessibilityHazard,
			summary: accessibilitySummary,
			conformsTo: conformsTo,
			certifiedBy: certifiedBy)
		return metadata
	}

	/// EPUB-only options, and a series line or contents title a format won't show, are reported the way other ignored flags are.
	private func warnAboutUnusedPublicationOptions(format: RenderOutputFormat) {
		let epubOnly = filled(identifier) != nil || filled(isbn) != nil || filled(publisher) != nil
			|| filled(rights) != nil || filled(publicationDescription) != nil
			|| filled(accessibilitySummary) != nil || filled(conformsTo) != nil || filled(certifiedBy) != nil
			|| !accessMode.isEmpty || !accessModeSufficient.isEmpty
			|| !accessibilityFeature.isEmpty || !accessibilityHazard.isEmpty
		if epubOnly && format != .epub {
			let name = extensionForFormat(format)
			let message = "warning: --identifier, --isbn, --publisher, --rights, --description and the accessibility options "
				+ "have no effect for \(name) output (EPUB only).\n"
			FileHandle.standardError.write(Data(message.utf8))
		}
		if !tocPage && format != .epub {
			FileHandle.standardError.write(Data("warning: --no-toc-page has no effect for \(extensionForFormat(format)) output (EPUB only; use --toc for HTML and PDF).\n".utf8))
		}
		if filled(seriesIndex) != nil && filled(series) == nil {
			FileHandle.standardError.write(Data("warning: --series-index has no effect without --series.\n".utf8))
		}
		let showsSeries = format == .epub || (titlePage && (format == .html || format == .pdf))
		if filled(series) != nil && !showsSeries {
			let name = extensionForFormat(format)
			FileHandle.standardError.write(Data("warning: --series has no effect for \(name) output (EPUB, or HTML and PDF with --title-page).\n".utf8))
		}
		let showsContents = format == .epub || (toc && (format == .html || format == .pdf))
		if filled(tocTitle) != nil && !showsContents {
			let name = extensionForFormat(format)
			FileHandle.standardError.write(Data("warning: --toc-title has no effect for \(name) output (EPUB, or HTML and PDF with --toc).\n".utf8))
		}
	}

	/// A non-blank option, with surrounding whitespace removed.
	private func filled(_ value: String?) -> String? {
		guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
		return trimmed
	}

	/// The first top-level heading's plain text, used as the default document title.
	private func inferTitle(from markdown: String, stripHeadingID: Bool) -> String? {
		MarkdownToHTML.firstHeadingPlainText(markdown, stripHeadingID: stripHeadingID)
	}

	/// The alert colours of the `--css` file, for the writers that don't read CSS.
	private func alertColors(from css: String?) -> MarkdownAlertColors {
		css.map(MarkdownAlertColors.init(css:)) ?? .builtIn
	}

	/// Loads the `--css` file if given.
	private func loadUserCSS() throws -> String? {
		guard let css else { return nil }
		let cssURL = resolvedFileURL(css)
		guard FileManager.default.fileExists(atPath: cssURL.path) else {
			throw ValidationError("CSS file not found: \(cssURL.path)")
		}
		return try String(contentsOf: cssURL, encoding: .utf8)
	}

	// MARK: - Helpers

	/// Rejects input files that are clearly not Markdown, since they would otherwise be
	/// rendered as Markdown and show their raw source in the output.
	static func validateMarkdownInput(_ fileURL: URL) throws {
		let ext = fileURL.pathExtension.lowercased()
		if ext == "html" || ext == "htm" {
			throw ValidationError("HTML input is not supported: render takes a .md/.markdown file (or --stdin). Got '\(fileURL.lastPathComponent)'.")
		}
		let nonMarkdownExtensions: Set<String> = ["pdf", "docx", "pages", "epub", "xhtml", "png", "jpg", "jpeg", "gif", "zip"]
		guard !nonMarkdownExtensions.contains(ext) else {
			throw ValidationError("Unsupported input type '.\(ext)': render takes a .md/.markdown file (or --stdin).")
		}
	}

	private func resolvedFormat() throws -> RenderOutputFormat {
		if let format { return format }
		if let output {
			let ext = URL(fileURLWithPath: (output as NSString).expandingTildeInPath).pathExtension.lowercased()
			if ext == "pdf" { return .pdf }
			if ext == "html" || ext == "htm" { return .html }
			if ext == "docx" { return .docx }
			if ext == "pages" { return .pages }
			if ext == "epub" { return .epub }
			throw ValidationError("Cannot infer format from output extension '.\(ext)'. Use --format html|pdf|docx|pages|epub.")
		}
		return .html
	}

	private func resolvedOutputURL(format: RenderOutputFormat) throws -> URL {
		if let output {
			let expanded = (output as NSString).expandingTildeInPath
			return URL(fileURLWithPath: expanded)
		}

		if let input {
			let fileURL = resolvedFileURL(input)
			let ext = extensionForFormat(format)
			return fileURL.deletingPathExtension().appendingPathExtension(ext)
		}

		let ext = extensionForFormat(format)
		return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
			.appendingPathComponent("output")
			.appendingPathExtension(ext)
	}

	private func extensionForFormat(_ format: RenderOutputFormat) -> String {
		switch format {
		case .html: return "html"
		case .pdf: return "pdf"
		case .docx: return "docx"
		case .pages: return "pages"
		case .epub: return "epub"
		}
	}

	private func resolvedFileURL(_ path: String) -> URL {
		// Resolves relative paths against the current directory and recognizes
		// platform-native absolute paths (POSIX "/…" and Windows "C:\…" / UNC).
		URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
	}

	private func readAllStdin() -> String {
		var lines: [String] = []
		while let line = readLine(strippingNewline: false) {
			lines.append(line)
		}
		return lines.joined()
	}

	private func writeString(_ s: String, to url: URL) throws {
		let dir = url.deletingLastPathComponent()
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		try s.write(to: url, atomically: true, encoding: .utf8)
	}

	private func docxPageSetup() -> DocxPageSetup {
		switch (paper, landscape) {
		case (.a4, false):     return .a4
		case (.a4, true):      return .a4Landscape
		case (.letter, false): return .letter
		case (.letter, true):  return .letterLandscape
		}
	}

	#if os(macOS)
	private func pageSize(userCSS: String?) -> CGSize {
		let size = paper.pointSize
		if let userCSS, let sized = PageSizeRule.pointSize(in: userCSS, fallback: (size.width, size.height)) {
			return CGSize(width: sized.width, height: sized.height)
		}
		if landscape {
			return CGSize(width: size.height, height: size.width)
		}
		return CGSize(width: size.width, height: size.height)
	}
	#endif

	/// A rendered PDF and the zero-based page each in-document anchor landed on.
	private typealias PDFOutput = (data: Data, anchorPages: [String: Int], pageCount: Int)

	@MainActor
	@available(macOS 12.0, *)
	private func renderPDF(html: String, baseURL: URL?, title: String, authors: [String], userCSS: String?, pageStrings: [String: [String]] = [:],
	                       warningHandler: (@Sendable (String) -> Void)? = nil) async throws -> PDFOutput {
		if engine == .swift {
			return try await renderPDFSwift(html: html, baseURL: baseURL, title: title, authors: authors, pageStrings: pageStrings, warningHandler: warningHandler)
		}
		#if os(macOS)
		// If we have a baseURL (file input), write HTML next to source so local images can load.
		// Otherwise, render from an HTML string.
		if let baseURL {
			let tempHTML = baseURL.appendingPathComponent(".\(UUID().uuidString).html")
			try html.write(to: tempHTML, atomically: true, encoding: .utf8)
			defer { try? FileManager.default.removeItem(at: tempHTML) }

			let browser = WebKitBrowser(fileURL: tempHTML, readAccessRoot: baseURL)
			browser.frameSize = pageSize(userCSS: userCSS)
			browser.preserveFrameHeight = true
			await browser.waitForLoadCompletion()
			return try await decoratedPDF(from: browser, title: title, authors: authors, userCSS: userCSS, warningHandler: warningHandler)
		} else {
			let browser = WebKitBrowser(htmlString: html, baseURL: nil)
			browser.frameSize = pageSize(userCSS: userCSS)
			browser.preserveFrameHeight = true
			await browser.waitForLoadCompletion()
			return try await decoratedPDF(from: browser, title: title, authors: authors, userCSS: userCSS, warningHandler: warningHandler)
		}
		#else
		throw ValidationError("The webkit engine is only available on macOS; use --engine swift.")
		#endif
	}

	#if os(macOS)
	@MainActor
	private func decoratedPDF(from browser: WebKitBrowser, title: String, authors: [String], userCSS: String?,
	                          warningHandler: (@Sendable (String) -> Void)?) async throws -> PDFOutput {
		let size = pageSize(userCSS: userCSS)
		browser.pageSideMargins = userCSS.flatMap { PageSizeRule.sideMargins(in: $0) }
		let preparation = try await browser.preparePageFurniture(paperSize: size, footer: pageNumbers,
		                                                        header: runningHeads, headingLevel: runningHeadLevel,
		                                                        collectChapters: numberFromChapter,
		                                                        measurePrintableArea: footnotes == .page)
		let headings = try await browser.outlineHeadings()
		var namedPages: WebKitNamedPages?
		if let userCSS {
			let paper = paper.pointSize
			let found = WebKitNamedPages(css: userCSS, fallback: (paper.width, paper.height))
			if !found.isEmpty { namedPages = found }
		}
		let exported = try await browser.exportPaginatedPDFDataWithBlankPages(paperSize: size, namedPages: namedPages)
		let titleSection = preparation.titleStart.map { ($0, preparation.titleEnd) }
		let groups = try await browser.matchingPrintStyleGroups(MarginBoxTypography.groupingConditions(css: userCSS ?? ""))
		let typography = MarginBoxTypography(css: userCSS, rootFontSize: preparation.rootFontSize, matchingGroups: groups)
		let data = try PDFPageFurniture.add(to: exported.data, pageNumbers: pageNumbers, title: runningHeads ? title : nil,
		                                    margins: browser.printedPageMargins, typography: typography, pageNames: browser.printedPageNames,
		                                    mirrored: mirroredHeads, numberFromChapter: numberFromChapter,
		                                    headings: preparation.headings, titleSection: titleSection,
		                                    outline: PDFOutlineBuilder.entries(for: headings, in: exported.data), blankPages: exported.blankPages,
		                                    warningHandler: warningHandler)
			.settingPDFMetadata(title: title, authors: authors, language: language, date: PDFReproducibility.date(deterministic: deterministic))
		return (data, exported.anchorPages, 0)
	}
	#endif

	/// Renders the print HTML to a PDF via the cross-platform SwiftTextRender engine.
	@available(macOS 12.0, *)
	private func renderPDFSwift(html: String, baseURL: URL?, title: String, authors: [String], pageStrings: [String: [String]],
	                            warningHandler: (@Sendable (String) -> Void)?) async throws -> PDFOutput {
		let size = paper.pointSize
		let widthPoints = landscape ? size.height : size.width
		let heightPoints = landscape ? size.width : size.height
		var options = RenderOptions()
		options.metadataDate = try PDFReproducibility.date(deterministic: deterministic)
		options.pageWidthPx = widthPoints / 0.75 // points → CSS pixels
		options.pageHeightPx = heightPoints / 0.75
		options.pageStrings = pageStrings
		options.pageFootnotes = footnotes == .page
		// Embed every face: print preflight (PDF/A, PDF/X, print-on-demand) rejects unembedded fonts.
		let fonts = FontBook()
		fonts.embedsStandardFaces = true
		if let font {
			do {
				try fonts.setOverrideFont(data: Data(contentsOf: URL(fileURLWithPath: (font as NSString).expandingTildeInPath)))
			} catch {
				throw ValidationError("Cannot use --font \(font): \(error.localizedDescription)")
			}
		}
		// Defaults precede document/author CSS; generated content stays after it.
		var html = html
		if let defaults = SwiftPageFurniture.defaultsCSS(pageNumbers: pageNumbers, heads: runningHeads, mirrored: mirroredHeads),
		   let head = html.range(of: "<head>") {
			html.insert(contentsOf: "\n<style>\(defaults)</style>", at: head.upperBound)
		}
		let furniture = mirroredHeads || numberFromChapter
			? SwiftPageFurniture.bookCSS(mirrored: mirroredHeads, numbers: pageNumbers, heads: runningHeads)
			: SwiftPageFurniture.css(pageNumbers: pageNumbers, heads: runningHeads, hasTitlePage: titlePage)
		let rendered = try await HTMLRenderer.renderPDFWithAnchors(html: html, css: furniture.map { [$0] } ?? [], fonts: fonts, baseURL: baseURL,
		                                                           options: options, title: title, authors: authors, language: language, warningHandler: warningHandler)
		return (rendered.data, rendered.anchorPages, rendered.pageCount)
	}

	private func writeData(_ data: Data, to url: URL) throws {
		let dir = url.deletingLastPathComponent()
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		try data.write(to: url)
	}
}

/// Shared across pagination passes and actor boundaries; the lock protects all
/// access to the warning set and serializes stderr writes.
private final class RenderWarningReporter: @unchecked Sendable {
	private let lock = NSLock()
	private var reported = Set<String>()

	func report(_ warning: String) {
		lock.lock()
		defer { lock.unlock() }
		guard reported.insert(warning).inserted else { return }
		FileHandle.standardError.write(Data("swifttext: warning: \(warning)\n".utf8))
	}
}

#if os(macOS)
private extension Data {
	/// Applies metadata after WebKit's print pipeline has produced the PDF while
	/// preserving its existing producer and date attributes.
	func settingPDFMetadata(title: String, authors: [String], language: String, date: Date?) -> Data {
		guard let document = PDFDocument(data: self) else { return self }
		var attributes = document.documentAttributes ?? [:]
		attributes[PDFDocumentAttribute.titleAttribute] = title
		if let date {
			attributes[PDFDocumentAttribute.creationDateAttribute] = date
			attributes[PDFDocumentAttribute.modificationDateAttribute] = date
		}
		if !authors.isEmpty {
			attributes[PDFDocumentAttribute.authorAttribute] = authors.joined(separator: "; ")
		}
		document.documentAttributes = attributes
		let rewritten = document.dataRepresentation() ?? self
		return PDFCatalogLanguage.settingLanguage(language, in: rewritten)
	}
}
#endif
