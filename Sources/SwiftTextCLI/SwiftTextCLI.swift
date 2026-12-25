//
//  SwiftTextCLI.swift
//  SwiftText
//
//  Created by Oliver Drobnik on 09.12.24.
//

import ArgumentParser
import Foundation
// URLSession lives in FoundationNetworking on Linux/Windows (the `html` command
// fetches remote pages); it's part of Foundation on Apple platforms.
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftTextHTML
import SwiftTextDOCX
import SwiftTextPages
import SwiftTextNumbers
import SwiftTextKeynote
#if os(macOS)
import ImageIO
import PDFKit
import SwiftTextPDF
import SwiftTextOCR
import UniformTypeIdentifiers
#if canImport(Vision)
import Vision
#endif
#endif

// Subcommands available on the current platform. OCR (Vision) and Overlay (Vision
// + CoreGraphics rasterization) are macOS-only; everything else — the iWork/DOCX/
// HTML readers and the Markdown/HTML → PDF/DOCX/Pages renderers — is cross-platform
// (the `pdf`/`render` commands use the pure-Swift engine off macOS).
#if os(macOS)
let swiftTextSubcommands: [any ParsableCommand.Type] =
	[OCR.self, Docx.self, Pages.self, Numbers.self, Keynote.self, HTML.self, Overlay.self, PDF.self, Render.self]
let swiftTextDefaultSubcommand: (any ParsableCommand.Type)? = OCR.self
#else
let swiftTextSubcommands: [any ParsableCommand.Type] =
	[Docx.self, Pages.self, Numbers.self, Keynote.self, HTML.self, PDF.self, Render.self]
let swiftTextDefaultSubcommand: (any ParsableCommand.Type)? = nil
#endif

// `swifttext` is a desktop command-line tool (macOS/Linux/Windows). The package's
// aggregate Xcode scheme still compiles this executable target for the iOS/tvOS/
// watchOS simulator, where a CLI has no use and the version-generator plugin's
// prebuild output (`swiftTextVersion`) isn't wired into the xcodebuild build. Stand
// in a trivial `@main` there so `swift build` on the desktop platforms gets the real
// tool while the Apple-cross-compile scheme still links.
#if os(macOS) || os(Linux) || os(Windows)
@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
@main
struct SwiftTextCLI: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "swifttext",
		abstract: "Extract text from HTML, PDF, image, DOCX, Pages, Numbers, or Keynote sources, and render Markdown/HTML to PDF, DOCX, or Pages.",
		version: swiftTextVersion,
		subcommands: swiftTextSubcommands,
		defaultSubcommand: swiftTextDefaultSubcommand
	)
}
#else
@main
enum SwiftTextCLIStub {
	static func main() {
		fatalError("swifttext is a desktop command-line tool and is not available on this platform.")
	}
}
#endif

