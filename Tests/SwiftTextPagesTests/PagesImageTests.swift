import Foundation
import Markdown
import Testing

@testable import SwiftTextPages
import SwiftTextIWA

@Suite("Embedded image extraction")
struct PagesImageTests {
	/// Builds a synthetic `.pages` package (directory bundle) with a minimal,
	/// parseable `Document.iwa` plus a `Data/` folder of media file names that
	/// mirror what Pages actually writes.
	private func makeBundle(dataFiles: [String]) throws -> URL {
		let storage = IWAWriter.varintField(1, 0) + IWAWriter.stringField(3, "Body text.")
		let documentIWA = IWAWriter.iwaFile([.init(identifier: 1, type: 2001, payload: storage)])

		let bundle = FileManager.default.temporaryDirectory
			.appendingPathComponent("images-\(UUID().uuidString).pages", isDirectory: true)
		let indexDir = bundle.appendingPathComponent("Index", isDirectory: true)
		let dataDir = bundle.appendingPathComponent("Data", isDirectory: true)
		try FileManager.default.createDirectory(at: indexDir, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
		try documentIWA.write(to: indexDir.appendingPathComponent("Document.iwa"))
		for name in dataFiles {
			try Data("x".utf8).write(to: dataDir.appendingPathComponent(name))
		}
		return bundle
	}

	private static let mediaFiles = [
		"image1-31.png",              // content
		"image1-small-32.png",        // downscaled preview -> skipped
		"PresetImageFill0-24.jpg",    // theme fill -> skipped
		"bullet_gbutton_gray-30.png", // list-bullet glyph -> skipped
		"pasted-image-16.png",        // content
		"pasted-image-21.png",        // content (distinct, shares base name)
		"pasted-image-small-17.png"  // downscaled preview -> skipped
	]

	@Test("Keeps content images, cleans names, and disambiguates collisions")
	func keepsOnlyContentImages() throws {
		let bundle = try makeBundle(dataFiles: PagesImageTests.mediaFiles)
		defer { try? FileManager.default.removeItem(at: bundle) }
		let outDir = FileManager.default.temporaryDirectory
			.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
		defer { try? FileManager.default.removeItem(at: outDir) }

		let urls = try PagesFile(url: bundle).extractImages(to: outDir)
		// Thumbnails (-small) and theme assets (PresetImageFill*, *bullet*) are
		// dropped; the two distinct "pasted-image"s are both kept under
		// collision-disambiguated names.
		#expect(Set(urls.map { $0.lastPathComponent }) == ["image1.png", "pasted-image.png", "pasted-image-1.png"])
		for url in urls {
			#expect(FileManager.default.fileExists(atPath: url.path))
		}
	}

	@Test("Includes thumbnails and theme assets under original names when asked")
	func includesEverythingOnRequest() throws {
		let bundle = try makeBundle(dataFiles: PagesImageTests.mediaFiles)
		defer { try? FileManager.default.removeItem(at: bundle) }
		let outDir = FileManager.default.temporaryDirectory
			.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
		defer { try? FileManager.default.removeItem(at: outDir) }

		let urls = try PagesFile(url: bundle).extractImages(to: outDir, includingThumbnailsAndAssets: true)
		#expect(Set(urls.map { $0.lastPathComponent }) == Set(PagesImageTests.mediaFiles))
	}

	/// Builds a synthetic document whose body anchors an inline image, exercising
	/// the full resolution chain: attachment run table → attachment → drawable →
	/// data reference → registry, and the consistency between the Markdown link
	/// and the extracted file name.
	@Test("Emits an inline image link resolving to the extracted file")
	func inlineImageReference() throws {
		// Data registry: a content image (data id 900) and its thumbnail (901),
		// nested as DataInfo sub-messages {1: id, 3: display, 4: disk}.
		func dataInfo(_ id: Int, _ display: String, _ disk: String) -> [UInt8] {
			IWAWriter.varintField(1, id) + IWAWriter.stringField(3, display) + IWAWriter.stringField(4, disk)
		}
		let registry = IWAWriter.bytesField(3, dataInfo(900, "photo.png", "photo-5.png"))
			+ IWAWriter.bytesField(3, dataInfo(901, "photo-small.png", "photo-small-6.png"))

		// Attachment (field 1 → drawable) and image drawable (field 11 → data id 900).
		let attachment = IWAWriter.bytesField(1, IWAWriter.varintField(1, 51))
		let drawable = IWAWriter.bytesField(11, IWAWriter.varintField(1, 900))

		// Body storage: text "AB<anchor>CD" (anchor at UTF-16 index 2) plus an
		// attachment run table entry {1: index, 2: {1: attachmentID}} in field 9.
		let runEntry = IWAWriter.varintField(1, 2) + IWAWriter.bytesField(2, IWAWriter.varintField(1, 50))
		let runTable = IWAWriter.bytesField(1, runEntry)
		let body = IWAWriter.varintField(1, 0)
			+ IWAWriter.stringField(3, "AB\u{FFFC}CD")
			+ IWAWriter.bytesField(9, runTable)

		let documentIWA = IWAWriter.iwaFile([
			.init(identifier: 2, type: 11006, payload: registry),
			.init(identifier: 10, type: 2001, payload: body),
			.init(identifier: 50, type: 2003, payload: attachment),
			.init(identifier: 51, type: 3005, payload: drawable)
		])

		let bundle = FileManager.default.temporaryDirectory
			.appendingPathComponent("inline-\(UUID().uuidString).pages", isDirectory: true)
		let indexDir = bundle.appendingPathComponent("Index", isDirectory: true)
		let dataDir = bundle.appendingPathComponent("Data", isDirectory: true)
		try FileManager.default.createDirectory(at: indexDir, withIntermediateDirectories: true)
		try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: bundle) }
		try documentIWA.write(to: indexDir.appendingPathComponent("Document.iwa"))
		try Data("img".utf8).write(to: dataDir.appendingPathComponent("photo-5.png"))
		try Data("thumb".utf8).write(to: dataDir.appendingPathComponent("photo-small-6.png"))

