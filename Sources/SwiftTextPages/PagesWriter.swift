import SwiftTextIWA
import Foundation
import SwiftTextMarkdown

/// Writes a `.pages` document from scratch.
///
/// Assembles a built-in template's captured object graph (see ``PagesTemplate``),
/// injects body content into its text storage, gives the document a fresh
/// identity, and re-zips — with no Apple frameworks and nothing bundled at
/// runtime beyond the template data compiled into the module.
public final class PagesWriter {
	private let template: PagesTemplate

	init(template: PagesTemplate) {
		self.template = template
	}

	/// Creates a writer backed by the built-in blank template.
	public convenience init() {
		self.init(template: .blank)
	}

	// MARK: Plain text

	/// Writes a document whose body is `text`, with paragraphs separated by
	/// newlines, in the template's default body style.
	public func write(text: String, to url: URL) throws {
		let paragraphs = text.split(separator: "\n", omittingEmptySubsequences: false).map {
			BodyParagraph(text: String($0), paragraphStyle: PagesStyleID.body)
		}
		try write(paragraphs: paragraphs, to: url)
	}

	// MARK: Structured body

	/// Writes a document whose body is the given paragraphs (each carrying its
	/// paragraph style, list membership, and inline style runs). With
	/// `pageBreakBeforeHeadingLevel`, headings of that level each start a new page;
	/// `alertColors` colours the alert boxes; `textAlignment` aligns body paragraphs and
	/// list items.
	func write(paragraphs inputParagraphs: [BodyParagraph], baseURL: URL? = nil,
	           pageBreakBeforeHeadingLevel: Int? = nil, alertColors: MarkdownAlertColors = .builtIn,
	           textAlignment: MarkdownTextAlignment = .none, to url: URL) throws {
		let identity = DocumentIdentity.fresh()
		let registry = BodyObjectRegistry(alertColors: alertColors, textAlignment: textAlignment)

		// Alert boxes and rules get their CSS spacing (in em of the body font size),
		// which also adds each box's end paragraph — so this runs before anything that
		// indexes paragraphs (tables, images).
		let fontSize = try bodyFontSize()
		let inputParagraphs = PagesBoxLayout.apply(to: Self.keepingSpaceAtTop(inputParagraphs), fontSize: fontSize, baseSpacing: Self.baseSpacing(of:))
		let titlePageStyles = PagesTitlePageStyles(paragraphs: inputParagraphs)

		// Native tables: build the object set for every table paragraph and inject it
		// into the captured components (the grid lives in `Index/Tables/*`, the model
		// in the calc engine, the anchor in the body's #9 run table).
		let tables = inputParagraphs.compactMap(\.table)
		let tableArtifacts = tables.isEmpty ? nil : try PagesTableBuilder.build(tables)

		// Point each table paragraph's attachment at its (relocated) drawable-attachment
		// id, in document order, so the body's #9 run table anchors the right table.
		var paragraphs = inputParagraphs
		if let tableArtifacts {
			var tableIndex = 0
			for index in paragraphs.indices where paragraphs[index].table != nil {
				paragraphs[index].attachment = tableArtifacts.attachmentIDs[tableIndex]
				tableIndex += 1
			}
		}

		// Inline images: resolve each image paragraph's source against `baseURL`, embed
		// the bytes (`Data/` + a PackageMetadata DataInfo), and point its #9 anchor at
		// the image's drawable attachment. Unresolved images degrade to alt-text.
		guard let documentTemplate = template.data(for: "Index/Document.iwa") else {
			throw PagesWriteError.malformedTemplate("Index/Document.iwa")
		}
		let bodyID = try bodyStorageIdentifier(in: Data(documentTemplate))
		var imageInputs = [PagesImageBuilder.Input]()
		var imageParagraphIndices = [Int]()
		for index in paragraphs.indices {
			guard let ref = paragraphs[index].image else { continue }
			let source = URL(fileURLWithPath: ref.source)
			if let baseURL,
			   let bytes = try? [UInt8](Data(contentsOf: baseURL.appendingPathComponent(ref.source))), !bytes.isEmpty {
				let base = Self.imageBaseName(source.deletingPathExtension().lastPathComponent)
				let ext = source.pathExtension.isEmpty ? "png" : source.pathExtension.lowercased()
				imageInputs.append(.init(bytes: bytes, baseName: base, pathExtension: ext, width: ref.width))
				imageParagraphIndices.append(index)
			} else {
				paragraphs[index].text = ref.alt.isEmpty ? "[image]" : ref.alt
				paragraphs[index].image = nil
				var italic = InlineStyle(); italic.italic = true
				paragraphs[index].runs = [BodyParagraph.StyledRun(start: 0, length: paragraphs[index].text.utf16.count, style: italic)]
			}
		}
		let imageArtifacts = imageInputs.isEmpty ? nil : PagesImageBuilder.build(imageInputs, bodyStorageID: bodyID)
		if let imageArtifacts {
			for (k, index) in imageParagraphIndices.enumerated() {
				paragraphs[index].attachment = imageArtifacts.attachmentIDs[k]
			}
		}

		// Native footnotes: collect every note (document order = paragraph order, then
		// offset order) and build the content storage + marks; the body serializer wires
		// the #16 reference run table from the resulting mark ids in the same order.
		let footnoteTexts = paragraphs.flatMap { $0.footnoteRefs.sorted { $0.offset < $1.offset }.map(\.text) }
		let footnoteArtifacts = footnoteTexts.isEmpty ? nil : PagesFootnoteBuilder.build(footnoteTexts)

		var zip = StoredZipWriter()
		for entry in template.entries {
			guard var data = template.data(for: entry.path) else {
				throw PagesWriteError.malformedTemplate(entry.path)
			}
			switch entry.path {
			case "Index/Document.iwa":
				data = try buildDocument(from: data, paragraphs: paragraphs, registry: registry,
				                         extraObjects: (imageArtifacts?.objects ?? []) + (footnoteArtifacts?.objects ?? []),
				                         footnoteMarkIDs: footnoteArtifacts?.bodyMarkIDs ?? [],
				                         footnoteCharStyleID: footnoteArtifacts?.charStyleID)
				if let titlePageStyles { data = [UInt8](try titlePageStyles.addingPresets(to: Data(data))) }
			case "Index/DocumentStylesheet.iwa":
				data = try applyingStylesheet(to: data, pageBreakBeforeHeadingLevel: pageBreakBeforeHeadingLevel, bodyFontSize: fontSize,
				                              paragraphAlignment: textAlignment.paragraph)
				if let titlePageStyles { data = [UInt8](try titlePageStyles.addingStyles(to: Data(data))) }
			case "Index/Metadata.iwa" where registry.didSynthesize || tableArtifacts != nil || imageArtifacts != nil || footnoteArtifacts != nil
				|| titlePageStyles != nil:
				// Document.iwa is processed earlier in this loop, so `registry` already
				// reflects any synthesized objects by the time Metadata is written.
				let synthesizedMax = registry.didSynthesize ? registry.maxIdentifier : 0
				let newMax = max(synthesizedMax, imageArtifacts?.maxObjectID ?? 0, footnoteArtifacts?.maxObjectID ?? 0,
				                 titlePageStyles == nil ? 0 : PagesTitlePageStyles.maxIdentifier)
				if let tableArtifacts {
					// Tables ship their own captured PackageMetadata (component layout).
					data = try tablePackageMetadata(
						highWaterMark: max(newMax, tableArtifacts.maxObjectID),
						tableCount: tableArtifacts.tableCount,
						styleComponentRefs: tableArtifacts.styleComponentRefs
					)
				}
				if registry.didSynthesize || imageArtifacts != nil || footnoteArtifacts != nil || titlePageStyles != nil {
					// Register embedded image media (DataInfo #4) + raise the object-id mark
					// to cover the appended body/image/footnote objects.
					data = try addingImageMetadata(to: data, dataInfos: imageArtifacts?.dataInfos ?? [],
					                                highWaterMark: newMax, titlePageStyles: titlePageStyles)
				}
			case "Metadata/Properties.plist":
				data = try rewritingProperties(data, identity: identity)
			case "Metadata/DocumentIdentifier":
				data = Array(identity.documentUUID.utf8)
			default:
				break
			}
			// Append any captured table records destined for this component.
			if let append = tableArtifacts?.appendsByFile[entry.path] {
				data = [UInt8](try IWAArchive.appendingRecordStream(append, to: Data(data)))
			}
			zip.add(path: entry.path, data: data)
		}
		// Add the new table component files (`Index/Tables/*`).
		if let tableArtifacts {
			for (path, fileData) in tableArtifacts.newFiles.sorted(by: { $0.key < $1.key }) {
				zip.add(path: path, data: fileData)
			}
		}
		// Add embedded image media files (`Data/*`).
		if let imageArtifacts {
			for file in imageArtifacts.dataFiles {
				zip.add(path: file.path, data: file.bytes)
			}
		}
		try zip.finish().write(to: url, options: .atomic)
	}