#if os(macOS)
@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct OCR: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "ocr",
		abstract: "Extract text (or Markdown when segmented) from PDFs or images."
	)

	@Argument(help: "Path to the PDF or image file.")
	var path: String

	@Flag(name: .shortAndLong, help: "Output each line separately instead of formatted text.")
	var lines: Bool = false

	@Flag(name: .shortAndLong, help: "Use Vision document segmentation and emit Markdown (lists/tables/images).")
	var markdown: Bool = false

	@Option(name: .long, help: "Directory to save detected images (photos, charts) as PNG files. Works in plain and Markdown mode.")
	var saveImages: String?

	@Option(name: .shortAndLong, help: "Write output to a file instead of stdout.")
	var outputPath: String?

	@Flag(name: .long, help: "For PDFs: rasterize each page and run Vision, ignoring any embedded text layer.")
	var forceOcr: Bool = false

	@Option(name: .long, help: "Rasterization resolution for PDF pages that are OCRed.")
	var dpi: Int = 300

	@Option(name: .long, help: "Recognition language hint for Vision, e.g. de or en-US. Repeatable or comma-separated (--language de,en).")
	var language: [String] = []

	private var recognitionLanguages: [String] { RecognitionLanguages.parse(language) }

	func validate() throws {
		guard dpi > 0 else {
			throw ValidationError("--dpi must be greater than zero.")
		}
		let supported = RecognitionLanguages.supported
		let unsupported = RecognitionLanguages.unsupported(language, supported: supported)
		if !unsupported.isEmpty {
			throw ValidationError("Unsupported --language: \(unsupported.joined(separator: ", ")). Supported: \(supported.joined(separator: ", ")).")
		}
	}

	func run() async throws {
		let fileURL = resolvedURL(from: path)
		guard FileManager.default.fileExists(atPath: fileURL.path) else {
			throw ValidationError("File not found: \(fileURL.path)")
		}

		let ext = fileURL.pathExtension.lowercased()
		if ["png", "jpg", "jpeg", "heic", "tif", "tiff"].contains(ext) {
			let result = try await processImage(at: fileURL)
			try writeOutputIfNeeded(result)
		} else {
			let result = try await processPDF(at: fileURL)
			try writeOutputIfNeeded(result)
		}
	}

	private func processPDF(at url: URL) async throws -> String {
		guard let pdfDocument = PDFDocument(url: url) else {
			throw ValidationError("Could not open PDF file: \(url.path)")
		}

		if markdown {
			guard #available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *) else {
				throw ValidationError("Vision document segmentation is unavailable on this platform.")
			}
			var (pages, imageLookup) = try await semanticMarkdownPages(
				for: pdfDocument, dpi: CGFloat(dpi), forceOCR: forceOcr, languages: recognitionLanguages,
				saveImages: saveImagesIfNeeded(images:pageIndex:))
			return DocumentBlockMarkdownRenderer.markdown(fromPages: pages) { block, pageIndex in
				imageLookup.pop(for: block, pageIndex: pageIndex)
			}
		}

		if saveImages != nil {
			guard #available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *) else {
				throw ValidationError("Saving images requires Vision document segmentation, which is unavailable on this platform.")
			}
			for pageIndex in 0..<pdfDocument.pageCount {
				guard let page = pdfDocument.page(at: pageIndex) else { continue }
				// A page without detectable structure simply has no images to save.
				let semantics = try await readingPage(pageIndex) {
					try await structureIfAny {
						try await page.documentSemantics(dpi: CGFloat(dpi), applyPostProcessing: false, languages: recognitionLanguages)
					}
				}
				guard let semantics else { continue }
				_ = try saveImagesIfNeeded(images: semantics.images, pageIndex: pageIndex)
			}
		}

		let textLines = try pdfDocument.textLinesThrowing(forceOCR: forceOcr, dpi: CGFloat(dpi), languages: recognitionLanguages)
		if lines {
			return textLines.map(\.combinedText).joined(separator: "\n")
		}

		return textLines.string()
	}

	private func processImage(at url: URL) async throws -> String {
		guard
			let source = CGImageSourceCreateWithURL(url as CFURL, nil),
			let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
		else {
			throw ValidationError("Could not decode image: \(url.path)")
		}

		let pageSize = CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))

		if markdown {
			if #available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *) {
				let textLines = try cgImage.textLinesThrowing(imageSize: pageSize, languages: recognitionLanguages)
				let (blocks, lookup) = try await semanticMarkdownBlocks(for: cgImage, pageSize: pageSize, textLines: textLines)
				var imageLookup = lookup
				return DocumentBlockMarkdownRenderer.markdown(
					from: blocks,
					textLines: convertToDocumentBlockLines(textLines)
				) { block in
					imageLookup.pop(for: block)
				}
			} else {
				throw ValidationError("Vision document segmentation is unavailable on this platform.")
			}
		}

		if saveImages != nil {
			guard #available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *) else {
				throw ValidationError("Saving images requires Vision document segmentation, which is unavailable on this platform.")
			}
			do {
				let semantics = try await documentSemantics(from: cgImage, applyPostProcessing: false, languages: recognitionLanguages)
				_ = try saveImagesIfNeeded(images: semantics.images)
			} catch DocumentScannerError.unrecognizedDocument {
				// A page without detectable structure simply has no images to save.
			}
		}

		// Non-markdown: fallback to OCR lines
		let textLines = try cgImage.textLinesThrowing(imageSize: pageSize, languages: recognitionLanguages)
		if lines {
			return textLines.map(\.combinedText).joined(separator: "\n")
		}

		return textLines.string()
	}

	private func saveImagesIfNeeded(images: [DocumentImage], pageIndex: Int? = nil) throws -> ImageLookup {
		guard let savePath = saveImages else { return ImageLookup(storage: [:]) }

		var isDirectory: ObjCBool = false
		let expanded = (savePath as NSString).expandingTildeInPath
		if !FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) {
			try FileManager.default.createDirectory(atPath: expanded, withIntermediateDirectories: true)
		}

		let baseURL = URL(fileURLWithPath: expanded, isDirectory: true)
		var lookup: [String: [String]] = [:]

		for (index, image) in images.enumerated() {
			let filename: String
			if let pageIndex {
				filename = "page-\(pageIndex + 1)-image-\(index + 1).png"
			} else {
				filename = "image-\(index + 1).png"
			}

			let destinationURL = baseURL.appendingPathComponent(filename)
			try writePNG(image.image, to: destinationURL)

			let key = ImageLookup.key(for: image.bounds, pageIndex: pageIndex ?? 0)
			lookup[key, default: []].append(destinationURL.path)
		}

		return ImageLookup(storage: lookup)
	}

	private func writePNG(_ cgImage: CGImage, to url: URL) throws {
		guard #available(iOS 14.0, tvOS 14.0, macOS 11.0, *) else {
			throw ValidationError("PNG export requires a newer platform.")
		}
		guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
			throw ValidationError("Unable to create image destination at \(url.path)")
		}
		CGImageDestinationAddImage(destination, cgImage, nil)
		if !CGImageDestinationFinalize(destination) {
			throw ValidationError("Failed to save image at \(url.path)")
		}
	}

	private func writeOutputIfNeeded(_ contents: String) throws {
		if let outputPath {
			let expanded = (outputPath as NSString).expandingTildeInPath
			let url = URL(fileURLWithPath: expanded)
			let dir = url.deletingLastPathComponent()
			try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
			try contents.write(to: url, atomically: true, encoding: .utf8)
			return
		}

		print(contents)
	}

	@available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *)
	private func semanticMarkdownBlocks(for cgImage: CGImage, pageSize: CGSize, textLines: [TextLine]) async throws -> ([DocumentBlock], ImageLookup) {
		let semantics = try await documentSemantics(from: cgImage, applyPostProcessing: false, languages: recognitionLanguages)
		let grouped = TextLineSemanticComposer.composeBlocks(
			from: textLines,
			semantics: semantics,
			layoutSize: pageSize
		)
		let lookup = try saveImagesIfNeeded(images: semantics.images)
		return (grouped, lookup)
	}
}
#endif

