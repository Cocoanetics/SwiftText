//  EpubImageTests.swift
//  SwiftTextEPUBTests

import Foundation
import Testing
@testable import SwiftTextEPUB

@Suite("Markdown → EPUB body images")
struct EpubImageTests {

	static let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"><rect width="10" height="10"/></svg>"#.utf8)

	/// A fresh directory holding `assets/mark.svg` and `assets/photo.png`.
	private func makeAssets() throws -> URL {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("EpubImageTests-\(UUID().uuidString)")
		let assets = directory.appendingPathComponent("assets")
		try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
		try Self.svg.write(to: assets.appendingPathComponent("mark.svg"))
		try EpubTests.onePixelPNG.write(to: assets.appendingPathComponent("photo.png"))
		return directory
	}

	@Test("local images are copied once, listed in the manifest and their src rewritten")
	func packagesBodyImages() throws {
		let directory = try makeAssets()
		defer { try? FileManager.default.removeItem(at: directory) }
		let markdown = "# One\n\n![A mark](assets/mark.svg)\n\n# Two\n\n![A photo](assets/photo.png)\n\n![Again](assets/mark.svg)\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(baseURL: directory))

		#expect(file(files, "OEBPS/images/mark.svg")?.data == Self.svg)
		#expect(file(files, "OEBPS/images/photo.png")?.data == EpubTests.onePixelPNG)
		#expect(files.filter { $0.path.hasPrefix("OEBPS/images/") }.count == 2)

		let opf = string(file(files, "OEBPS/content.opf"))
		#expect(opf.contains(#"<item id="img-1" href="images/mark.svg" media-type="image/svg+xml"/>"#))
		#expect(opf.contains(#"<item id="img-2" href="images/photo.png" media-type="image/png"/>"#))

		let one = string(file(files, "OEBPS/text/ch001.xhtml"))
		let two = string(file(files, "OEBPS/text/ch002.xhtml"))
		#expect(one.contains(#"<img src="../images/mark.svg" alt="A mark" />"#))
		#expect(two.contains(#"<img src="../images/photo.png" alt="A photo" />"#))
		#expect(two.contains(#"<img src="../images/mark.svg" alt="Again" />"#))
	}