	/// A cleaned base name for an embedded image's `Data/` file: alphanumerics and
	/// dashes only, so the on-disk name is portable.
	private static func imageBaseName(_ raw: String) -> String {
		let cleaned = raw.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
		let name = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
		return name.isEmpty ? "image" : name
	}

	/// Adds image media registrations to a `PackageMetadata`: appends each `DataInfo`
	/// (field #4) and raises the object-id high-water mark (field #1). Added title-page
	/// styles are registered too.
	private func addingImageMetadata(to metadataIWA: [UInt8], dataInfos: [[UInt8]], highWaterMark: UInt64,
	                                 titlePageStyles: PagesTitlePageStyles?) throws -> [UInt8] {
		let data = Data(metadataIWA)
		guard let pm = try IWAArchive.objects(from: data).first(where: { $0.type == 11006 }) else { return metadataIWA }
		let updated = try IWAArchive.replacingPayload(in: data, objectID: pm.identifier) { payload in
			let message = ProtobufMessage(payload)
			let current = message.varint(1) ?? 0
			var writer = ProtobufWriter()
			for field in message.fields where field.number != 1 { writer.append(field) }
			writer.varintField(1, max(current, highWaterMark))
			for dataInfo in dataInfos { writer.bytesField(4, dataInfo) }
			return titlePageStyles?.addingMetadata(to: writer.bytes) ?? writer.bytes
		}
		return [UInt8](updated)
	}

