import Foundation
import Testing

@testable import SwiftTextPages
import SwiftTextIWA
import SwiftTextMarkdown

/// Image widths, per-block alignment and spacing, and the title-page styles.
@Suite("Pages title pages")
struct PagesTitlePageTests {
	private static let titlePage = """
		# The Book {.title}

		::: subtitle
		A **bold** subtitle
		:::

		::: series
		Series One
		:::

		::: author
		A. Writer
		:::

		::: copyright
		© 2026 A. Writer. All rights reserved, and a good deal more small print than there is body text here.
		:::

		Body text.
		"""

	/// The package's objects by identifier, and what reading it back gives.
	private struct Written {
		var objects = [UInt64: IWAObject]()
		var dataFiles = [Data]()
		var file: PagesFile

		func style(_ id: UInt64) throws -> TSWP_ParagraphStyleArchive {
			TSWP_ParagraphStyleArchive(ProtobufMessage(try #require(objects[id]).payload))
		}
		/// The style object of each body paragraph.
		func paragraphStyles() throws -> [TSWP_ParagraphStyleArchive] {
			let storages = objects.values.filter { $0.type == 2001 && (ProtobufMessage($0.payload).varint(1) ?? 0) == 0 }
			let body = try #require(storages.max { $0.payload.count < $1.payload.count })
			let runs = try #require(ProtobufMessage(body.payload).message(5)).messages(1)
			return try runs.map { try style(try #require($0.message(2)?.varint(1))) }
		}
		func imageSizes() -> [(width: Float, height: Float)] {
			objects.values.filter { $0.type == 3005 }.sorted { $0.identifier < $1.identifier }.compactMap {
				guard let size = ProtobufMessage($0.payload).message(4), let width = size.float(1), let height = size.float(2) else { return nil }
				return (width, height)
			}
		}
	}

	private func write(_ markdown: String, css: String? = nil, styles: MarkdownBlockStyles? = nil, image: Data? = nil, pageBreakBeforeHeadingLevel: Int? = nil,
	                   packaging: MarkdownToPages.Packaging = .singleFile) throws -> Written {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent("titlepage-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		try image?.write(to: directory.appendingPathComponent("pic.png"))
		let url = directory.appendingPathComponent("doc.pages")
		try MarkdownToPages.convert(markdown, to: url, packaging: packaging, baseURL: directory, pageBreakBeforeHeadingLevel: pageBreakBeforeHeadingLevel,
		                            blockStyles: styles ?? css.map(MarkdownBlockStyles.init(css:)) ?? .none)
		var written = Written(file: try PagesFile(url: url))
		for entry in try IWAContainer.entries(at: url, prefix: "Index/", suffix: ".iwa") {
			for object in try IWAArchive.objects(from: entry.data) { written.objects[object.identifier] = object }
		}
		written.dataFiles = try IWAContainer.entries(at: url, prefix: "Data/").map(\.data)
		return written
	}

	/// The header of a PNG of the given size, all the writer reads of an image.
	private func png(width: UInt32, height: UInt32) -> Data {
		Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
			+ withUnsafeBytes(of: width.bigEndian, Array.init) + withUnsafeBytes(of: height.bigEndian, Array.init))
	}

	// MARK: - Image widths

	@Test("An image's width attribute sets its drawn width; the bitmap and the aspect ratio stay", arguments: [
		("{width=25%}", PagesImageBuilder.columnWidth / 4), ("{width=120}", 90), ("{width=120px}", 90), ("{width=100pt}", 100),
		("{.logo width=\"2.54cm\"}", 72), ("{width=1in}", 72), ("", 480), ("{.logo}", 480), ("{width=0}", 480),
		("{width=200%}", PagesImageBuilder.columnWidth)
	] as [(String, Float)])
	func imageWidth(attributes: String, expected: Float) throws {
		let image = png(width: 480, height: 240)
		let written = try write("![Logo](pic.png)\(attributes)", image: image)
		let size = try #require(written.imageSizes().first)
		#expect(abs(size.width - expected) < 0.01)
		#expect(abs(size.height - expected / 2) < 0.01)
		#expect(written.dataFiles == [image])
		#expect(written.file.markdown() == "![Logo](pic.png)")
	}

	@Test("An image in an alert box keeps its width")
	func widthInAlert() throws {
		let written = try write("> [!NOTE] Title\n> Text\n>\n> ![](pic.png){width=25%}", image: png(width: 480, height: 240))
		#expect(written.imageSizes().map(\.width) == [PagesImageBuilder.columnWidth / 4])
		#expect(written.file.plainText().contains("Text"))
		#expect(!written.file.markdown().contains("{"))
	}

	@Test("An image placed at several widths is still registered once")
	func widthsShareMedia() throws {
		let written = try write("![](pic.png){width=50pt}\n\n![](pic.png){width=70pt}", image: png(width: 480, height: 240))
		#expect(written.imageSizes().map(\.width) == [50, 70])
		#expect(written.dataFiles.count == 1)
	}

	@Test("Standalone images stay in the text flow before every block", arguments: [
		("", 480, 240), ("{width=25%}", 480, 240), ("{width=2in}", 480, 240), ("{width=100%}", 480, 240), ("", 32, 16)
	] as [(String, UInt32, UInt32)], [
		"::: centre\nCentred\n:::", "![](pic.png){width=2in}", "## Heading", "- Item", "| A | B |\n|---|---|\n| C | D |"
	])
	func imageTextFlow(image: (attributes: String, width: UInt32, height: UInt32), following: String) throws {
		let written = try write("Before 😀\n\n![](pic.png)\(image.attributes)\n\n\(following)\n\nAfter",
		                        css: ".centre { text-align: center }", image: png(width: image.width, height: image.height))
		let images = written.objects.values.filter { $0.type == 3005 }
		#expect(images.count == (following.hasPrefix("!") ? 2 : 1))
		for image in images {
			let drawable = try #require(ProtobufMessage(image.payload).message(1))
			let wrap = try #require(drawable.message(3))
			#expect(wrap.varint(1) == 0) // in the text flow, never automatic/around (4)
			#expect(wrap.float(4) == 0)  // no floating-object wrap margin
			let storageID = try #require(drawable.message(2)?.varint(1))
			let storage = ProtobufMessage(try #require(written.objects[storageID]).payload)
			let text = String(decoding: try #require(storage.bytes(3)), as: UTF8.self)
			let runs = try #require(storage.message(9)).messages(1)
			let imageRuns = runs.filter { run in
				guard let id = run.message(2)?.varint(1), let object = written.objects[id], object.type == 2003 else { return false }
				let attachment = TSWP_DrawableAttachmentArchive(ProtobufMessage(object.payload))
				return attachment.drawable?.identifier == image.identifier
			}
			try #require(imageRuns.count == 1)
			let attachmentID = try #require(imageRuns[0].message(2)?.varint(1))
			let attachment = TSWP_DrawableAttachmentArchive(ProtobufMessage(try #require(written.objects[attachmentID]).payload))
			#expect(attachment.hOffsetType == 0 && attachment.hOffset == 0)
			#expect(attachment.vOffsetType == 0 && attachment.vOffset == 0)
			let offset = Int(try #require(imageRuns[0].varint(1)))
			let units = Array(text.utf16)
			try #require(offset > 0 && offset + 1 < units.count)
			#expect(units[offset - 1] == 0x2029 && units[offset] == 0xFFFC && units[offset + 1] == 0x2029)
		}
		#expect(written.file.markdown().hasPrefix("Before 😀\n\n![](pic.png)"))
		#expect(written.file.markdown().hasSuffix("After"))
	}

	// MARK: - Alignment and spacing

	@Test("A class centres its block and nothing else")
	func centring() throws {
		let source = "Before\n\n::: centre\nCentred\n\n> Quote\n\n- Item\n:::\n\nAfter"
		let styles = try write(source, css: ".centre { text-align: center }").paragraphStyles()
		#expect(styles.map { $0.paraProperties?.alignment == 2 } == [false, true, true, true, false])
		#expect(styles[1].super?.parent?.identifier == PagesStyleID.body)
		#expect(styles[2].super?.parent?.identifier == PagesStyleID.blockQuote)
	}

	@Test("As in CSS, the nearest declaration wins and a `p` rule beats what a div passes on")
	func inheritance() {
		func alignments(_ css: String) -> [UInt64?] {
			MarkdownToPages.paragraphs("::: outer\n::: inner\nA\n:::\nB\n:::", blockStyles: MarkdownBlockStyles(css: css)).map(\.alignment)
		}
		#expect(alignments(".outer { text-align: center } .inner { text-align: right }") == [1, 2])
		#expect(alignments("p { text-align: justify } .outer { text-align: center }") == [3, 3])
		#expect(alignments("p { text-align: justify } .outer p { text-align: center }") == [2, 2])
	}

	@Test("Space above a div goes above its first block; margins collapse, padding adds")
	func spaceBefore() {
		func spaces(_ css: String) -> [Float?] {
			let paragraphs = MarkdownToPages.paragraphs("Text\n\n::: outer\n## Heading {.x}\n\nMore\n:::", blockStyles: MarkdownBlockStyles(css: css))
			return PagesBlockLayout.resolvingSpace(of: paragraphs, pageBreakStyle: nil).map(\.spaceBefore)
		}
		#expect(spaces(".outer { margin-top: 100pt }") == [nil, 100, nil])
		#expect(spaces(".outer { margin-top: 10pt }") == [nil, 16, nil])      // Heading 2's own space
		#expect(spaces(".outer { padding-top: 100pt }") == [nil, 124, nil])   // Body's 8pt + 100 + 16
		#expect(spaces(".outer { margin-top: 20pt; padding-top: 100pt }") == [nil, 136, nil])
		#expect(spaces(".outer { margin: 2em 0 }") == [nil, 22, nil])
		#expect(spaces(".x { margin-top: 2em }") == [nil, 36, nil])           // of the heading's 18pt
		#expect(spaces("h2, p { margin-top: 90pt }") == [nil, 90, 90, 90])
	}

	@Test("Heading type selectors preserve padding at page breaks, like classes", arguments: [1, 2, 5])
	func headingTypePadding(level: Int) throws {
		let marker = String(repeating: "#", count: level)
		let source = "Before\n\n\(marker) Chapter {.chapter}\n\nAfter"
		let typed = try write(source, css: "h\(level) { padding-top: 90pt; text-align: center }", pageBreakBeforeHeadingLevel: level)
		let named = try write(source, css: ".chapter { padding-top: 90pt; text-align: center }", pageBreakBeforeHeadingLevel: level)
		let styles = try typed.paragraphStyles()
		let namedStyles = try named.paragraphStyles()
		#expect(styles.map { $0.paraProperties?.spaceAfter } == namedStyles.map { $0.paraProperties?.spaceAfter })
		#expect(styles.map { $0.paraProperties?.pageBreakBefore } == namedStyles.map { $0.paraProperties?.pageBreakBefore })
		try #require(styles.count == 4)
		#expect(styles[1].paraProperties?.pageBreakBefore == true)
		let heading = BodyParagraph(text: "", paragraphStyle: PagesStyleID.heading(level: level))
		#expect(styles[1].paraProperties?.spaceAfter == 90 + PagesWriter.baseSpacing(of: heading).before)
		#expect(styles[2].paraProperties?.pageBreakBefore == false)
		#expect(styles[2].paraProperties?.alignment == 2)
		#expect(typed.file.markdown() == "Before\n\n\(String(repeating: "#", count: min(level, 4))) Chapter\n\nAfter")
	}

	@Test("Padding is added to the space after whatever comes before", arguments: [
		("Text", 8), ("::: series\nSeries\n:::", 24), ("---", nil), ("> [!NOTE]\n> Box", nil)
	] as [(String, Float?)])
	func paddingAfter(previous: String, spaceAfter: Float?) throws {
		let styles = try write("\(previous)\n\n::: box\nMore\n:::", css: ".box { padding-top: 8pt }").paragraphStyles()
		let above = try #require(styles.dropLast().last?.paraProperties?.spaceAfter)
		if let spaceAfter { #expect(above == spaceAfter) }
		// Pages draws the larger of the two.
		#expect(abs(try #require(styles.last?.paraProperties?.spaceBefore) - (above + 8)) < 0.001)
	}

	@Test("Space above an opening heading that starts a page leaves no blank page", arguments: [1, 5])
	func spaceAboveOpeningPageBreak(level: Int) throws {
		let marker = String(repeating: "#", count: level)
		let written = try write("\(marker) Preface {.opening}\n\n\(marker) Next", css: ".opening { margin-top: 3cm }", pageBreakBeforeHeadingLevel: level)
		let styles = try written.paragraphStyles()
		#expect(styles.count == 3)
		#expect(styles[0].paraProperties?.pageBreakBefore != true)
		#expect(styles[1].paraProperties?.pageBreakBefore == false)
		#expect(styles[1].super?.parent?.identifier == PagesStyleID.heading(level: level))
		#expect(styles[2].paraProperties?.pageBreakBefore == true)
		#expect(written.file.document.paragraphs.map(\.headingLevel) == [nil, min(level, 4), min(level, 4)])
	}

	@Test("Space above a later heading that starts a page survives the top of that page", arguments: [
		(".opening { margin-top: 90pt }", 90), (".opening { padding-top: 90pt }", 108)       // plus Heading 1's own 18pt
	] as [(String, Float)])
	func spaceAboveLaterPageBreak(css: String, space: Float) throws {
		let source = "# One\n\nText\n\n::: opening\n# Two\n:::\n\n# Three"
		let written = try write(source, css: css, pageBreakBeforeHeadingLevel: 1)
		let styles = try written.paragraphStyles()
		try #require(styles.count == 5)
		// The hairline starts the page and carries the space; the heading follows it there.
		#expect(styles[2].paraProperties?.pageBreakBefore == true)
		#expect(styles[2].paraProperties?.spaceAfter == space)
		#expect(styles[3].paraProperties?.pageBreakBefore == false)
		#expect(styles[3].super?.parent?.identifier == PagesStyleID.heading1)
		#expect(styles[4].paraProperties?.pageBreakBefore == true)
		#expect(written.file.markdown() == "# One\n\nText\n\n# Two\n\n# Three")
	}

	@Test("Space above the first paragraph survives the top of the page")
	func spaceAtTop() throws {
		let written = try write("::: {.titlepage}\nDown the page\n:::", css: ".titlepage { padding-top: 6cm; text-align: center }")
		let styles = try written.paragraphStyles()
		#expect(styles.count == 2)
		#expect(abs(try #require(styles[0].paraProperties?.spaceAfter) - 170.08) < 0.01)
		#expect(abs(try #require(styles[1].paraProperties?.spaceBefore) - 170.08) < 0.01)
		#expect(styles[1].paraProperties?.alignment == 2)
		#expect(written.file.markdown() == "Down the page")
		#expect(written.file.plainText() == "Down the page")
	}

	// MARK: - Title-page styles

	@Test("Each role is a named style, listed wherever Pages lists its own", arguments: PagesTitlePageRole.allCases)
	func namedStyles(role: PagesTitlePageRole) throws {
		let written = try write(Self.titlePage)
		let style = try written.style(role.styleID)
		#expect(style.super?.name == role.rawValue.capitalized)
		#expect(style.super?.stylesheet?.identifier == PagesStyleID.stylesheet)
		#expect(style.super?.isVariation != true)
		#expect(style.charProperties?.fontSize == role.appearance.fontSize)
		let expected: Int32 = role == .copyright ? 0 : 2
		#expect(style.paraProperties?.alignment == expected)

		func references(_ messages: [ProtobufMessage], _ field: Int) -> [UInt64] { messages.compactMap { $0.varint(field) } }
		let stylesheet = ProtobufMessage(try #require(written.objects[PagesStyleID.stylesheet]).payload)
		#expect(references(stylesheet.messages(1), 1).filter { $0 == role.styleID }.count == 1)
		#expect(references(stylesheet.messages(2).compactMap { $0.message(2) }, 1).contains(role.styleID))
		let theme = ProtobufMessage(try #require(written.objects[1731480]).payload)
		#expect(references(try #require(theme.message(1)?.message(110)).messages(7), 1).filter { $0 == role.styleID }.count == 1)
		let package = ProtobufMessage(try #require(written.objects.values.first { $0.type == 11006 }).payload)
		func component(_ name: String) throws -> ProtobufMessage {
			try #require(package.messages(3).first { $0.bytes(2).map { String(decoding: $0, as: UTF8.self) } == name })
		}
		#expect(references(try component("Document").messages(6), 2).filter { $0 == role.styleID }.count == 1)
		#expect(references(try component("DocumentStylesheet").messages(11), 1).filter { $0 == role.styleID }.count == 1)
		#expect(try #require(package.varint(1)) >= role.styleID)
	}

	@Test("The styles are registered in a document with tables and images too")
	func withTablesAndImages() throws {
		let source = Self.titlePage + "\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n![](pic.png){width=50%}\n"
		let written = try write(source, image: png(width: 480, height: 240))
		let package = ProtobufMessage(try #require(written.objects.values.first { $0.type == 11006 }).payload)
		let registered = package.messages(3).flatMap { $0.messages(11) }.compactMap { $0.varint(1) }
		#expect(registered.contains(PagesTitlePageRole.author.styleID))
		#expect(written.file.markdown().contains("| 1 | 2 |"))
	}

	@Test("CSS normal clears the template Title weight on the named style")
	func cssFontWeight() throws {
		let source = """
			::: titlepage
			# The Book {.title}

			::: author
			A. Writer
			:::
			:::
			"""
		let written = try write(source, css: ".titlepage .title { font-weight: normal; }")
		#expect(try written.style(PagesStyleID.title).charProperties?.bold == false)
		#expect(written.file.document.paragraphs.first?.bold == false)
	}

	@Test("Headings keep their own default weight while title-page paragraphs inherit", arguments: [".titlepage", "div"])
	func headingFontWeight(selector: String) throws {
		let heading = try write("::: titlepage\n# The Book {.title}\n:::", css: "\(selector) { font-weight: normal }")
		let baseline = try write("# The Book {.title}")
		#expect(try heading.style(PagesStyleID.title).charProperties?.bold == baseline.style(PagesStyleID.title).charProperties?.bold)
		#expect(heading.file.document.paragraphs.first?.bold == true)
		let paragraph = try write("::: titlepage\n::: title\nThe Book\n:::\n:::", css: "\(selector) { font-weight: normal }")
		#expect(try paragraph.style(PagesStyleID.title).charProperties?.bold == false)
		#expect(paragraph.file.document.paragraphs.first?.bold == false)
	}

	@Test("Weights inherit from the nearest element and style each role's first paragraph")
	func inheritedFontWeights() throws {
		let source = """
			::: titlepage
			# The **Book** {.title}

			::: author
			A. Writer
			:::

			::: subtitle
			A *fine* subtitle
			:::

			::: author regular
			Another writer
			:::
			:::
			"""
		let written = try write(source, css: """
			.titlepage { font-weight: bold !important }
			.titlepage .title { font-weight: normal }
			.regular { font-weight: normal }
			""")
		#expect(try written.style(PagesStyleID.title).charProperties?.bold == false)
		#expect(try written.style(PagesTitlePageRole.author.styleID).charProperties?.bold == true)
		#expect(try written.style(PagesTitlePageRole.subtitle.styleID).charProperties?.bold == true)
		#expect(written.file.document.paragraphs[0].bold == false)
		#expect(written.file.document.paragraphs[1].bold)
		#expect(written.file.markdown().contains("**Book**"))
		#expect(written.file.markdown().contains("*fine*"))
		let direct = try write(Self.titlePage, styles: .init(classes: ["author": .init(fontWeight: .bold)]))
		#expect(try direct.style(PagesTitlePageRole.author.styleID).charProperties?.bold == true)
	}

	@Test("Absent and unsupported weights preserve defaults", arguments: ["", ".title { font-weight: 400 }", ".author { font-weight: bolder }"])
	func defaultFontWeights(css: String) throws {
		let baseline = try write(Self.titlePage)
		let written = try write(Self.titlePage, css: css)
		for role in PagesTitlePageRole.allCases {
			#expect(try written.style(role.styleID).charProperties?.bold == baseline.style(role.styleID).charProperties?.bold)
		}
	}

	@Test("The caller sets a style's colour, with a stylesheet or without")
	func colours() throws {
		func red(_ written: Written, _ role: PagesTitlePageRole) throws -> Float? {
			try written.style(role.styleID).charProperties?.fontColor?.r
		}
		let css = try write(Self.titlePage, css: "h1.title { color: #ff0000 } .subtitle { color: rgb(51, 0, 0) }")
		#expect(try red(css, .title) == 1)
		#expect(try red(css, .subtitle) == 0.2)
		#expect(try red(css, .author) == 0)
		let direct = try write(Self.titlePage, styles: MarkdownBlockStyles(classes: ["copyright": .init(color: "#FF0000")]))
		#expect(try red(direct, .copyright) == 1)
	}

	@Test("A title page reads back as its text: no headings, no emphasis but its own")
	func readsBack() throws {
		let file = try write(Self.titlePage).file
		#expect(file.markdown() == """
			# The Book

			A **bold** subtitle

			Series One

			A. Writer

			© 2026 A. Writer. All rights reserved, and a good deal more small print than there is body text here.

			Body text.
			""")
		#expect(file.document.paragraphs.map(\.titlePageRole) == [nil, .subtitle, .series, .author, .copyright, nil])
		#expect(MarkdownToPages.paragraphs(file.markdown()).map(\.text) == MarkdownToPages.paragraphs(Self.titlePage).map(\.text))
	}

	@Test("A title that isn't a heading reads back as a paragraph")
	func titleParagraph() throws {
		let written = try write("::: title\nThe Book\n:::\n\nBody.")
		#expect(written.file.markdown() == "The Book\n\nBody.")
		#expect(written.file.document.paragraphs.first?.titlePageRole == .title)
		#expect(try written.paragraphStyles().first?.super?.parent?.identifier == PagesStyleID.title)
	}

	@Test("Heading classes that name chapters keep the heading")
	func chapterClasses() {
		let paragraphs = MarkdownToPages.paragraphs("# Copyright {.copyright}\n\n## Part {.title}")
		#expect(paragraphs.map(\.paragraphStyle) == [PagesStyleID.heading1, PagesStyleID.heading2])
	}

	@Test("The directory package carries the styles too")
	func directoryPackage() throws {
		#expect(try write(Self.titlePage, packaging: .package).file.document.paragraphs[1].titlePageRole == .subtitle)
	}

	// MARK: - Unchanged documents

	@Test("Without styles for its classes a document gets no new style")
	func untouched() throws {
		let source = "# Title {.prelim}\n\n::: {.book .centre}\nText\n:::\n"
		let attributed = try write(source)
		let plain = try write("# Title\n\nText\n")
		#expect(Set(attributed.objects.keys) == Set(plain.objects.keys))
		for (id, object) in plain.objects { #expect(attributed.objects[id]?.payload == object.payload) }
		#expect(attributed.objects[PagesTitlePageRole.author.styleID] == nil)
	}
}