@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct HTML: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "html",
		abstract: "Extract text or Markdown from HTML sources."
	)

	@Argument(help: "Path or URL to an HTML file or page.")
	var source: String

	@Flag(name: .shortAndLong, help: "Output Markdown instead of plain text.")
	var markdown: Bool = false

	@Option(name: .shortAndLong, help: "Write output to a file instead of stdout.")
	var outputPath: String?

	@Option(name: .long, help: "Directory to save downloaded images when using Markdown output.")
	var saveImages: String?

	@Flag(name: .long, help: "Extract only the main content, dropping navigation, cookie banners, sidebars and footers.")
	var mainContent: Bool = false

	@Flag(name: .long, help: "Load HTML via WebKit before parsing (macOS only).")
	var webkit: Bool = false

	@Flag(name: .long, help: "When using --webkit, export a PDF and parse that instead of HTML.")
	var viaPdf: Bool = false

	@Option(name: .long, help: "Force character set for decoding HTML (e.g. utf-8, iso-8859-1, windows-1252). Not supported with --webkit.")
	var charset: String?

	func run() async throws {
		if viaPdf && !webkit {
			throw ValidationError("--via-pdf requires --webkit.")
		}

		if charset != nil && webkit {
			throw ValidationError("--charset is not supported with --webkit (WebKit returns UTF-8 HTML).")
		}

		if webkit && viaPdf {
			#if os(macOS)
			let pdfURL = try await loadPDFViaWebKit(from: source)
			defer { try? FileManager.default.removeItem(at: pdfURL) }
			let output = try await processPDF(at: pdfURL)
			try writeOutputIfNeeded(output)
			return
			#else
			throw ValidationError("WebKit loading is only available on macOS.")
			#endif
		}

		let document: HTMLDocument
		if webkit {
			#if os(macOS)
			// The same path `HTMLDocument(url:executingJavaScript:)` gives library
			// callers — not a second implementation of the settling heuristic.
			// `resolveWebKitURL` returns the load URL as its own base, which is what
			// that initializer uses, so relative links resolve exactly as before.
			// The explicit timeout preserves the CLI's existing 30 s budget rather
			// than taking the initializer's app-oriented 10 s default.
			let (url, _) = try await resolveWebKitURL(from: source)
			document = try await HTMLDocument(url: url, executingJavaScript: true, timeout: 30)
			#else
			throw ValidationError("WebKit loading is only available on macOS.")
			#endif
		} else {
			let (data, baseURL) = try await loadHTMLData(from: source)
			let forcedEncoding: String.Encoding?
			if let charset {
				forcedEncoding = stringEncoding(for: charset)
				if forcedEncoding == nil {
					throw ValidationError("Unknown/unsupported charset: \(charset)")
				}
			} else {
				forcedEncoding = nil
			}
			document = try await HTMLDocument(data: data, baseURL: baseURL, encoding: forcedEncoding)
		}
		let scope: ContentScope = mainContent ? .mainContent : .wholeDocument
		let output: String
		if markdown {
			let folderURL = resolveOutputDirectory(from: saveImages)
			output = try await document.markdown(saveImagesAt: folderURL, scope: scope)
		} else {
			output = document.text(scope: scope)
		}
		try writeOutputIfNeeded(output)
	}

	private func loadHTMLData(from source: String) async throws -> (Data, URL?) {
		if let url = URL(string: source), let scheme = url.scheme?.lowercased() {
			if scheme == "http" || scheme == "https" {
				let data = try await fetchData(from: url)
				return (data, url)
			}
			if url.isFileURL {
				return (try Data(contentsOf: url), url)
			}
		}

		let expanded = (source as NSString).expandingTildeInPath
		let fileURL = URL(fileURLWithPath: expanded)
		guard FileManager.default.fileExists(atPath: fileURL.path) else {
			throw ValidationError("File not found: \(fileURL.path)")
		}
		return (try Data(contentsOf: fileURL), fileURL)
	}

	#if os(macOS)
	@MainActor
	private func loadPDFViaWebKit(from source: String) async throws -> URL {
		guard #available(macOS 12.0, *) else {
			throw ValidationError("WebKit PDF export requires macOS 12 or newer.")
		}

		let (url, _) = try await resolveWebKitURL(from: source)
		let browser = WebKitBrowser(url: url)
		await browser.waitForLoadCompletion()

		let tempURL = FileManager.default.temporaryDirectory
			.appendingPathComponent(UUID().uuidString)
			.appendingPathExtension("pdf")
		try await browser.exportPDF(to: tempURL)
		return tempURL
	}

	@MainActor
	private func resolveWebKitURL(from source: String) async throws -> (URL, URL?) {
		if let parsedURL = URL(string: source), let scheme = parsedURL.scheme?.lowercased() {
			if scheme == "http" || scheme == "https" {
				return (parsedURL, parsedURL)
			}
			if parsedURL.isFileURL {
				return (parsedURL, parsedURL)
			}
			throw ValidationError("Unsupported URL scheme: \(scheme)")
		}

		let expanded = (source as NSString).expandingTildeInPath
		let fileURL = URL(fileURLWithPath: expanded)
		guard FileManager.default.fileExists(atPath: fileURL.path) else {
			throw ValidationError("File not found: \(fileURL.path)")
		}
		return (fileURL, fileURL)
	}
	#endif

	private func fetchData(from url: URL) async throws -> Data {
		try await withCheckedThrowingContinuation { continuation in
			let task = URLSession.shared.dataTask(with: url) { data, _, error in
				if let error {
					continuation.resume(throwing: error)
					return
				}

				guard let data else {
					continuation.resume(throwing: ValidationError("No data received from \(url.absoluteString)"))
					return
				}

				continuation.resume(returning: data)
			}
			task.resume()
		}
	}

	// macOS-only: the `--via-pdf` path exports the page to PDF via WebKit and
	// segments it with Vision (PDFKit + ImageIO). Unavailable off macOS.
	#if os(macOS)
	private func processPDF(at url: URL) async throws -> String {
		guard let pdfDocument = PDFDocument(url: url) else {
			throw ValidationError("Could not open PDF file: \(url.path)")
		}

		if markdown {
			guard #available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *) else {
				throw ValidationError("Vision document segmentation is unavailable on this platform.")
			}
			var (pages, imageLookup) = try await semanticMarkdownPages(
				for: pdfDocument, saveImages: saveImagesIfNeeded(images:pageIndex:))
			return DocumentBlockMarkdownRenderer.markdown(fromPages: pages) { block, pageIndex in
				imageLookup.pop(for: block, pageIndex: pageIndex)
			}
		}

		let textLines = try pdfDocument.textLinesThrowing()
		return textLines.string()
	}

	private func saveImagesIfNeeded(images: [DocumentImage], pageIndex: Int? = nil) throws -> ImageLookup {
		guard let savePath = saveImages else { return ImageLookup(storage: [:]) }

		var isDirectory: ObjCBool = false
		let expanded = (savePath as NSString).expandingTildeInPath
		if !FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory) {
			try FileManager.default.createDirectory(atPath: expanded, withIntermediateDirectories: true)
		}

		let baseURL = URL(fileURLWithPath: expanded, isDirectory: true)
		var lookup: [String: [String]] = [:]

		for (index, image) in images.enumerated() {
			let filename: String
			if let pageIndex {
				filename = "page-\(pageIndex + 1)-image-\(index + 1).png"
			} else {
				filename = "image-\(index + 1).png"
			}

			let destinationURL = baseURL.appendingPathComponent(filename)
			try writePNG(image.image, to: destinationURL)

			let key = ImageLookup.key(for: image.bounds, pageIndex: pageIndex ?? 0)
			lookup[key, default: []].append(destinationURL.path)
		}

		return ImageLookup(storage: lookup)
	}

	private func writePNG(_ cgImage: CGImage, to url: URL) throws {
		guard #available(iOS 14.0, tvOS 14.0, macOS 11.0, *) else {
			throw ValidationError("PNG export requires a newer platform.")
		}
		guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
			throw ValidationError("Unable to create image destination at \(url.path)")
		}
		CGImageDestinationAddImage(destination, cgImage, nil)
		if !CGImageDestinationFinalize(destination) {
			throw ValidationError("Failed to save image at \(url.path)")
		}
	}

	#endif

	private func writeOutputIfNeeded(_ contents: String) throws {
		if let outputPath {
			let expanded = (outputPath as NSString).expandingTildeInPath
			let url = URL(fileURLWithPath: expanded)
			let dir = url.deletingLastPathComponent()
			try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
			try contents.write(to: url, atomically: true, encoding: .utf8)
			return
		}

		print(contents)
	}

	private func resolveOutputDirectory(from path: String?) -> URL? {
		guard let path, !path.isEmpty else {
			return nil
		}

		let expanded = (path as NSString).expandingTildeInPath
		return URL(fileURLWithPath: expanded, isDirectory: true)
	}
}