	/// The captured table document's `PackageMetadata`, relocated to cover every
	/// table in this document: the id high-water mark (`#1`) is raised, each extra
	/// table's `Index/Tables/*` components are registered, and the cross-references
	/// are cloned at the matching id offsets (see `PagesTableBuilder`).
	private func tablePackageMetadata(highWaterMark: UInt64, tableCount: Int, styleComponentRefs: [UInt64: [UInt64]]) throws -> [UInt8] {
		guard let data = Data(base64Encoded: PagesTableTemplate.metadataBase64) else {
			throw PagesWriteError.malformedTemplate("Index/Metadata.iwa")
		}
		guard let packageMetadata = try IWAArchive.objects(from: data).first(where: { $0.type == 11006 }) else {
			return [UInt8](data)
		}
		let current = ProtobufMessage(packageMetadata.payload).varint(1) ?? 0
		let updated = try IWAArchive.replacingPayload(in: data, objectID: packageMetadata.identifier) { payload in
			PagesTableBuilder.relocateComponentMetadata(payload, tableCount: tableCount, highWaterMark: max(highWaterMark, current), styleComponentRefs: styleComponentRefs)
		}
		return [UInt8](updated)
	}

	// MARK: Document component

	/// Rebuilds `Index/Document.iwa`: replaces the body storage with serialized
	/// paragraphs, then appends any character-style objects the body references.
	private func buildDocument(
		from documentIWA: [UInt8],
		paragraphs: [BodyParagraph],
		registry: BodyObjectRegistry,
		extraObjects: [IWAObject] = [],
		footnoteMarkIDs: [UInt64] = [],
		footnoteCharStyleID: UInt64? = nil
	) throws -> [UInt8] {
		let data = Data(documentIWA)
		let bodyID = try bodyStorageIdentifier(in: data)
		var edited = try IWAArchive.replacingPayload(in: data, objectID: bodyID) { payload in
			PagesBodySerializer.body(from: paragraphs, templatePayload: payload, registry: registry, footnoteMarkIDs: footnoteMarkIDs, footnoteCharStyleID: footnoteCharStyleID)
		}
		if registry.didSynthesize {
			edited = try IWAArchive.appending(registry.synthesizedObjects, to: edited)
		}
		if !extraObjects.isEmpty {
			edited = try IWAArchive.appending(extraObjects, to: edited)
		}
		return [UInt8](edited)
	}

