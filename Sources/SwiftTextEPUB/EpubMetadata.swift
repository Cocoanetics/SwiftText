//  EpubMetadata.swift
//  SwiftTextEPUB
//
//  The Dublin Core / EPUB package metadata that drives the OPF and nav
//  documents: title, author(s), language, a unique identifier, the last-modified
//  timestamp, and an optional cover image. Publisher, rights, description, a
//  second ISBN identifier, series membership and accessibility metadata are
//  optional and omitted from the package when unset.

import Foundation

/// Metadata for an EPUB publication.
///
/// Mirrors the Dublin Core / EPUB `<metadata>` a single-author book needs.
/// `identifier` and `modified` default to a fresh random UUID and the current
/// time; pass explicit values for a reproducible build (e.g. in tests, or so a
/// reading system treats a rebuilt file as an update of the same book).
///
/// Publisher, rights, description, ISBN, series and accessibility start empty.
/// Set them on the value; a blank field is left out of the package.
public struct EpubMetadata: Sendable {
	/// Accessibility metadata written as `schema:` / `dcterms:` / `a11y:` properties.
	///
	/// Empty by default: a book claims only what the caller states. The values are
	/// the schema.org accessibility vocabulary (`textual`, `tableOfContents`,
	/// `none`, …). `conformsTo` is `dcterms:conformsTo`; when `certifiedBy` is also
	/// set it refines that claim and the package declares the `a11y:` prefix.
	public struct Accessibility: Sendable, Equatable {
		public var accessModes: [String]
		public var accessModesSufficient: [String]
		public var features: [String]
		public var hazards: [String]
		public var summary: String?
		/// The conformance statement, for example `EPUB Accessibility 1.1 - WCAG 2.1 Level AA`.
		public var conformsTo: String?
		/// Who certifies `conformsTo`. Written as `a11y:certifiedBy` refining that claim.
		public var certifiedBy: String?

		public init(
			accessModes: [String] = [],
			accessModesSufficient: [String] = [],
			features: [String] = [],
			hazards: [String] = [],
			summary: String? = nil,
			conformsTo: String? = nil,
			certifiedBy: String? = nil
		) {
			self.accessModes = accessModes
			self.accessModesSufficient = accessModesSufficient
			self.features = features
			self.hazards = hazards
			self.summary = summary
			self.conformsTo = conformsTo
			self.certifiedBy = certifiedBy
		}

		/// `a11y:` is not a reserved EPUB prefix, so the package declares it only
		/// when a property from that vocabulary is written.
		var declaresA11yPrefix: Bool {
			certifiedBy?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
		}
	}

	/// The book title (`dc:title`).
	public var title: String
	/// An optional subtitle, shown on the title page and written as a second
	/// `dc:title` refined with `title-type` `subtitle`.
	public var subtitle: String?
	/// The author(s), in reading order (`dc:creator`, role `aut`).
	public var authors: [String]
	/// BCP-47 language tag (`dc:language`), e.g. `"en"`.
	public var language: String
	/// The publication's unique identifier (`dc:identifier`). A `urn:uuid:…`
	/// string by default; any stable, globally unique URN/URI is valid.
	public var identifier: String
	/// ONIX codelist 5 code refining `identifier` (`identifier-type`), such as
	/// `01` for a caller-supplied proprietary id. Omitted when `nil`.
	public var identifierType: String?
	/// A second identifier, the ISBN-13 (`dc:identifier` refined with
	/// `identifier-type` `15`). Digits and hyphens, as in `978-3-16-148410-0`.
	public var isbn: String?
	/// The publisher (`dc:publisher`).
	public var publisher: String?
	/// The rights statement (`dc:rights`).
	public var rights: String?
	/// The publication description (`dc:description`).
	public var description: String?
	/// Series name. Written as `belongs-to-collection` with `collection-type`
	/// `series`, and shown on the title page between the subtitle and the author.
	public var series: String?
	/// Position within `series` (`group-position`), such as `"1"`. Ignored when
	/// `series` is empty.
	public var seriesPosition: String?
	/// Accessibility metadata. Omitted entirely when every field is empty.
	public var accessibility: Accessibility
	/// The last-modified instant (`dcterms:modified`), serialized as UTC.
	public var modified: Date
	/// The raw bytes of the cover image, if any.
	public var coverImage: Data?
	/// The cover image's original filename, used only to pick an extension when
	/// the format can't be sniffed from the bytes. Optional.
	public var coverImageFilename: String?

	public init(
		title: String,
		subtitle: String? = nil,
		authors: [String] = [],
		language: String = "en",
		identifier: String? = nil,
		modified: Date? = nil,
		coverImage: Data? = nil,
		coverImageFilename: String? = nil
	) {
		self.title = title
		self.subtitle = subtitle
		self.authors = authors
		self.language = language.isEmpty ? "en" : language
		self.identifier = identifier ?? "urn:uuid:\(UUID().uuidString.lowercased())"
		self.identifierType = nil
		self.isbn = nil
		self.publisher = nil
		self.rights = nil
		self.description = nil
		self.series = nil
		self.seriesPosition = nil
		self.accessibility = Accessibility()
		self.modified = modified ?? Date()
		self.coverImage = coverImage
		self.coverImageFilename = coverImageFilename
	}

	/// `dcterms:modified` requires a UTC timestamp with no fractional seconds
	/// (`CCYY-MM-DDThh:mm:ssZ`), per the EPUB spec.
	var modifiedUTCString: String {
		let formatter = ISO8601DateFormatter()
		formatter.timeZone = TimeZone(identifier: "UTC")
		formatter.formatOptions = [.withInternetDateTime]
		return formatter.string(from: modified)
	}
}