@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct Docx: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "docx",
		abstract: "Extract text from DOCX files."
	)

	@Argument(help: "Path to the DOCX file.")
	var path: String

	@Flag(name: .shortAndLong, help: "Output Markdown with headings and lists.")
	var markdown: Bool = false

	@Option(name: .shortAndLong, help: "Write output to a file instead of stdout.")
	var outputPath: String?

	@Flag(name: .long, help: "Extract embedded images to the output directory or current directory.")
	var saveImages: Bool = false

	func run() async throws {
		let fileURL = resolvedURL(from: path)
		guard FileManager.default.fileExists(atPath: fileURL.path) else {
			throw ValidationError("File not found: \(fileURL.path)")
		}

		let docx = try DocxFile(url: fileURL)
		let output = markdown ? docx.markdown() : docx.plainText()
		if !output.isEmpty {
			try writeOutputIfNeeded(output)
		}

		if saveImages {
			let destination = resolvedImageDirectory()
			_ = try docx.extractImages(to: destination)
		}
	}

	private func writeOutputIfNeeded(_ contents: String) throws {
		if let outputPath {
			let expanded = (outputPath as NSString).expandingTildeInPath
			let url = URL(fileURLWithPath: expanded)
			let dir = url.deletingLastPathComponent()
			try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
			try contents.write(to: url, atomically: true, encoding: .utf8)
			return
		}

		print(contents)
	}

	private func resolvedImageDirectory() -> URL {
		if let outputPath {
			let expanded = (outputPath as NSString).expandingTildeInPath
			return URL(fileURLWithPath: expanded).deletingLastPathComponent()
		}

		return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
	}
}