	@Test("remote, missing and unresolved images keep their src and add nothing")
	func leavesOtherSourcesAlone() throws {
		let directory = try makeAssets()
		defer { try? FileManager.default.removeItem(at: directory) }
		let markdown = "# One\n\n![r](https://example.com/a.png)\n\n![m](assets/missing.png)\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(baseURL: directory))
		let body = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(body.contains(#"src="https://example.com/a.png""#))
		#expect(body.contains(#"src="assets/missing.png""#))
		#expect(!files.contains { $0.path.hasPrefix("OEBPS/images/") })

		// Without a base directory a relative path can't be resolved.
		let unresolved = MarkdownToEpub.makeFiles("# One\n\n![m](assets/mark.svg)\n", metadata: fixedMetadata(), options: EpubOptions())
		#expect(string(file(unresolved, "OEBPS/text/ch001.xhtml")).contains(#"src="assets/mark.svg""#))
	}

	@Test("a body image never overwrites the cover, and clashing names are numbered")
	func avoidsNameClashes() throws {
		let directory = try makeAssets()
		defer { try? FileManager.default.removeItem(at: directory) }
		let other = directory.appendingPathComponent("other")
		try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
		try EpubTests.onePixelPNG.write(to: directory.appendingPathComponent("cover.png"))
		try EpubTests.onePixelPNG.write(to: other.appendingPathComponent("photo.png"))

		let markdown = "# One\n\n![c](cover.png)\n\n![a](assets/photo.png)\n\n![b](other/photo.png)\n"
		let metadata = fixedMetadata(coverImage: EpubTests.onePixelPNG)
		let files = MarkdownToEpub.makeFiles(markdown, metadata: metadata, options: EpubOptions(baseURL: directory))
		let body = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(body.contains(#"src="../images/cover-2.png""#))
		#expect(body.contains(#"src="../images/photo.png""#))
		#expect(body.contains(#"src="../images/photo-2.png""#))
		#expect(files.filter { $0.path == "OEBPS/images/cover.png" }.count == 1)
	}

	@Test("spaces and percent-encoding in a path resolve to a safe package name")
	func encodedPaths() throws {
		let directory = try makeAssets()
		defer { try? FileManager.default.removeItem(at: directory) }
		try EpubTests.onePixelPNG.write(to: directory.appendingPathComponent("my photo.png"))
		let files = MarkdownToEpub.makeFiles("# One\n\n![p](my%20photo.png)\n", metadata: fixedMetadata(), options: EpubOptions(baseURL: directory))
		#expect(string(file(files, "OEBPS/text/ch001.xhtml")).contains(#"src="../images/my-photo.png""#))
		#expect(file(files, "OEBPS/images/my-photo.png") != nil)
	}

	@Test("an SVG fragment is kept on the rewritten src and the file packaged once")
	func keepsFragments() throws {
		let directory = try makeAssets()
		defer { try? FileManager.default.removeItem(at: directory) }
		let fileURL = directory.appendingPathComponent("assets/mark.svg").absoluteString
		let markdown = "# One\n\n![a](assets/mark.svg#detail)\n\n![b](\(fileURL)#overview)\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(baseURL: directory))
		let body = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(body.contains(#"src="../images/mark.svg#detail""#))
		#expect(body.contains(#"src="../images/mark.svg#overview""#))
		#expect(files.filter { $0.path.hasPrefix("OEBPS/images/") }.count == 1)
	}

	@Test("absolute paths are packaged only when a base directory allows reading files")
	func absolutePaths() throws {
		let directory = try makeAssets()
		defer { try? FileManager.default.removeItem(at: directory) }
		// The platform's own spelling: `/…` here, `C:\…` on Windows.
		let path = directory.appendingPathComponent("assets").appendingPathComponent("photo.png")
			.withUnsafeFileSystemRepresentation { String(cString: $0!) }
		let markdown = "# One\n\n![p](<\(path)>)\n\n![f](\(directory.appendingPathComponent("assets/mark.svg").absoluteString))\n"
		let elsewhere = FileManager.default.temporaryDirectory
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(baseURL: elsewhere))
		#expect(string(file(files, "OEBPS/text/ch001.xhtml")).contains(#"src="../images/photo.png""#))
		#expect(file(files, "OEBPS/images/photo.png")?.data == EpubTests.onePixelPNG)
		#expect(file(files, "OEBPS/images/mark.svg") != nil)

		// Without one nothing is read from disk.
		let untrusted = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions())
		#expect(!untrusted.contains { $0.path.hasPrefix("OEBPS/images/") })
		#expect(string(file(untrusted, "OEBPS/text/ch001.xhtml")).contains("../images/") == false)
	}

	@Test("only XML with an <svg> root counts as SVG; other markup is not packaged")
	func requiresSVGRoot() throws {
		let directory = try makeAssets()
		defer { try? FileManager.default.removeItem(at: directory) }
		let prolog = "\u{FEFF}<?xml version=\"1.0\"?>\n<!-- <html> -->\n<!DOCTYPE svg [<!ENTITY a \"b\">]>\n"
		try Data((prolog + #"<svg:svg xmlns:svg="http://www.w3.org/2000/svg"/>"#).utf8).write(to: directory.appendingPathComponent("prolog.svg"))
		try Data("<!DOCTYPE html>\n<html><body><svg/></body></html>".utf8).write(to: directory.appendingPathComponent("page.svg"))
		try Data(#"<?xml version="1.0"?><plist version="1.0"><dict/></plist>"#.utf8).write(to: directory.appendingPathComponent("settings.plist"))

		let markdown = "# One\n\n![a](prolog.svg)\n\n![b](page.svg)\n\n![c](settings.plist)\n"
		let files = MarkdownToEpub.makeFiles(markdown, metadata: fixedMetadata(), options: EpubOptions(baseURL: directory))
		let body = string(file(files, "OEBPS/text/ch001.xhtml"))
		#expect(body.contains(#"src="../images/prolog.svg""#))
		#expect(body.contains(#"src="page.svg""#))
		#expect(body.contains(#"src="settings.plist""#))
		#expect(files.filter { $0.path.hasPrefix("OEBPS/images/") }.map(\.path) == ["OEBPS/images/prolog.svg"])
	}
}
