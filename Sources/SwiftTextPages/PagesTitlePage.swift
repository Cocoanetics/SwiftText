import SwiftTextIWA
import SwiftTextMarkdown
import Foundation

/// The paragraph styles of a book's opening pages, named after the classes the PDF and
/// EPUB title page uses: `::: subtitle` … `:::`.
public enum PagesTitlePageRole: String, CaseIterable, Sendable {
	case title, subtitle, series, author, copyright
}

extension PagesTitlePageRole {
	/// The role a fenced div's classes name, if any.
	init?(classes: [String]) {
		guard let role = Self.allCases.first(where: { classes.contains($0.rawValue) }) else { return nil }
		self = role
	}

	/// The paragraph style object. The template's own Title is the only spare style in
	/// Pages' Paragraph Styles menu; the others are added to the stylesheet.
	var styleID: UInt64 {
		switch self {
		case .title: return PagesStyleID.title
		case .subtitle: return PagesTitlePageStyles.baseID
		case .series: return PagesTitlePageStyles.baseID + 1
		case .author: return PagesTitlePageStyles.baseID + 2
		case .copyright: return PagesTitlePageStyles.baseID + 3
		}
	}

	/// The stable `style_identifier` the reader recognizes. `title` marks a variation of
	/// the Title style: Title itself reads back as a level-1 heading.
	var styleIdentifier: String { "swifttext-" + rawValue }

	init?(styleIdentifier: String) {
		guard let role = Self.allCases.first(where: { $0.styleIdentifier == styleIdentifier }) else { return nil }
		self = role
	}

	/// The style's appearance: sizes and distances follow the PDF title page. None is bold
	/// or italic but Title, whose weight comes from the template.
	var appearance: (fontSize: Float, spaceBefore: Float, spaceAfter: Float, alignment: MarkdownTextAlignment.Alignment, color: String?) {
		switch self {
		case .title: return (32, 0, 16, .center, nil)
		case .subtitle: return (16, 0, 8, .center, "555555")
		case .series: return (12, 2, 24, .center, nil)
		case .author: return (13, 12, 2, .center, nil)
		case .copyright: return (8, 0, 4, .left, nil)
		}
	}
}

extension BodyParagraph {
	/// The title-page style the paragraph is in, including a heading set in Title.
	var titlePageStyle: PagesTitlePageRole? {
		titlePageRole ?? (paragraphStyle == PagesStyleID.title ? .title : nil)
	}

	/// The paragraph's font size in its own style, or `nil` for the body size.
	var styleFontSize: Float? { titlePageStyle?.appearance.fontSize ?? PagesWriter.fontSize(ofStyle: paragraphStyle) }
}

/// Adds the title-page styles to a document that uses any of them. A style is a named
/// object of the stylesheet, listed everywhere Pages lists its own: in the stylesheet and
/// its identifier map, in the theme's Paragraph Styles menu, and in the package metadata.
struct PagesTitlePageStyles {
	/// First identifier of the added styles: above the template's and the table objects',
	/// below ``PagesStyleID/synthesizedBase``.
	static let baseID: UInt64 = 5_999_000

	private static let themeID: UInt64 = 1731480
	private static let added = PagesTitlePageRole.allCases.filter { $0 != .title }
	private static let addedIDs = added.map(\.styleID)

	/// The highest identifier added, for the package's id high-water mark.
	static var maxIdentifier: UInt64 { addedIDs.max() ?? baseID }

	/// The colour (`RRGGBB`) the caller gave each role.
	private let colors: [PagesTitlePageRole: String]
	private let weights: [PagesTitlePageRole: MarkdownBlockStyles.FontWeight]

	/// `nil` when no paragraph is in a title-page style. A style has one colour and weight:
	/// those its first paragraph resolves to.
	init?(paragraphs: [BodyParagraph]) {
		var colors = [PagesTitlePageRole: String]()
		var weights = [PagesTitlePageRole: MarkdownBlockStyles.FontWeight]()
		var seen = Set<PagesTitlePageRole>()
		for paragraph in paragraphs {
			guard let role = paragraph.titlePageStyle, seen.insert(role).inserted else { continue }
			colors[role] = paragraph.textColor
			weights[role] = paragraph.fontWeight
		}
		guard !seen.isEmpty else { return nil }
		self.colors = colors
		self.weights = weights
	}