@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct Pages: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "pages",
		abstract: "Extract text from Apple Pages (iWork) files."
	)

	@Argument(help: "Path to the .pages file.")
	var path: String

	@Flag(name: .shortAndLong, help: "Output Markdown with inferred headings.")
	var markdown: Bool = false

	@Option(name: .shortAndLong, help: "Write output to a file instead of stdout.")
	var outputPath: String?

	@Flag(name: .long, help: "Extract embedded images to the output directory or current directory.")
	var saveImages: Bool = false

	func run() async throws {
		let fileURL = resolvedURL(from: path)
		guard FileManager.default.fileExists(atPath: fileURL.path) else {
			throw ValidationError("File not found: \(fileURL.path)")
		}

		let pages = try PagesFile(url: fileURL)
		// Writing to a .md file implies Markdown, matching how `render` infers its
		// format from the -o extension — plain text into report.md is never intended.
		let extensionImpliesMarkdown = outputPath.map {
			["md", "markdown"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased())
		} ?? false
		let output = markdown || extensionImpliesMarkdown ? pages.markdown() : pages.plainText()
		if !output.isEmpty {
			try writeOutputIfNeeded(output)
		}

		if saveImages {
			let destination = resolvedImageDirectory()
			_ = try pages.extractImages(to: destination)
		}
	}

	private func writeOutputIfNeeded(_ contents: String) throws {
		if let outputPath {
			let expanded = (outputPath as NSString).expandingTildeInPath
			let url = URL(fileURLWithPath: expanded)
			let dir = url.deletingLastPathComponent()
			try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
			try contents.write(to: url, atomically: true, encoding: .utf8)
			return
		}

		print(contents)
	}

	private func resolvedImageDirectory() -> URL {
		if let outputPath {
			let expanded = (outputPath as NSString).expandingTildeInPath
			return URL(fileURLWithPath: expanded).deletingLastPathComponent()
		}

		return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
	}
}