	/// One paragraph style's curated appearance. Every value is written into the *style
	/// object* (not per paragraph), so editing the style in Pages — e.g. resizing
	/// "Heading 1" — recascades to every paragraph that uses it.
	private struct StyleSpec {
		let id: UInt64
		var fontSize: Float?          // points (char_properties)
		var spaceBefore: Float = 0          // points
		var spaceAfter: Float = 0           // points
		var lineSpacing: Float?       // relative multiple
		var color: (r: Float, g: Float, b: Float)?
	}

	/// The default "stylesheet" applied to generated documents — the Pages counterpart
	/// to the MD→HTML/PDF CSS. A clear size hierarchy (the blank theme's headings are
	/// nearly the same size), comfortable body line spacing, and a neutral Heading 4
	/// (the theme ships it red). Tunable defaults: the user can still edit any style.
	private static let stylesheet: [StyleSpec] = [
		.init(id: PagesStyleID.body, spaceAfter: 8, lineSpacing: 1.2),
		.init(id: PagesStyleID.title, fontSize: 32, spaceAfter: 16),
		.init(id: PagesStyleID.heading1, fontSize: 24, spaceBefore: 18, spaceAfter: 6),
		.init(id: PagesStyleID.heading2, fontSize: 18, spaceBefore: 16, spaceAfter: 6),
		.init(id: PagesStyleID.heading3, fontSize: 15, spaceBefore: 14, spaceAfter: 4)
		// Heading 4 is rebuilt below (the theme's "Heading Red" can't be recolored via
		// the paragraph style — see applyingStylesheet).
	]