		let pages = try PagesFile(url: bundle)
		// Markdown places the image inline; plain text omits it.
		#expect(pages.markdown() == "AB![](photo.png)CD")
		#expect(pages.plainText() == "ABCD")

		// Extraction writes the content image under the same name the link uses,
		// and skips the thumbnail.
		let outDir = FileManager.default.temporaryDirectory
			.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
		defer { try? FileManager.default.removeItem(at: outDir) }
		let urls = try pages.extractImages(to: outDir)
		#expect(urls.map { $0.lastPathComponent } == ["photo.png"])
	}

	// MARK: - Embedding (MD → Pages)

	/// A tiny but valid 1×1 PNG.
	static let onePixelPNG = Data(base64Encoded:
		"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M8AAAMBAQDJ/pLvAAAAAElFTkSuQmCC")!

	@Test("A Markdown image embeds into the package and round-trips back out")
	func imageEmbedsAndExtracts() throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("img-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: dir) }
		try PagesImageTests.onePixelPNG.write(to: dir.appendingPathComponent("pic.png"))
		let out = dir.appendingPathComponent("doc.pages")

		try MarkdownToPages.convert("# Title\n\n![a picture](pic.png)\n", to: out, baseURL: dir)

		// Embedded: a Data/ file carrying the exact image bytes.
		let dataEntries = try IWAContainer.entries(at: out, prefix: "Data/")
		let image = try #require(dataEntries.first { $0.path.hasSuffix(".png") })
		#expect(image.data == PagesImageTests.onePixelPNG)

		// Round-trips: the parser recovers an image reference and re-emits `![...]`.
		let file = try PagesFile(url: out)
		#expect(file.document.imageAssets.count == 1)
		#expect(file.markdown().contains("![a picture](pic.png)"))

		// Extracts: the original bytes come back out to disk.
		let extracted = try file.extractImages(to: dir.appendingPathComponent("out"))
		#expect(extracted.count == 1)
		#expect(try Data(contentsOf: try #require(extracted.first)) == PagesImageTests.onePixelPNG)
	}

	@Test("An image used more than once is registered once (Pages aborts on duplicate digests)")
	func repeatedImageSharesOneMediaEntry() throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("img-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: dir) }
		// The same file twice, plus a copy of it under another name.
		try PagesImageTests.onePixelPNG.write(to: dir.appendingPathComponent("pic.png"))
		try PagesImageTests.onePixelPNG.write(to: dir.appendingPathComponent("copy.png"))
		let out = dir.appendingPathComponent("doc.pages")

		try MarkdownToPages.convert("![](pic.png)\n\nText\n\n![](pic.png)\n\n![](copy.png)\n", to: out, baseURL: dir)

		#expect(try IWAContainer.entries(at: out, prefix: "Data/").count == 1)
		let metadata = try #require(try IWAContainer.entries(at: out, prefix: "Index/Metadata.iwa").first)
		let package = try #require(try IWAArchive.objects(from: metadata.data).first { $0.type == 11006 })
		let digests = ProtobufMessage(package.payload).messages(4).compactMap { $0.bytes(2) }
		#expect(Set(digests).count == digests.count)

		// Every placement still shows the image.
		let markdown = try PagesFile(url: out).markdown()
		#expect(markdown.components(separatedBy: "![](pic.png)").count - 1 == 3)
	}

	@Test("Consecutive narrow images read back in placement order, including repeated media")
	func narrowImageOrder() throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("img-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: dir) }
		try Self.onePixelPNG.write(to: dir.appendingPathComponent("first.png"))
		// A valid 2×1 RGB PNG gives the second asset a distinct digest and name.
		let second = try #require(Data(base64Encoded:
			"iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAADUlEQVR4nGMwrVgFRAAIfgKv0E0H1AAAAABJRU5ErkJggg=="))
		try second.write(to: dir.appendingPathComponent("second.png"))
		let out = dir.appendingPathComponent("doc.pages")
		try MarkdownToPages.convert("![](second.png){width=25%}\n\n![](first.png){width=2in}\n\n![](second.png){width=1in}", to: out, baseURL: dir)
		#expect(try PagesFile(url: out).markdown() == "![](second.png)\n\n![](first.png)\n\n![](second.png)")
	}

	@Test("Each placed image keeps its own alt text as its accessibility description")
	func altTextRoundTrips() throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("img-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: dir) }
		try Self.onePixelPNG.write(to: dir.appendingPathComponent("pic.png"))
		let out = dir.appendingPathComponent("doc.pages")
		let markdown = #"""
			![The app: a QR code](pic.png)

			![Größe \[A\] \*x\* a\_b\_c \`d\` \<e> \&amp; \~\~f\~\~ g\\h](pic.png)

			![](pic.png)
			"""#
		let descriptions = ["The app: a QR code", #"Größe [A] *x* a_b_c `d` <e> &amp; ~~f~~ g\h"#, nil]

		try MarkdownToPages.convert(markdown, to: out, baseURL: dir)

		let index = try #require(try IWAContainer.entries(at: out, prefix: "Index/Document.iwa").first)
		let images = try IWAArchive.objects(from: index.data).filter { $0.type == 3005 }.sorted { $0.identifier < $1.identifier }
		let drawables = try images.map { TSD_DrawableArchive(try #require(ProtobufMessage($0.payload).message(1))) }
		#expect(drawables.map(\.accessibilityDescription) == descriptions)

		let file = try PagesFile(url: out)
		#expect(file.markdown() == markdown)
		let readBack = file.markdownDocument().children.compactMap { $0.child(at: 0) as? Markdown.Image }
		#expect(readBack.map(\.plainText) == descriptions.map { $0 ?? "" })
	}

	@Test("A description's line breaks don't end the image's paragraph")
	func multilineDescription() {
		#expect(PagesDocument.markdownAltText("One\n\nTwo\u{2028}Three") == "One Two Three")
	}

	@Test("A string outside a drawable's super message isn't taken for a description")
	func unrelatedStringIsNoDescription() throws {
		func description(ofDrawable drawable: [UInt8]) throws -> String? {
			let registry = IWAWriter.bytesField(3, IWAWriter.varintField(1, 900) + IWAWriter.stringField(4, "photo-5.png"))
			let image = IWAWriter.bytesField(1, drawable) + IWAWriter.bytesField(11, IWAWriter.varintField(1, 900))
			let file = IWAWriter.iwaFile([
				.init(identifier: 2, type: 11006, payload: registry),
				.init(identifier: 51, type: 3005, payload: image)
			])
			var store = IWAObjectStore()
			for object in try IWAArchive.objects(from: file) { store.add(object) }
			let catalog = PagesImageCatalog(store: store)
			return try #require(catalog.placedImage(forAttachment: 51)).accessibilityDescription
		}
		var size = ProtobufWriter()
		size.fixed32Field(1, Float(10).bitPattern)
		size.fixed32Field(2, Float(10).bitPattern)
		let geometry = IWAWriter.bytesField(1, IWAWriter.bytesField(2, size.bytes))
		#expect(try description(ofDrawable: geometry + IWAWriter.stringField(8, "A photo")) == "A photo")
		#expect(try description(ofDrawable: geometry) == nil)
		#expect(try description(ofDrawable: geometry + IWAWriter.bytesField(8, [0xFF, 0xFE])) == nil)
		#expect(try description(ofDrawable: IWAWriter.stringField(8, "Something else")) == nil)
	}

	@Test("Inline images are scaled to the column width, then to one page's height")
	func imageDisplaySizeFitsThePage() throws {
		/// The header of a PNG of the given size (all `ImageDimensions` reads).
		func pngHeader(width: UInt32, height: UInt32) -> [UInt8] {
			[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
				+ withUnsafeBytes(of: width.bigEndian, Array.init) + withUnsafeBytes(of: height.bigEndian, Array.init)
		}
		func displaySize(width: UInt32, height: UInt32) throws -> (Float, Float) {
			let input = PagesImageBuilder.Input(bytes: pngHeader(width: width, height: height), baseName: "img", pathExtension: "png")
			let image = try #require(PagesImageBuilder.build([input], bodyStorageID: 1).objects.first { $0.type == 3005 })
			let size = try #require(ProtobufMessage(image.payload).message(4))
			return (try #require(size.float(1)), try #require(size.float(2)))
		}
		let small = try displaySize(width: 300, height: 200)          // natural size
		#expect(small.0 == 300 && small.1 == 200)
		let wide = try displaySize(width: 2000, height: 1000)         // column width
		#expect(abs(wide.0 - PagesImageBuilder.columnWidth) < 0.01 && abs(wide.1 - PagesImageBuilder.columnWidth / 2) < 0.01)
		let tall = try displaySize(width: 1600, height: 2400)         // a full-page cover: one page high
		#expect(tall.1 == PagesImageBuilder.maxDisplayHeight)
		#expect(abs(tall.0 - PagesImageBuilder.maxDisplayHeight * 2 / 3) < 0.01)
	}

	@Test("A missing image falls back to alt text (no Data file, still opens)")
	func missingImageFallsBack() throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent("img-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: dir) }
		let out = dir.appendingPathComponent("doc.pages")

		try MarkdownToPages.convert("![the alt text](nope.png)\n", to: out, baseURL: dir)

		#expect(try IWAContainer.entries(at: out, prefix: "Data/").isEmpty)
		#expect(try PagesFile(url: out).markdown().contains("the alt text"))
	}

	@Test("SHA-1 digest matches RFC 3174")
	func sha1Digest() {
		// Image dimension parsing now lives in SwiftTextCore.ImageDimensions (tested in
		// SwiftTextCoreTests). SHA-1 stays here — it's used only by the Pages writer.
		// SHA1("abc") = a9993e364706816aba3e25717850c26c9cd0d89d
		let digest = SHA1.hash(Array("abc".utf8)).map { String(format: "%02x", $0) }.joined()
		#expect(digest == "a9993e364706816aba3e25717850c26c9cd0d89d")
	}
}