@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct Numbers: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "numbers",
		abstract: "Extract tables from Apple Numbers (iWork) spreadsheets as Markdown, HTML, or TSV."
	)

	@Argument(help: "Path to the .numbers file.")
	var path: String

	@Flag(name: .shortAndLong, help: "Output GitHub-flavored Markdown tables.")
	var markdown: Bool = false

	@Flag(name: .long, help: "Output HTML tables.")
	var html: Bool = false

	@Flag(name: .long, help: "Output JSON (sheets of tables) for programmatic use.")
	var json: Bool = false

	@Option(name: .shortAndLong, help: "Write output to a file instead of stdout.")
	var outputPath: String?

	func run() async throws {
		let fileURL = resolvedURL(from: path)
		guard FileManager.default.fileExists(atPath: fileURL.path) else {
			throw ValidationError("File not found: \(fileURL.path)")
		}
		guard [markdown, html, json].filter({ $0 }).count <= 1 else {
			throw ValidationError("Choose at most one of --markdown / --html / --json.")
		}

		let numbers = try NumbersFile(url: fileURL)
		let output = markdown ? numbers.markdown() : html ? numbers.html() : json ? try numbers.json() : numbers.plainText()
		if !output.isEmpty {
			try writeOutputIfNeeded(output)
		}
	}

	private func writeOutputIfNeeded(_ contents: String) throws {
		if let outputPath {
			let expanded = (outputPath as NSString).expandingTildeInPath
			let url = URL(fileURLWithPath: expanded)
			let dir = url.deletingLastPathComponent()
			try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
			try contents.write(to: url, atomically: true, encoding: .utf8)
			return
		}

		print(contents)
	}
}

@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct Keynote: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "keynote",
		abstract: "Extract slide text from Apple Keynote (iWork) presentations as Markdown, JSON, or text."
	)

	@Argument(help: "Path to the .key file.")
	var path: String

	@Flag(name: .shortAndLong, help: "Output Markdown (one heading per slide, body as bullets).")
	var markdown: Bool = false

	@Flag(name: .long, help: "Output JSON (slides of title/body/notes) for programmatic use.")
	var json: Bool = false

	@Option(name: .shortAndLong, help: "Write output to a file instead of stdout.")
	var outputPath: String?

	func run() async throws {
		let fileURL = resolvedURL(from: path)
		guard FileManager.default.fileExists(atPath: fileURL.path) else {
			throw ValidationError("File not found: \(fileURL.path)")
		}
		if markdown && json {
			throw ValidationError("Choose at most one of --markdown / --json.")
		}

		let keynote = try KeynoteFile(url: fileURL)
		let output = markdown ? keynote.markdown() : json ? try keynote.json() : keynote.plainText()
		if !output.isEmpty {
			try writeOutputIfNeeded(output)
		}
	}

	private func writeOutputIfNeeded(_ contents: String) throws {
		if let outputPath {
			let expanded = (outputPath as NSString).expandingTildeInPath
			let url = URL(fileURLWithPath: expanded)
			let dir = url.deletingLastPathComponent()
			try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
			try contents.write(to: url, atomically: true, encoding: .utf8)
			return
		}

		print(contents)
	}
}