	/// Configures Title and adds the other styles, as copies of Body, to
	/// `DocumentStylesheet.iwa`.
	func addingStyles(to stylesheet: Data) throws -> Data {
		var data = try IWAArchive.replacingPayload(in: stylesheet, objectID: PagesStyleID.title) { styled($0, as: .title) }
		guard let body = try IWAArchive.objects(from: data).first(where: { $0.identifier == PagesStyleID.body }) else {
			throw PagesWriteError.malformedTemplate("Index/DocumentStylesheet.iwa")
		}
		let objects = Self.added.map { role in
			let copy = PagesBodySerializer.settingStyleIdentity(in: body.payload, name: role.rawValue.capitalized, identifier: role.styleIdentifier)
			return IWAObject(identifier: role.styleID, type: body.type, payload: styled(copy, as: role))
		}
		// Body refers to the "None" list style, and so do its copies.
		let references = Dictionary(uniqueKeysWithValues: Self.addedIDs.map { ($0, [PagesStyleID.listNone]) })
		data = try IWAArchive.appending(objects, to: data, references: references)
		return try IWAArchive.replacingPayload(in: data, objectID: PagesStyleID.stylesheet, addingReferences: Self.addedIDs) { payload in
			// TSS.StylesheetArchive: styles (#1) and identifier_to_style_map (#2).
			let styles = Self.addedIDs.map(Self.reference)
			let identifiers = Self.added.map { role -> [UInt8] in
				var entry = ProtobufWriter()
				entry.stringField(1, role.styleIdentifier)
				entry.messageField(2, Self.reference(role.styleID))
				return entry.bytes
			}
			return Self.appending([1: styles, 2: identifiers], to: payload)
		}
	}

	/// Lists the added styles in the theme's paragraph style presets (`Document.iwa`).
	func addingPresets(to document: Data) throws -> Data {
		try IWAArchive.replacingPayload(in: document, objectID: Self.themeID, addingReferences: Self.addedIDs) { payload in
			// The theme's super (#1) → TSWP.ThemePresetsArchive (#110) → paragraph_style_presets (#7).
			Self.editing(1, in: payload) { theme in
				Self.editing(110, in: theme) { Self.appending([7: Self.addedIDs.map(Self.reference)], to: $0) }
			}
		}
	}

	/// Registers the added styles in the `PackageMetadata` payload: their UUIDs in the
	/// stylesheet component, and the document component's references to them.
	func addingMetadata(to payload: [UInt8]) -> [UInt8] {
		var writer = ProtobufWriter()
		for field in ProtobufMessage(payload).fields {
			guard field.number == 3, case .lengthDelimited(let component) = field.value else { writer.append(field); continue }
			switch ProtobufMessage(component).bytes(2).map({ String(decoding: $0, as: UTF8.self) }) {
			case "DocumentStylesheet":
				let entries = Self.addedIDs.map { id -> [UInt8] in
					var uuid = ProtobufWriter()
					uuid.varintField(1, .random(in: 1 ... .max))
					uuid.varintField(2, .random(in: 1 ... .max))
					var entry = ProtobufWriter()
					entry.varintField(1, id)
					entry.messageField(2, uuid.bytes)
					return entry.bytes
				}
				writer.bytesField(3, Self.appending([11: entries], to: component))
			case "Document":
				let references = Self.addedIDs.map { id -> [UInt8] in
					var reference = ProtobufWriter()
					reference.varintField(1, PagesStyleID.stylesheet)
					reference.varintField(2, id)
					return reference.bytes
				}
				writer.bytesField(3, Self.appending([6: references], to: component))
			default:
				writer.append(field)
			}
		}
		return writer.bytes
	}

	private func styled(_ payload: [UInt8], as role: PagesTitlePageRole) -> [UInt8] {
		let look = role.appearance
		var style = PagesBodySerializer.settingFontSize(in: payload, points: look.fontSize)
		style = PagesBodySerializer.settingSpacing(in: style, spaceBefore: look.spaceBefore, spaceAfter: look.spaceAfter)
		style = PagesBodySerializer.settingAlignment(in: style, look.alignment.pagesValue)
		if let color = colors[role] ?? look.color {
			let rgb = MarkdownAlertPalette.components(color)
			style = PagesBodySerializer.settingTextColor(in: style, red: rgb.r, green: rgb.g, blue: rgb.b)
		}
		if let weight = weights[role] {
			style = PagesBodySerializer.settingBold(in: style, bold: weight == .bold)
		}
		return style
	}

	// MARK: Wire helpers

	private static func reference(_ id: UInt64) -> [UInt8] {
		var writer = ProtobufWriter()
		writer.varintField(1, id)
		return writer.bytes
	}

	/// Adds values to repeated fields, each after the field's last present value.
	private static func appending(_ additions: [Int: [[UInt8]]], to payload: [UInt8]) -> [UInt8] {
		let fields = ProtobufMessage(payload).fields
		var writer = ProtobufWriter()
		var remaining = additions
		for (index, field) in fields.enumerated() {
			writer.append(field)
			guard let values = remaining[field.number], !fields[(index + 1)...].contains(where: { $0.number == field.number }) else { continue }
			for value in values { writer.bytesField(field.number, value) }
			remaining[field.number] = nil
		}
		for (number, values) in remaining.sorted(by: { $0.key < $1.key }) {
			for value in values { writer.bytesField(number, value) }
		}
		return writer.bytes
	}

	/// Rewrites the sub-message in field `number`.
	private static func editing(_ number: Int, in payload: [UInt8], _ transform: ([UInt8]) -> [UInt8]) -> [UInt8] {
		var writer = ProtobufWriter()
		for field in ProtobufMessage(payload).fields {
			if field.number == number, case .lengthDelimited(let bytes) = field.value {
				writer.bytesField(number, transform(bytes))
			} else {
				writer.append(field)
			}
		}
		return writer.bytes
	}
}