	/// Edits `DocumentStylesheet.iwa` to install the default stylesheet: each style
	/// object is rewritten in place (size/spacing/line-spacing/color), the block-quote
	/// style is built, and link text is colored. All other styles are preserved.
	/// `pageBreakBeforeHeadingLevel` adds a page break before that heading style;
	/// `paragraphAlignment` aligns the Body and Block Quote styles.
	private func applyingStylesheet(to stylesheetIWA: [UInt8], pageBreakBeforeHeadingLevel: Int? = nil, bodyFontSize: Float = 11,
	                                paragraphAlignment: MarkdownTextAlignment.Alignment? = nil) throws -> [UInt8] {
		let em = bodyFontSize
		func ems(_ value: Double) -> Float { Float(value) * em }
		var data = Data(stylesheetIWA)
		for spec in Self.stylesheet {
			data = try IWAArchive.replacingPayload(in: data, objectID: spec.id) { payload in
				var p = PagesBodySerializer.settingSpacing(in: payload, spaceBefore: spec.spaceBefore, spaceAfter: spec.spaceAfter)
				if let size = spec.fontSize { p = PagesBodySerializer.settingFontSize(in: p, points: size) }
				if let ls = spec.lineSpacing { p = PagesBodySerializer.settingLineSpacing(in: p, multiple: ls) }
				if let c = spec.color { p = PagesBodySerializer.settingTextColor(in: p, red: c.r, green: c.g, blue: c.b) }
				return p
			}
		}
		if let body = try IWAArchive.objects(from: data).first(where: { $0.identifier == PagesStyleID.body })?.payload {
			// Block quote: a copy of the (known-safe) Body style — left-aligned (a modest
			// 14.173pt ≈ 0.5cm indent, not a deep inset), italic + gray, with a left vertical
			// rule (the HTML-style bar), under a unique identifier. (Editing the special
			// "Default" style crashes Pages; repurposing a real style is safe.) Indents/bar/
			// colour reverse-engineered from a Pages-authored quote.
			var blockQuote = PagesBodySerializer.settingStyleIdentity(in: body, name: "Block Quote", identifier: PagesStyleIdentifier.blockQuote)
			blockQuote = PagesBodySerializer.settingSpacing(in: blockQuote, spaceBefore: 8, spaceAfter: 8)
			blockQuote = PagesBodySerializer.settingIndents(in: blockQuote, left: 14.173, firstLine: 14.173)
			blockQuote = PagesBodySerializer.settingItalic(in: blockQuote)
			blockQuote = PagesBodySerializer.settingTextColor(in: blockQuote, red: 0.4, green: 0.4, blue: 0.4)
			blockQuote = PagesBodySerializer.settingLeftRule(in: blockQuote, red: 0.795, green: 0.795, blue: 0.795, width: 4)
			data = try IWAArchive.replacingPayload(in: data, objectID: PagesStyleID.blockQuote) { _ in blockQuote }

			// Heading 4: the blank theme ships it as a red "Heading Red". Rather than
			// recolor in place, rebuild it from the Body style — black, bold, 13pt —
			// keeping the stable "Heading 4" identifier so the reader still maps
			// `####` ↔ this style.
			var heading4 = PagesBodySerializer.settingStyleIdentity(in: body, name: "Heading 4", identifier: "text-14-paragraphstyle-Heading 4")
			heading4 = PagesBodySerializer.settingBold(in: heading4)
			heading4 = PagesBodySerializer.settingFontSize(in: heading4, points: 13)
			heading4 = PagesBodySerializer.settingSpacing(in: heading4, spaceBefore: 12, spaceAfter: 4)
			data = try IWAArchive.replacingPayload(in: data, objectID: PagesStyleID.heading4) { _ in heading4 }

			// Code block ("preformatted"): a copy of Body in a monospace face, a touch
			// smaller, tight line spacing, distinct code color, and clear space before/after
			// (the whole block is one paragraph with soft line breaks, so this spacing is a
			// margin around the block, not a gap between lines). It's framed like an HTML
			// `<pre>`: a rounded box with a subtle gray fill and a thin border on all edges,
			// with ~5.669pt (0.2cm) interior padding via the indents (RE'd from a Pages quote).
			// Repurposes the unused "Caption" style (real style ⇒ its para_properties apply).
			let code = PagesBodySerializer.codeTextColor
			var codeBlock = PagesBodySerializer.settingStyleIdentity(in: body, name: "Code Block", identifier: PagesStyleIdentifier.codeBlock)
			codeBlock = PagesBodySerializer.settingFontName(in: codeBlock, name: "Menlo-Regular")
			codeBlock = PagesBodySerializer.settingFontSize(in: codeBlock, points: 10)
			codeBlock = PagesBodySerializer.settingLineSpacing(in: codeBlock, multiple: 1.2)
			codeBlock = PagesBodySerializer.settingIndents(in: codeBlock, left: 5.669, firstLine: 5.669, right: 5.669)
			codeBlock = PagesBodySerializer.settingSpacing(in: codeBlock, spaceBefore: 12, spaceAfter: 12)
			codeBlock = PagesBodySerializer.settingTextColor(in: codeBlock, red: code.r, green: code.g, blue: code.b)
			codeBlock = PagesBodySerializer.settingBoxFrame(in: codeBlock, fill: (0.572, 0.572, 0.572, 0.121), stroke: (0, 0, 0), strokeWidth: 0.25)
			data = try IWAArchive.replacingPayload(in: data, objectID: PagesStyleID.codeBlock) { _ in codeBlock }

			// Alerts ("callouts", `> [!NOTE]`): two base styles that mirror the HTML/PDF
			// `.markdown-alert` box — a left border on a tinted background, 0.4cm inner
			// padding, coloured text — in the neutral palette. Each kind in the document
			// uses a synthesized variation of them in its own colours (the registry).
			// Repurposes the unused "Label" / "Label Dark" styles (same reason as above).
			let neutral = MarkdownAlertPalette.neutral
			let neutralText = MarkdownAlertPalette.components(neutral.text)
			// Horizontal padding: CSS `padding: … 1em` inside the 4px (3pt) left border.
			let inlinePadding = ems(MarkdownAlertLayout.paddingInlineEm) + Float(MarkdownAlertLayout.borderWidthPoints)
			var callout = PagesBodySerializer.settingStyleIdentity(in: body, name: "Callout", identifier: PagesStyleIdentifier.callout)
			callout = PagesBodySerializer.settingIndents(in: callout, left: inlinePadding, firstLine: inlinePadding, right: ems(MarkdownAlertLayout.paddingInlineEm))
			callout = PagesBodySerializer.settingSpacing(in: callout, spaceBefore: 0, spaceAfter: ems(MarkdownAlertLayout.paragraphMarginEm))
			callout = PagesBodySerializer.settingCalloutFrame(in: callout, palette: neutral)
			callout = PagesBodySerializer.settingTextColor(in: callout, red: neutralText.r, green: neutralText.g, blue: neutralText.b)
			callout = PagesBodySerializer.settingKeep(in: callout, withNext: false, linesTogether: true)
			data = try IWAArchive.replacingPayload(in: data, objectID: PagesStyleID.calloutBody) { _ in callout }

			var calloutTitle = PagesBodySerializer.settingStyleIdentity(in: body, name: "Callout Title", identifier: PagesStyleIdentifier.calloutTitle)
			calloutTitle = PagesBodySerializer.settingBold(in: calloutTitle)
			calloutTitle = PagesBodySerializer.settingIndents(in: calloutTitle, left: inlinePadding, firstLine: inlinePadding, right: ems(MarkdownAlertLayout.paddingInlineEm))
			calloutTitle = PagesBodySerializer.settingSpacing(in: calloutTitle, spaceBefore: ems(MarkdownAlertLayout.paddingBlockEm),
			                                                  spaceAfter: ems(MarkdownAlertLayout.collapsedGap(MarkdownAlertLayout.titleMarginBottomEm, MarkdownAlertLayout.paragraphMarginEm)))
			calloutTitle = PagesBodySerializer.settingCalloutFrame(in: calloutTitle, palette: neutral)
			calloutTitle = PagesBodySerializer.settingTextColor(in: calloutTitle, red: neutralText.r, green: neutralText.g, blue: neutralText.b)
			calloutTitle = PagesBodySerializer.settingKeep(in: calloutTitle, withNext: true, linesTogether: true)
			data = try IWAArchive.replacingPayload(in: data, objectID: PagesStyleID.calloutTitle) { _ in calloutTitle }

			// Horizontal rule (`---`): an empty paragraph whose bottom border is the rule —
			// a native Borders & Rules line that spans the column, like CSS `hr`
			// (`border-top: 1px solid #ddd; margin: 1.2em 0`). Hairline type keeps the
			// empty line out of the way; PagesBoxLayout sets the margins per rule.
			var rule = PagesBodySerializer.settingStyleIdentity(in: body, name: "Rule", identifier: PagesStyleIdentifier.rule)
			rule = PagesBodySerializer.settingFontSize(in: rule, points: PagesBoxLayout.hairlineFontSize)
			rule = PagesBodySerializer.settingSpacing(in: rule, spaceBefore: max(0, ems(MarkdownAlertLayout.ruleMarginEm) - PagesBoxLayout.hairlineLineHeight),
			                                         spaceAfter: ems(MarkdownAlertLayout.ruleMarginEm))
			rule = PagesBodySerializer.settingBottomRule(in: rule, gray: Float(0xDD) / 255, width: 0.75)
			data = try IWAArchive.replacingPayload(in: data, objectID: PagesStyleID.rule) { _ in rule }
		}
		// After the styles copied from Body above, so the code block, alert boxes and rules
		// keep their left alignment. A quote's paragraphs are `<p>`s too.
		if let alignment = paragraphAlignment {
			for style in [PagesStyleID.body, PagesStyleID.blockQuote] {
				data = try IWAArchive.replacingPayload(in: data, objectID: style) { payload in
					PagesBodySerializer.settingAlignment(in: payload, alignment.pagesValue)
				}
			}
		}
		// After the Heading 4 rebuild above, so a level-4 break isn't overwritten.
		if let level = pageBreakBeforeHeadingLevel, (1...6).contains(level) {
			data = try IWAArchive.replacingPayload(in: data, objectID: PagesStyleID.heading(level: level)) { payload in
				PagesBodySerializer.settingPageBreakBefore(in: payload)
			}
		}
		return [UInt8](data)
	}