// Overlay is macOS-only: it detects structure with Vision and rasterizes the
// overlay through CoreGraphics/ImageIO (OverlayRenderer). No cross-platform path.
#if os(macOS)
@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct Overlay: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "overlay",
		abstract: "Render a visual overlay of detected structure onto the source PDF or image."
	)

	@Argument(help: "Path to the PDF or image file.")
	var path: String

	@Option(name: .shortAndLong, help: "Write overlay to this path. Defaults to adding -overlay before the extension.")
	var outputPath: String?

	@Option(name: .long, help: "DPI used when rendering PDF pages.")
	var dpi: Double = 300

	@Flag(name: .long, help: "Render raw Vision blocks instead of reconstructed semantic blocks.")
	var raw: Bool = false

	func run() async throws {
		let inputURL = resolvedURL(from: path)
		guard FileManager.default.fileExists(atPath: inputURL.path) else {
			throw ValidationError("File not found: \(inputURL.path)")
		}

		let ext = inputURL.pathExtension.lowercased()
		if ext == "pdf" {
			let outputURL = resolvedOutputURL(for: inputURL, explicit: outputPath, defaultExtension: "pdf")
			try await renderPDFOverlay(inputURL: inputURL, outputURL: outputURL)
			print(outputURL.path)
		} else if ["png", "jpg", "jpeg", "heic", "tif", "tiff"].contains(ext) {
			let outputURL = resolvedOutputURL(for: inputURL, explicit: outputPath, defaultExtension: ext)
			try await renderImageOverlay(inputURL: inputURL, outputURL: outputURL)
			print(outputURL.path)
		} else {
			throw ValidationError("Unsupported file type for overlay: .\(ext)")
		}
	}

	private func renderImageOverlay(inputURL: URL, outputURL: URL) async throws {
		guard
			let source = CGImageSourceCreateWithURL(inputURL as CFURL, nil),
			let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
		else {
			throw ValidationError("Could not decode image: \(inputURL.path)")
		}

		let pageSize = CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))

		guard #available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *) else {
			throw ValidationError("Vision document segmentation is unavailable on this platform.")
		}

			let textLines = try cgImage.textLinesThrowing(imageSize: pageSize)
			let rectangles = raw ? try detectedRectangles(from: cgImage) : []
			let blocks: [DocumentBlock]
			if raw {
				let rawBlocks = try await documentBlocks(from: cgImage, applyPostProcessing: false).blocks
				blocks = rawBlocks
			} else {
				blocks = try await reconstructedBlocks(for: cgImage, textLines: textLines)
			}

			let overlayImage = try OverlayRenderer.overlayImage(
				baseImage: cgImage,
				pageSize: pageSize,
				blocks: blocks,
				lines: textLines,
				rectangles: rectangles
			)

			try OverlayRenderer.writeImage(overlayImage, to: outputURL, suggestedExtension: inputURL.pathExtension)
	}

	private func renderPDFOverlay(inputURL: URL, outputURL: URL) async throws {
		guard let document = PDFDocument(url: inputURL) else {
			throw ValidationError("Could not open PDF file: \(inputURL.path)")
		}

		guard #available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *) else {
			throw ValidationError("Vision document segmentation is unavailable on this platform.")
		}

		let pdfContext = try OverlayRenderer.beginPDFContext(at: outputURL)

			for pageIndex in 0..<document.pageCount {
				guard let page = document.page(at: pageIndex) else { continue }

				let rectangles = raw ? try page.detectedRectangles(dpi: dpi) : []
				let (renderedPage, renderedSize) = try page.renderedPageImage(dpi: dpi)
				let (textLines, blocks) = try await readingPage(pageIndex) { () -> ([TextLine], [DocumentBlock]) in
					if raw {
						let textLines = try page.textLinesThrowing()
						let rawBlocks = try await structureIfAny {
							try await page.documentBlocksWithImages(dpi: dpi, applyPostProcessing: false).blocks
						}
						return (textLines, postProcessBlocks(rawBlocks ?? [], pageSize: renderedSize))
					}
					let textLines = try renderedPage.textLinesThrowing(imageSize: renderedSize)
					let blocks = try await structureIfAny {
						try await reconstructedBlocks(for: renderedPage, textLines: textLines)
					}
					return (textLines, blocks ?? [])
				}

				let overlay = try OverlayRenderer.overlayImage(
					baseImage: renderedPage,
					pageSize: renderedSize,
					blocks: blocks,
					lines: textLines,
					rectangles: rectangles
				)

			let mediaBox = page.bounds(for: .mediaBox)
			OverlayRenderer.drawPage(
				overlayImage: overlay,
				into: pdfContext,
				mediaBox: mediaBox
			)
		}

		pdfContext.closePDF()
	}

	private func resolvedOutputURL(for input: URL, explicit: String?, defaultExtension: String) -> URL {
		if let explicit {
			let expanded = (explicit as NSString).expandingTildeInPath
			return URL(fileURLWithPath: expanded)
		}

		let base = input.deletingPathExtension()
		let filename = base.lastPathComponent + "-overlay"
		return base.deletingLastPathComponent().appendingPathComponent(filename).appendingPathExtension(defaultExtension)
	}
}
#endif

private func resolvedURL(from path: String) -> URL {
	// URL(fileURLWithPath:) resolves relative paths against the current directory
	// and recognizes platform-native absolute paths — POSIX "/…" as well as Windows
	// "C:\…" / UNC "\\…", which a `hasPrefix("/")` check would misclassify.
	URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
}