	/// The template's Body font size (char_properties #3 of the Body style): the `em`
	/// that alert boxes and rules are spaced in.
	func bodyFontSize() throws -> Float {
		guard let stylesheet = template.data(for: "Index/DocumentStylesheet.iwa"),
			  let body = try IWAArchive.objects(from: Data(stylesheet)).first(where: { $0.identifier == PagesStyleID.body }),
			  let charProperties = ProtobufMessage(body.payload).message(11),
			  let size = charProperties.float(3), size > 0 else { return 11 }
		return size
	}

	/// A paragraph's spacing in its own style, as this writer configures the styles —
	/// what the box layout collapses its margins against.
	static func baseSpacing(of paragraph: BodyParagraph) -> (before: Float, after: Float) {
		if paragraph.blockQuote { return (8, 8) }
		if let look = paragraph.titlePageStyle?.appearance { return (look.spaceBefore, look.spaceAfter) }
		switch paragraph.paragraphStyle {
		case PagesStyleID.codeBlock: return (12, 12)
		case PagesStyleID.heading4: return (12, 4)
		default:
			if let spec = stylesheet.first(where: { $0.id == paragraph.paragraphStyle }) {
				return (spec.spaceBefore, spec.spaceAfter)
			}
			return (0, 0)
		}
	}

	/// The font size this writer gives a style, or `nil` where it keeps the body size.
	static func fontSize(ofStyle style: UInt64) -> Float? {
		style == PagesStyleID.heading4 ? 13 : stylesheet.first { $0.id == style }?.fontSize
	}

	/// Pages drops a paragraph's space before at the top of a page (see ``PagesBoxLayout``),
	/// so a stylesheet's space above the document's first paragraph — a title moved down the
	/// page — goes into the space after an empty hairline paragraph ahead of it.
	private static func keepingSpaceAtTop(_ paragraphs: [BodyParagraph]) -> [BodyParagraph] {
		guard let first = paragraphs.first, let space = first.spaceBefore, space > 0 else { return paragraphs }
		return [BodyParagraph(text: "", paragraphStyle: PagesStyleID.body, isSeparator: true, spaceAfter: space)] + paragraphs
	}

	/// The identifier of the document body's text storage: the root
	/// `DocumentArchive` (type 10000) points at it via field 4.
	private func bodyStorageIdentifier(in documentIWA: Data) throws -> UInt64 {
		for object in try IWAArchive.objects(from: documentIWA) where object.type == 10000 {
			if let reference = ProtobufMessage(object.payload).message(4),
			   let identifier = reference.varint(1) {
				return identifier
			}
		}
		throw PagesWriteError.bodyStorageNotFound
	}

	// MARK: Metadata identity

	/// Replaces the document's UUIDs so each written file is a distinct document.
	private func rewritingProperties(_ data: [UInt8], identity: DocumentIdentity) throws -> [UInt8] {
		guard var plist = try PropertyListSerialization.propertyList(
			from: Data(data), options: [], format: nil
		) as? [String: Any] else {
			return data
		}
		plist["documentUUID"] = identity.documentUUID
		plist["shareUUID"] = identity.documentUUID
		plist["stableDocumentUUID"] = identity.documentUUID
		plist["privateUUID"] = identity.privateUUID
		plist["versionUUID"] = identity.versionUUID
		plist["revision"] = "0::" + identity.versionUUID
		let out = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
		return [UInt8](out)
	}
}

/// A fresh set of document identifiers for a written `.pages`.
private struct DocumentIdentity {
	let documentUUID: String
	let versionUUID: String
	let privateUUID: String

	static func fresh() -> DocumentIdentity {
		DocumentIdentity(
			documentUUID: UUID().uuidString,
			versionUUID: UUID().uuidString,
			privateUUID: UUID().uuidString
		)
	}
}

/// Errors raised while writing a `.pages` document.
public enum PagesWriteError: Error, LocalizedError {
	case malformedTemplate(String)
	case bodyStorageNotFound

	public var errorDescription: String? {
		switch self {
		case .malformedTemplate(let path):
			return "Pages template entry could not be decoded: \(path)"
		case .bodyStorageNotFound:
			return "Could not locate the document body storage in the template."
		}
	}
}