// Shared by the macOS-only OCR/HTML Vision segmentation paths.
#if os(macOS)
private struct ImageLookup {
	var storage: [String: [String]]

	/// Images are keyed by page as well as position: two pages can have an
	/// image in the same place.
	static func key(for rect: CGRect, pageIndex: Int) -> String {
		"\(pageIndex):\(rect.minX.rounded())-\(rect.minY.rounded())-\(rect.width.rounded())-\(rect.height.rounded())"
	}

	mutating func pop(for block: DocumentBlock, pageIndex: Int = 0) -> String? {
		let key = Self.key(for: block.bounds, pageIndex: pageIndex)
		guard var candidates = storage[key], !candidates.isEmpty else { return nil }
		let path = candidates.removeFirst()
		storage[key] = candidates
		return path
	}
}

private func convertToDocumentBlockLines(_ lines: [TextLine]) -> [DocumentBlock.TextLine] {
	lines.map { line in
		let bounds = line.fragments.reduce(line.fragments.first?.bounds ?? .zero) { $0.union($1.bounds) }
		return DocumentBlock.TextLine(text: line.combinedText, bounds: bounds)
	}
}

/// Names the page when reading it fails, so it can be found in a longer document.
func readingPage<T>(_ pageIndex: Int, _ read: () async throws -> T) async throws -> T {
	do {
		return try await read()
	} catch {
		throw ValidationError("Text recognition failed on page \(pageIndex + 1): \(error)")
	}
}

/// What `read` finds, or nil when Vision sees no document on the page, as on a
/// blank one: a page without structure, not a failed recognition.
func structureIfAny<T>(_ read: () async throws -> T) async throws -> T? {
	do {
		return try await read()
	} catch DocumentScannerError.unrecognizedDocument {
		return nil
	}
}

/// Segments each page of a PDF into blocks on its own. Each page keeps its own
/// text lines so the renderer orders blocks within their page and never across
/// pages, whose coordinates all start at that page's top.
@available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *)
private func semanticMarkdownPages(
	for document: PDFDocument,
	dpi: CGFloat = 300,
	forceOCR: Bool = false,
	languages: [String] = [],
	saveImages: ([DocumentImage], Int?) throws -> ImageLookup
) async throws -> ([DocumentBlockPage], ImageLookup) {
	var pages = [DocumentBlockPage]()
	var lookupStorage: [String: [String]] = [:]

	for pageIndex in 0..<document.pageCount {
		// An unreadable page stays as an empty one so page indices keep matching
		// the image lookup keys.
		guard let page = document.page(at: pageIndex) else {
			pages.append(DocumentBlockPage(blocks: []))
			continue
		}
		let layoutSize = page.bounds(for: .mediaBox).size
		// The composer reconciles the blocks with the text layer itself.
		let (semantics, lines) = try await readingPage(pageIndex) { () -> (DocumentSemantics, [TextLine]) in
			let semantics = try await structureIfAny {
				try await page.documentSemantics(dpi: dpi, applyPostProcessing: false, languages: languages)
			}
			let lines = try page.textLinesThrowing(forceOCR: forceOCR, dpi: dpi, languages: languages)
			// Without a structure the page is its text lines; the size is the one a rendered page has.
			let referenceSize = CGSize(width: layoutSize.width * dpi / 72, height: layoutSize.height * dpi / 72)
			return (semantics ?? DocumentSemantics(referenceSize: referenceSize, blocks: [], images: []), lines)
		}
		let grouped = TextLineSemanticComposer.composeBlocks(
			from: lines,
			semantics: semantics,
			layoutSize: layoutSize
		)
		let saved = try saveImages(semantics.images, pageIndex)
		pages.append(DocumentBlockPage(blocks: grouped, textLines: convertToDocumentBlockLines(lines)))
		for (key, value) in saved.storage {
			lookupStorage[key, default: []].append(contentsOf: value)
		}
	}

	return (pages, ImageLookup(storage: lookupStorage))
}

@available(iOS 26.0, tvOS 26.0, macOS 26.0, visionOS 26.0, *)
private extension Overlay {
	func reconstructedBlocks(for image: CGImage, textLines: [TextLine]) async throws -> [DocumentBlock] {
		let semantics = try await documentSemantics(from: image, applyPostProcessing: false)
		let layoutSize = CGSize(width: CGFloat(image.width), height: CGFloat(image.height))
		return TextLineSemanticComposer.composeBlocks(
			from: textLines,
			semantics: semantics,
			layoutSize: layoutSize
		)
	}
}
#endif
