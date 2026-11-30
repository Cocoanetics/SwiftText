//  Font.swift
//  SwiftTextRender
//
//  Font metrics and selection. Two kinds of font are supported behind one
//  `Font` value:
//   • base-14 (`StandardFont`): Helvetica/Courier with standard Adobe metrics,
//     reproduced by every viewer with no embedding.
//   • embedded (`EmbeddedFont`): any TrueType/OpenType font read by
//     SwiftTextOpenType, embedded into the PDF as a CIDFontType2 — this is what
//     makes the engine truly universal (arbitrary fonts and scripts).
//
//  With no fonts registered, FontBook returns base-14 faces (the default).

import Foundation
import SwiftTextCSS
import SwiftTextOpenType

/// A font selected for a run of text.
public enum Font {
	case standard(StandardFont)
	case embedded(EmbeddedFont)

	/// The advance width of `string` at `size`, in points/pixels.
	public func width(of string: String, size: Double) -> Double {
		switch self {
		case .standard(let font): return font.width(of: string, size: size)
		case .embedded(let font): return font.width(of: string, size: size)
		}
	}

	/// Ascent scaled to `size`.
	public func ascent(size: Double) -> Double {
		switch self {
		case .standard(let font): return font.ascent(size: size)
		case .embedded(let font): return font.ascent(size: size)
		}
	}

	/// Descent magnitude scaled to `size`.
	public func descent(size: Double) -> Double {
		switch self {
		case .standard(let font): return font.descent(size: size)
		case .embedded(let font): return font.descent(size: size)
		}
	}

	/// A stable identity used to deduplicate PDF font resources.
	var key: String {
		switch self {
		case .standard(let font): return "std:" + font.baseFontName
		case .embedded(let font): return "emb:" + font.postScriptName
		}
	}

	/// Whether this font can render `scalar` (drives font fallback selection).
	func covers(_ scalar: Unicode.Scalar) -> Bool {
		switch self {
		case .standard(let font): return font.covers(scalar)
		case .embedded(let font): return font.hasGlyph(for: scalar)
		}
	}
}

/// A base-14 font (no embedding) with standard Adobe metrics in 1000-unit em.
public struct StandardFont: Equatable {
	public let baseFontName: String
	public let unitsPerEm: Double
	public let ascentUnits: Double
	public let descentUnits: Double

	private let widths: [Int: Double]
	private let defaultWidth: Double

	func advance(_ scalar: Unicode.Scalar) -> Double {
		widths[Int(scalar.value)] ?? defaultWidth
	}

	public func width(of string: String, size: Double) -> Double {
		var total = 0.0
		for scalar in string.unicodeScalars { total += advance(scalar) }
		return total * size / unitsPerEm
	}

	public func ascent(size: Double) -> Double { ascentUnits * size / unitsPerEm }
	public func descent(size: Double) -> Double { -descentUnits * size / unitsPerEm }

	/// Base-14 fonts use WinAnsiEncoding (CP1252); treat its printable repertoire
	/// as covered (ASCII, Latin-1, smart quotes, dashes, bullet…) — all but the
	/// Euro sign in the proportional faces. The classic base-14 metrics predate
	/// the Euro, so every viewer draws its own: 556 units wide for Helvetica in
	/// Acrobat, pdf.js or Ghostscript, but 744 in the Helvetica and Times macOS
	/// substitutes, where it runs into the digit after it. No single advance
	/// suits both, so `€` is drawn from a real face when one is installed.
	func covers(_ scalar: Unicode.Scalar) -> Bool {
		if scalar == "€", !baseFontName.hasPrefix("Courier") { return false }
		guard let byte = String(scalar).data(using: .windowsCP1252)?.first else { return false }
		return (0x20...0x7E).contains(byte) || byte >= 0x80
	}
}

/// A TrueType/OpenType font embedded into the PDF.
public struct EmbeddedFont {
	let otf: OpenTypeFont
	/// The PDF BaseFont / PostScript name (no spaces).
	public let postScriptName: String

	public init(otf: OpenTypeFont, postScriptName: String) {
		self.otf = otf
		self.postScriptName = postScriptName
	}

	/// Whether this is a bold face, as the font file declares it.
	var isBold: Bool { FontBook.faceStyle(of: otf).bold }

	var unitsPerEm: Double { Double(otf.unitsPerEm) }
	var ascentUnits: Int { otf.ascent }
	var descentUnits: Int { otf.descent }
	var boundingBox: (xMin: Int, yMin: Int, xMax: Int, yMax: Int) { otf.boundingBox }
	var data: Data { otf.data }
	/// Whether the outlines are CFF (decides the PDF embedding form).
	var hasCFFOutlines: Bool { otf.hasCFFOutlines }

	public func width(of string: String, size: Double) -> Double { otf.width(of: string, size: size) }
	public func ascent(size: Double) -> Double { Double(otf.ascent) * size / unitsPerEm }
	public func descent(size: Double) -> Double { -Double(otf.descent) * size / unitsPerEm }
	public func glyphID(for scalar: Unicode.Scalar) -> Int { otf.glyphID(for: scalar) ?? 0 }
	public func advanceWidth(glyph: Int) -> Int { otf.advanceWidth(glyph: glyph) }
	/// Whether the font's cmap maps `scalar` to a real glyph (used by the Arabic
	/// shaper to skip presentation forms the font doesn't carry).
	public func hasGlyph(for scalar: Unicode.Scalar) -> Bool { otf.glyphID(for: scalar) != nil }
}

/// Selects fonts for computed styles. Registered fonts (by family name) embed;
/// everything else falls back to base-14.
public final class FontBook {
	private var registered: [String: [(bold: Bool, italic: Bool, font: EmbeddedFont)]] = [:]
	/// Registered fonts in registration order (fallback search order).
	private var registrationOrder: [EmbeddedFont] = []
	/// Loaded system fallback faces, by file path (nil = tried and unusable).
	private var systemFallbackCache: [String: EmbeddedFont?] = [:]
	/// Whether to fall back to bundled system fonts for glyphs no registered or
	/// base-14 font can render. Disable for hermetic/deterministic rendering.
	public var systemFallbackEnabled = true
	/// Whether the generic families (sans-serif, serif, monospace) are drawn with
	/// an embedded system face — Arial/Liberation/DejaVu in the text's weight and
	/// slant — instead of the unembedded base-14 fonts. Print preflight rejects
	/// unembedded fonts, so the CLI turns this on. A family with no installed face
	/// still falls back to base-14.
	public var embedsStandardFaces = false
	/// A font that replaces every generic family but monospace (a single file has
	/// no bold or italic, so those render in its one face).
	public var overrideFont: EmbeddedFont? {
		didSet { overrideFaces = [] }
	}
	private var standardFaceCache: [String: EmbeddedFont?] = [:]
	/// Every face of a font collection given to ``setOverrideFont(data:fontIndex:)``,
	/// so bold and italic text uses the matching face.
	private var overrideFaces: [(bold: Bool, italic: Bool, font: EmbeddedFont)] = []
	/// Installed families resolved through the system, by lower-cased name.
	private var installedFamilyCache: [String: [(bold: Bool, italic: Bool, font: EmbeddedFont)]] = [:]

	public init() {}

	/// Load a TrueType/OpenType file as an ``overrideFont``. A collection
	/// (`.ttc`/`.otc`) loaded without an explicit `fontIndex` contributes every
	/// face, so bold and italic text is set in the matching one; a single font
	/// has no bold or italic and renders everything in its one face.
	@discardableResult
	public func setOverrideFont(data: Data, fontIndex: Int? = nil) throws -> EmbeddedFont {
		if fontIndex == nil, OpenTypeFont.faceCount(in: data) > 1 {
			let faces = try Self.collectionFaces(data: data, namePrefix: "CustomFont")
			if let regular = Self.pickFace(faces, bold: false, italic: false) {
				overrideFont = regular
				overrideFaces = faces
				return regular
			}
		}
		let font = EmbeddedFont(otf: try OpenTypeFont(data: data, fontIndex: fontIndex ?? 0), postScriptName: "CustomFont")
		overrideFont = font
		return font
	}

	/// Register every face of a font collection under `family`, with weight and
	/// style read from each font. `bold` and `italic` narrow which faces apply
	/// (an `@font-face` that declares `font-weight` or `font-style`); `nil`
	/// accepts any. Returns the faces registered, empty when none matched.
	@discardableResult
	public func registerCollection(data: Data, family: String, bold: Bool? = nil, italic: Bool? = nil) throws -> [EmbeddedFont] {
		let faces = try Self.collectionFaces(data: data, namePrefix: Self.postScriptName(from: family))
			.filter { (bold == nil || $0.bold == bold) && (italic == nil || $0.italic == italic) }
		for face in faces {
			registered[family.lowercased(), default: []].removeAll { $0.bold == face.bold && $0.italic == face.italic }
			registered[family.lowercased(), default: []].append(face)
			registrationOrder.append(face.font)
		}
		return faces.map(\.font)
	}

	/// The faces of a font file or collection, one per bold/italic combination
	/// (the weight nearest regular or bold wins where a family has several).
	/// With `family`, faces of other families in the file are left out (unless
	/// none matches by name, e.g. a localized family name).
	static func collectionFaces(data: Data, namePrefix: String, family: String? = nil) throws -> [(bold: Bool, italic: Bool, font: EmbeddedFont)] {
		var fonts: [OpenTypeFont] = []
		for index in 0 ..< max(OpenTypeFont.faceCount(in: data), 1) {
			fonts.append(try OpenTypeFont(data: data, fontIndex: index))
		}
		if let family {
			let named = fonts.filter { $0.familyName?.lowercased() == family.lowercased() }
			if !named.isEmpty { fonts = named }
		}
		var best: [Int: (weight: Int, face: (bold: Bool, italic: Bool, font: EmbeddedFont))] = [:]
		var names = Set<String>()
		for (index, otf) in fonts.enumerated() {
			let (bold, italic) = faceStyle(of: otf)
			// The font's own PostScript name keeps its hyphen (`IowanOldStyle-Bold`).
			var name = String(String.UnicodeScalarView((otf.postScriptName ?? "").unicodeScalars.filter {
				CharacterSet.alphanumerics.contains($0) || $0 == "-"
			}))
			if name.isEmpty { name = namePrefix + (bold ? "Bold" : "") + (italic ? "Italic" : "") }
			if !names.insert(name).inserted { name += "\(index)"; names.insert(name) }
			let distance = abs(otf.weightClass - (bold ? 700 : 400))
			let slot = (bold ? 1 : 0) + (italic ? 2 : 0)
			if let existing = best[slot], existing.weight <= distance { continue }
			best[slot] = (distance, (bold, italic, EmbeddedFont(otf: otf, postScriptName: name)))
		}
		return best.keys.sorted().compactMap { best[$0]?.face }
	}

	/// Bold and italic as the font declares them: `OS/2` `usWeightClass` and
	/// `fsSelection` (via ``OpenTypeFont``), else the `name` table's subfamily.
	static func faceStyle(of otf: OpenTypeFont) -> (bold: Bool, italic: Bool) {
		let subfamily = otf.subfamilyName?.lowercased() ?? ""
		let bold = otf.weightClass >= 600 || otf.isBold
			|| (otf.weightClass == 400 && otf.fsSelection == 0 && subfamily.contains("bold"))
		let italic = otf.isItalic || subfamily.contains("italic") || subfamily.contains("oblique")
		return (bold, italic)
	}

	/// The face closest to the requested weight and slant.
	private static func pickFace(_ faces: [(bold: Bool, italic: Bool, font: EmbeddedFont)], bold: Bool, italic: Bool) -> EmbeddedFont? {
		let face = faces.first { $0.bold == bold && $0.italic == italic }
			?? faces.first { $0.italic == italic } ?? faces.first { $0.bold == bold }
			?? faces.first { !$0.bold && !$0.italic } ?? faces.first
		return face?.font
	}

	/// Register a TrueType/OpenType font to be used (and embedded) whenever a
	/// style's `font-family` names `family` (case-insensitive).
	@discardableResult
	public func register(data: Data, family: String, fontIndex: Int = 0,
	                     bold: Bool = false, italic: Bool = false) throws -> EmbeddedFont {
		let otf = try OpenTypeFont(data: data, fontIndex: fontIndex)
		let variant = (bold ? "Bold" : "") + (italic ? "Italic" : "")
		let font = EmbeddedFont(otf: otf, postScriptName: Self.postScriptName(from: family) + variant)
		registered[family.lowercased(), default: []].removeAll { $0.bold == bold && $0.italic == italic }
		registered[family.lowercased(), default: []].append((bold, italic, font))
		registrationOrder.append(font)
		return font
	}

	public func font(for style: ComputedStyle) -> Font {
		let bold = style.fontWeight > 500
		let italic = style.fontStyle != .normal
		for family in style.fontFamily {
			if let faces = registered[family.lowercased()], let face = Self.pickFace(faces, bold: bold, italic: italic) {
				return .embedded(face)
			}
		}
		if systemFallbackEnabled, overrideFont == nil {
			for family in style.fontFamily {
				if let faces = installedFaces(family: family), let face = Self.pickFace(faces, bold: bold, italic: italic) {
					return .embedded(face)
				}
			}
		}
		let generic = Self.genericFamily(style.fontFamily)
		if let overrideFont, generic != .monospace {
			return .embedded(Self.pickFace(overrideFaces, bold: bold, italic: italic) ?? overrideFont)
		}
		if embedsStandardFaces, let face = standardFace(generic, bold: bold, italic: italic) {
			return .embedded(face)
		}
		switch generic {
		case .monospace: return .standard(.courier(bold: bold, italic: italic))
		case .serif: return .standard(.times(bold: bold, italic: italic))
		case .sansSerif: return .standard(.helvetica(bold: bold, italic: italic))
		}
	}

	/// The faces of an installed font family, resolved through the system and
	/// cached. Only on platforms with a system font service (CoreText); generic
	/// keywords are never looked up. A named family such as `Menlo` or `Georgia`
	/// is, and only falls back to its generic class's stand-in when not installed.
	private func installedFaces(family: String) -> [(bold: Bool, italic: Bool, font: EmbeddedFont)]? {
		let key = family.lowercased()
		if let cached = installedFamilyCache[key] { return cached.isEmpty ? nil : cached }
		var faces: [(bold: Bool, italic: Bool, font: EmbeddedFont)] = []
		if !Self.isGenericName(key) {
			faces = Self.systemFaces(family: family, prefix: Self.postScriptName(from: family))
		}
		installedFamilyCache[key] = faces
		return faces.isEmpty ? nil : faces
	}

	private static func isGenericName(_ name: String) -> Bool {
		switch name {
		case "serif", "sans-serif", "monospace", "cursive", "fantasy", "system-ui", "ui-serif", "ui-sans-serif",
		     "ui-monospace", "ui-rounded", "-apple-system", "blinkmacsystemfont", "emoji", "math", "fangsong":
			return true
		default:
			return false
		}
	}

	/// The installed face standing in for a generic family, loaded once.
	private func standardFace(_ generic: GenericFamily, bold: Bool, italic: Bool) -> EmbeddedFont? {
		let key = "\(generic)-\(bold)-\(italic)"
		if let cached = standardFaceCache[key] { return cached }
		var face: EmbeddedFont?
		// A minimal install may lack the exact slant or weight (DejaVu ships no
		// Oblique in its core package): the nearest installed face still embeds.
		let variants = [(bold, italic), (bold, false), (false, italic), (false, false)]
		search: for variant in variants {
			for path in Self.standardFaceCandidates(generic, bold: variant.0, italic: variant.1) {
				if let loaded = loadFace(path: path, name: Self.postScriptName(from: "Embedded" + ((path as NSString).lastPathComponent as String))) {
					face = loaded
					break search
				}
			}
		}
		standardFaceCache[key] = .some(face)
		return face
	}

	private func loadFace(path: String, name: String) -> EmbeddedFont? {
		guard FileManager.default.fileExists(atPath: path),
		      let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
		      let otf = try? OpenTypeFont(data: data, fontIndex: 0) else { return nil }
		return EmbeddedFont(otf: otf, postScriptName: name)
	}

	/// System files for a generic family's face, metric-compatible first.
	private static func standardFaceCandidates(_ generic: GenericFamily, bold: Bool, italic: Bool) -> [String] {
		let macStyle = bold ? (italic ? " Bold Italic" : " Bold") : (italic ? " Italic" : "")
		let liberationStyle = bold ? (italic ? "BoldItalic" : "Bold") : (italic ? "Italic" : "Regular")
		let windowsStyle = bold ? (italic ? "bi" : "bd") : (italic ? "i" : "")
		let dejaVuStyle = bold ? (italic ? "-BoldOblique" : "-Bold") : (italic ? "-Oblique" : "")
		let dejaVuSerifStyle = bold ? (italic ? "-BoldItalic" : "-Bold") : (italic ? "-Italic" : "")
		let mac: String, liberationName: String, liberationDirectory: String, windows: String, dejaVu: String
		switch generic {
		case .sansSerif:
			(mac, liberationName, liberationDirectory, windows) = ("Arial", "LiberationSans", "liberation-sans", "arial")
			dejaVu = "DejaVuSans" + dejaVuStyle
		case .serif:
			(mac, liberationName, liberationDirectory, windows) = ("Times New Roman", "LiberationSerif", "liberation-serif", "times")
			dejaVu = "DejaVuSerif" + dejaVuSerifStyle
		case .monospace:
			(mac, liberationName, liberationDirectory, windows) = ("Courier New", "LiberationMono", "liberation-mono", "cour")
			dejaVu = "DejaVuSansMono" + dejaVuStyle
		}
		return [
			"/System/Library/Fonts/Supplemental/\(mac)\(macStyle).ttf",
			"/Library/Fonts/\(mac)\(macStyle).ttf",
			"/usr/share/fonts/truetype/liberation/\(liberationName)-\(liberationStyle).ttf",
			"/usr/share/fonts/truetype/liberation2/\(liberationName)-\(liberationStyle).ttf",
			"/usr/share/fonts/\(liberationDirectory)/\(liberationName)-\(liberationStyle).ttf",
			"/usr/share/fonts/liberation/\(liberationName)-\(liberationStyle).ttf",
			"/usr/share/fonts/truetype/dejavu/\(dejaVu).ttf",
			"/usr/share/fonts/dejavu/\(dejaVu).ttf",
			"/usr/share/fonts/TTF/\(dejaVu).ttf",
			"C:\\Windows\\Fonts\\\(windows)\(windowsStyle).ttf"
		]
	}

	// MARK: - Font fallback

	/// Split `text` into maximal runs that share one font, picking a fallback
	/// face per character when the primary font lacks the glyph. Each run is a
	/// `(text, font)` pair in logical order.
	public func resolveRuns(_ text: String, style: ComputedStyle) -> [(text: String, font: Font)] {
		let primary = font(for: style)
		var runs: [(text: String, font: Font)] = []
		var currentText = String.UnicodeScalarView()
		var currentFont: Font?
		for scalar in text.unicodeScalars {
			// WORD JOINER affects line breaking but has no glyph or advance.
			if scalar == "\u{2060}" { continue }
			let resolved = coveringFont(for: scalar, primary: primary, style: style)
			if let current = currentFont, current.key == resolved.key {
				currentText.append(scalar)
			} else {
				if let current = currentFont, !currentText.isEmpty {
					runs.append((String(currentText), current))
				}
				currentText = String.UnicodeScalarView([scalar])
				currentFont = resolved
			}
		}
		if let current = currentFont, !currentText.isEmpty {
			runs.append((String(currentText), current))
		}
		return runs
	}

	/// The best font to render `scalar`: the primary, else another registered
	/// face, else base-14 (for CP1252 text), else a system fallback, else the
	/// primary (drawing `.notdef`, which is unavoidable if nothing covers it).
	public func coveringFont(for scalar: Unicode.Scalar, primary: Font, style: ComputedStyle) -> Font {
		if primary.covers(scalar) { return primary }
		for embedded in registrationOrder where embedded.postScriptName != primaryName(primary) {
			if embedded.hasGlyph(for: scalar) { return .embedded(embedded) }
		}
		let bold = style.fontWeight > 500
		let italic = style.fontStyle != .normal
		let base14 = StandardFont.helvetica(bold: bold, italic: italic)
		// With embedding on, never reintroduce an unembedded base-14 face.
		if !embedsStandardFaces, base14.covers(scalar) { return .standard(base14) }
		if systemFallbackEnabled, let system = systemFallback(for: scalar, style: style) { return .embedded(system) }
		return primary
	}

	private func primaryName(_ font: Font) -> String? {
		if case .embedded(let embedded) = font { return embedded.postScriptName }
		return nil
	}

	/// Lazily load and cache the first bundled system font that renders `scalar`.
	private func systemFallback(for scalar: Unicode.Scalar, style: ComputedStyle) -> EmbeddedFont? {
		for path in Self.systemCandidates(for: scalar, style: style) {
			if let cached = systemFallbackCache[path] {
				if let face = cached, face.hasGlyph(for: scalar) { return face }
				continue
			}
			let name = Self.postScriptName(from: "Fallback" + ((path as NSString).lastPathComponent as String))
			guard let face = loadFace(path: path, name: name) else {
				systemFallbackCache[path] = .some(nil)
				continue
			}
			systemFallbackCache[path] = .some(face)
			if face.hasGlyph(for: scalar) { return face }
		}
		return nil
	}

	/// Candidate system font files for the script of `scalar` (best-effort;
	/// missing paths are skipped). macOS and common Linux locations.
	private static func systemCandidates(for scalar: Unicode.Scalar, style: ComputedStyle) -> [String] {
		switch scalar.value {
		case 0x20AC:
			// The Euro stands in for a base-14 glyph, so it comes from a face with
			// the base-14 metrics — Arial or Liberation for Helvetica, Times New
			// Roman or Liberation for Times — in the text's weight and slant.
			let bold = style.fontWeight > 500
			let italic = style.fontStyle != .normal
			let macStyle = bold ? (italic ? " Bold Italic" : " Bold") : (italic ? " Italic" : "")
			let liberationStyle = bold ? (italic ? "BoldItalic" : "Bold") : (italic ? "Italic" : "Regular")
			let family = genericFamily(style.fontFamily) == .serif
				? (mac: "Times New Roman", liberation: "LiberationSerif")
				: (mac: "Arial", liberation: "LiberationSans")
			return [
				"/System/Library/Fonts/Supplemental/\(family.mac)\(macStyle).ttf",
				"/Library/Fonts/\(family.mac)\(macStyle).ttf",
				"/usr/share/fonts/truetype/liberation/\(family.liberation)-\(liberationStyle).ttf",
				"/usr/share/fonts/truetype/liberation2/\(family.liberation)-\(liberationStyle).ttf",
				"/usr/share/fonts/liberation-sans/\(family.liberation)-\(liberationStyle).ttf",
				"/usr/share/fonts/liberation-serif/\(family.liberation)-\(liberationStyle).ttf"
			]
		case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF:
			return [ // Arabic
				"/System/Library/Fonts/Supplemental/GeezaPro.ttc",
				"/System/Library/Fonts/Supplemental/Damascus.ttc",
				"/System/Library/Fonts/Supplemental/AlBayan.ttc",
				"/usr/share/fonts/truetype/noto/NotoSansArabic-Regular.ttf",
				"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
			]
		case 0x0590...0x05FF, 0xFB1D...0xFB4F:
			return [ // Hebrew
				"/System/Library/Fonts/Supplemental/Arial Hebrew.ttc",
				"/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
				"/usr/share/fonts/truetype/noto/NotoSansHebrew-Regular.ttf",
				"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
			]
		case 0x3040...0x30FF, 0x3400...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF:
			return [ // CJK / Kana / Hangul
				"/System/Library/Fonts/PingFang.ttc",
				"/System/Library/Fonts/Hiragino Sans GB.ttc",
				"/System/Library/Fonts/Supplemental/Songti.ttc",
				"/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
			]
		default:
			return [ // Broad Unicode coverage as a last resort
				"/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
				"/Library/Fonts/Arial Unicode.ttf",
				"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
			]
		}
	}

	private enum GenericFamily { case serif, sansSerif, monospace }

	private static func genericFamily(_ families: [String]) -> GenericFamily {
		for family in families {
			switch family.lowercased() {
			case "monospace", "courier", "courier new", "menlo", "monaco", "consolas":
				return .monospace
			case "serif", "times", "times new roman", "georgia":
				return .serif
			case "sans-serif", "helvetica", "arial", "verdana", "system-ui":
				return .sansSerif
			default:
				continue
			}
		}
		return .sansSerif
	}

	private static func postScriptName(from family: String) -> String {
		let cleaned = family.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
		let name = String(String.UnicodeScalarView(cleaned))
		return name.isEmpty ? "EmbeddedFont" : name
	}
}

extension StandardFont {
	static func helvetica(bold: Bool, italic: Bool) -> StandardFont {
		let name: String
		switch (bold, italic) {
		case (true, true): name = "Helvetica-BoldOblique"
		case (true, false): name = "Helvetica-Bold"
		case (false, true): name = "Helvetica-Oblique"
		case (false, false): name = "Helvetica"
		}
		return StandardFont(baseFontName: name, unitsPerEm: 1000, ascentUnits: 718, descentUnits: -207,
		                    widths: bold ? helveticaBoldWidths : helveticaWidths, defaultWidth: bold ? 611 : 556)
	}

	static func times(bold: Bool, italic: Bool) -> StandardFont {
		let face: (name: String, widths: [Int: Double])
		switch (bold, italic) {
		case (true, true): face = ("Times-BoldItalic", timesBoldItalicWidths)
		case (true, false): face = ("Times-Bold", timesBoldWidths)
		case (false, true): face = ("Times-Italic", timesItalicWidths)
		case (false, false): face = ("Times-Roman", timesWidths)
		}
		return StandardFont(baseFontName: face.name, unitsPerEm: 1000, ascentUnits: 683, descentUnits: -217,
		                    widths: face.widths, defaultWidth: 500)
	}

	static func courier(bold: Bool, italic: Bool) -> StandardFont {
		let name: String
		switch (bold, italic) {
		case (true, true): name = "Courier-BoldOblique"
		case (true, false): name = "Courier-Bold"
		case (false, true): name = "Courier-Oblique"
		case (false, false): name = "Courier"
		}
		return StandardFont(baseFontName: name, unitsPerEm: 1000, ascentUnits: 629, descentUnits: -157,
		                    widths: [:], defaultWidth: 600)
	}
}

/// Adobe Helvetica advance widths for WinAnsiEncoding, in 1000-unit em space.
private let helveticaWidths = winAnsiWidths([
		" ": 278, "!": 278, "\"": 355, "#": 556, "$": 556, "%": 889, "&": 667, "'": 191,
		"(": 333, ")": 333, "*": 389, "+": 584, ",": 278, "-": 333, ".": 278, "/": 278,
		"0": 556, "1": 556, "2": 556, "3": 556, "4": 556, "5": 556, "6": 556, "7": 556,
		"8": 556, "9": 556, ":": 278, ";": 278, "<": 584, "=": 584, ">": 584, "?": 556,
		"@": 1015, "A": 667, "B": 667, "C": 722, "D": 722, "E": 667, "F": 611, "G": 778,
		"H": 722, "I": 278, "J": 500, "K": 667, "L": 556, "M": 833, "N": 722, "O": 778,
		"P": 667, "Q": 778, "R": 722, "S": 667, "T": 611, "U": 722, "V": 667, "W": 944,
		"X": 667, "Y": 667, "Z": 611, "[": 278, "\\": 278, "]": 278, "^": 469, "_": 556,
		"`": 333, "a": 556, "b": 556, "c": 500, "d": 556, "e": 556, "f": 278, "g": 556,
		"h": 556, "i": 222, "j": 222, "k": 500, "l": 222, "m": 833, "n": 556, "o": 556,
		"p": 556, "q": 556, "r": 333, "s": 500, "t": 278, "u": 556, "v": 500, "w": 722,
		"x": 500, "y": 500, "z": 500, "{": 334, "|": 260, "}": 334, "~": 584
], extended: [
	"€": 556, "‚": 222, "ƒ": 556, "„": 333, "…": 1000, "†": 556, "‡": 556, "ˆ": 333,
	"‰": 1000, "Š": 667, "‹": 333, "Œ": 1000, "Ž": 611, "‘": 222, "’": 222, "“": 333,
	"”": 333, "•": 350, "–": 556, "—": 1000, "˜": 333, "™": 1000, "š": 500, "›": 333,
	"œ": 944, "ž": 500, "Ÿ": 667, "\u{00A0}": 278, "¡": 333, "¢": 556, "£": 556, "¤": 556,
	"¥": 556, "¦": 260, "§": 556, "¨": 333, "©": 737, "ª": 370, "«": 556, "¬": 584,
	"\u{00AD}": 333, "®": 737, "¯": 333, "°": 400, "±": 584, "²": 333, "³": 333, "´": 333,
	"µ": 556, "¶": 537, "·": 278, "¸": 333, "¹": 333, "º": 365, "»": 556, "¼": 834,
	"½": 834, "¾": 834, "¿": 611, "À": 667, "Á": 667, "Â": 667, "Ã": 667, "Ä": 667,
	"Å": 667, "Æ": 1000, "Ç": 722, "È": 667, "É": 667, "Ê": 667, "Ë": 667, "Ì": 278,
	"Í": 278, "Î": 278, "Ï": 278, "Ð": 722, "Ñ": 722, "Ò": 778, "Ó": 778, "Ô": 778,
	"Õ": 778, "Ö": 778, "×": 584, "Ø": 778, "Ù": 722, "Ú": 722, "Û": 722, "Ü": 722,
	"Ý": 667, "Þ": 667, "ß": 611, "à": 556, "á": 556, "â": 556, "ã": 556, "ä": 556,
	"å": 556, "æ": 889, "ç": 500, "è": 556, "é": 556, "ê": 556, "ë": 556, "ì": 278,
	"í": 278, "î": 278, "ï": 278, "ð": 556, "ñ": 556, "ò": 556, "ó": 556, "ô": 556,
	"õ": 556, "ö": 556, "÷": 584, "ø": 611, "ù": 556, "ú": 556, "û": 556, "ü": 556,
	"ý": 500, "þ": 556, "ÿ": 500
])

/// Build a width map from the ASCII and non-ASCII portions of WinAnsiEncoding.
private func winAnsiWidths(_ ascii: [Character: Double], extended: [Character: Double]) -> [Int: Double] {
	var widths: [Int: Double] = [:]
	for table in [ascii, extended] {
		for (character, width) in table {
			if let scalar = character.unicodeScalars.first {
				widths[Int(scalar.value)] = width
			}
		}
	}
	return widths
}

/// Adobe Times-Roman advance widths for WinAnsiEncoding, in 1000-unit em space.
private let timesWidths = winAnsiWidths([
	" ": 250, "!": 333, "\"": 408, "#": 500, "$": 500, "%": 833, "&": 778, "'": 180,
	"(": 333, ")": 333, "*": 500, "+": 564, ",": 250, "-": 333, ".": 250, "/": 278,
	"0": 500, "1": 500, "2": 500, "3": 500, "4": 500, "5": 500, "6": 500, "7": 500,
	"8": 500, "9": 500, ":": 278, ";": 278, "<": 564, "=": 564, ">": 564, "?": 444,
	"@": 921, "A": 722, "B": 667, "C": 667, "D": 722, "E": 611, "F": 556, "G": 722,
	"H": 722, "I": 333, "J": 389, "K": 722, "L": 611, "M": 889, "N": 722, "O": 722,
	"P": 556, "Q": 722, "R": 667, "S": 556, "T": 611, "U": 722, "V": 722, "W": 944,
	"X": 722, "Y": 722, "Z": 611, "[": 333, "\\": 278, "]": 333, "^": 469, "_": 500,
	"`": 333, "a": 444, "b": 500, "c": 444, "d": 500, "e": 444, "f": 333, "g": 500,
	"h": 500, "i": 278, "j": 278, "k": 500, "l": 278, "m": 778, "n": 500, "o": 500,
	"p": 500, "q": 500, "r": 333, "s": 389, "t": 278, "u": 500, "v": 500, "w": 722,
	"x": 500, "y": 500, "z": 444, "{": 480, "|": 200, "}": 480, "~": 541
], extended: [
	"€": 500, "‚": 333, "ƒ": 500, "„": 444, "…": 1000, "†": 500, "‡": 500, "ˆ": 333,
	"‰": 1000, "Š": 556, "‹": 333, "Œ": 889, "Ž": 611, "‘": 333, "’": 333, "“": 444,
	"”": 444, "•": 350, "–": 500, "—": 1000, "˜": 333, "™": 980, "š": 389, "›": 333,
	"œ": 722, "ž": 444, "Ÿ": 722, "\u{00A0}": 250, "¡": 333, "¢": 500, "£": 500, "¤": 500,
	"¥": 500, "¦": 200, "§": 500, "¨": 333, "©": 760, "ª": 276, "«": 500, "¬": 564,
	"\u{00AD}": 333, "®": 760, "¯": 333, "°": 400, "±": 564, "²": 300, "³": 300, "´": 333,
	"µ": 500, "¶": 453, "·": 250, "¸": 333, "¹": 300, "º": 310, "»": 500, "¼": 750,
	"½": 750, "¾": 750, "¿": 444, "À": 722, "Á": 722, "Â": 722, "Ã": 722, "Ä": 722,
	"Å": 722, "Æ": 889, "Ç": 667, "È": 611, "É": 611, "Ê": 611, "Ë": 611, "Ì": 333,
	"Í": 333, "Î": 333, "Ï": 333, "Ð": 722, "Ñ": 722, "Ò": 722, "Ó": 722, "Ô": 722,
	"Õ": 722, "Ö": 722, "×": 564, "Ø": 722, "Ù": 722, "Ú": 722, "Û": 722, "Ü": 722,
	"Ý": 722, "Þ": 556, "ß": 500, "à": 444, "á": 444, "â": 444, "ã": 444, "ä": 444,
	"å": 444, "æ": 667, "ç": 444, "è": 444, "é": 444, "ê": 444, "ë": 444, "ì": 278,
	"í": 278, "î": 278, "ï": 278, "ð": 500, "ñ": 500, "ò": 500, "ó": 500, "ô": 500,
	"õ": 500, "ö": 500, "÷": 564, "ø": 500, "ù": 500, "ú": 500, "û": 500, "ü": 500,
	"ý": 500, "þ": 500, "ÿ": 500
])

/// Adobe Times-Italic advance widths for WinAnsiEncoding, in 1000-unit em space.
private let timesItalicWidths = winAnsiWidths([
	" ": 250, "!": 333, "\"": 420, "#": 500, "$": 500, "%": 833, "&": 778, "'": 214,
	"(": 333, ")": 333, "*": 500, "+": 675, ",": 250, "-": 333, ".": 250, "/": 278,
	"0": 500, "1": 500, "2": 500, "3": 500, "4": 500, "5": 500, "6": 500, "7": 500,
	"8": 500, "9": 500, ":": 333, ";": 333, "<": 675, "=": 675, ">": 675, "?": 500,
	"@": 920, "A": 611, "B": 611, "C": 667, "D": 722, "E": 611, "F": 611, "G": 722,
	"H": 722, "I": 333, "J": 444, "K": 667, "L": 556, "M": 833, "N": 667, "O": 722,
	"P": 611, "Q": 722, "R": 611, "S": 500, "T": 556, "U": 722, "V": 611, "W": 833,
	"X": 611, "Y": 556, "Z": 556, "[": 389, "\\": 278, "]": 389, "^": 422, "_": 500,
	"`": 333, "a": 500, "b": 500, "c": 444, "d": 500, "e": 444, "f": 278, "g": 500,
	"h": 500, "i": 278, "j": 278, "k": 444, "l": 278, "m": 722, "n": 500, "o": 500,
	"p": 500, "q": 500, "r": 389, "s": 389, "t": 278, "u": 500, "v": 444, "w": 667,
	"x": 444, "y": 444, "z": 389, "{": 400, "|": 275, "}": 400, "~": 541
], extended: [
	"€": 500, "‚": 333, "ƒ": 500, "„": 556, "…": 889, "†": 500, "‡": 500, "ˆ": 333,
	"‰": 1000, "Š": 500, "‹": 333, "Œ": 944, "Ž": 556, "‘": 333, "’": 333, "“": 556,
	"”": 556, "•": 350, "–": 500, "—": 889, "˜": 333, "™": 980, "š": 389, "›": 333,
	"œ": 667, "ž": 389, "Ÿ": 556, "\u{00A0}": 250, "¡": 389, "¢": 500, "£": 500, "¤": 500,
	"¥": 500, "¦": 275, "§": 500, "¨": 333, "©": 760, "ª": 276, "«": 500, "¬": 675,
	"\u{00AD}": 333, "®": 760, "¯": 333, "°": 400, "±": 675, "²": 300, "³": 300, "´": 333,
	"µ": 500, "¶": 523, "·": 250, "¸": 333, "¹": 300, "º": 310, "»": 500, "¼": 750,
	"½": 750, "¾": 750, "¿": 500, "À": 611, "Á": 611, "Â": 611, "Ã": 611, "Ä": 611,
	"Å": 611, "Æ": 889, "Ç": 667, "È": 611, "É": 611, "Ê": 611, "Ë": 611, "Ì": 333,
	"Í": 333, "Î": 333, "Ï": 333, "Ð": 722, "Ñ": 667, "Ò": 722, "Ó": 722, "Ô": 722,
	"Õ": 722, "Ö": 722, "×": 675, "Ø": 722, "Ù": 722, "Ú": 722, "Û": 722, "Ü": 722,
	"Ý": 556, "Þ": 611, "ß": 500, "à": 500, "á": 500, "â": 500, "ã": 500, "ä": 500,
	"å": 500, "æ": 667, "ç": 444, "è": 444, "é": 444, "ê": 444, "ë": 444, "ì": 278,
	"í": 278, "î": 278, "ï": 278, "ð": 500, "ñ": 500, "ò": 500, "ó": 500, "ô": 500,
	"õ": 500, "ö": 500, "÷": 675, "ø": 500, "ù": 500, "ú": 500, "û": 500, "ü": 500,
	"ý": 444, "þ": 500, "ÿ": 444
])

/// Adobe Times-Bold advance widths for WinAnsiEncoding, in 1000-unit em space.
private let timesBoldWidths = winAnsiWidths([
	" ": 250, "!": 333, "\"": 555, "#": 500, "$": 500, "%": 1000, "&": 833, "'": 278,
	"(": 333, ")": 333, "*": 500, "+": 570, ",": 250, "-": 333, ".": 250, "/": 278,
	"0": 500, "1": 500, "2": 500, "3": 500, "4": 500, "5": 500, "6": 500, "7": 500,
	"8": 500, "9": 500, ":": 333, ";": 333, "<": 570, "=": 570, ">": 570, "?": 500,
	"@": 930, "A": 722, "B": 667, "C": 722, "D": 722, "E": 667, "F": 611, "G": 778,
	"H": 778, "I": 389, "J": 500, "K": 778, "L": 667, "M": 944, "N": 722, "O": 778,
	"P": 611, "Q": 778, "R": 722, "S": 556, "T": 667, "U": 722, "V": 722, "W": 1000,
	"X": 722, "Y": 722, "Z": 667, "[": 333, "\\": 278, "]": 333, "^": 581, "_": 500,
	"`": 333, "a": 500, "b": 556, "c": 444, "d": 556, "e": 444, "f": 333, "g": 500,
	"h": 556, "i": 278, "j": 333, "k": 556, "l": 278, "m": 833, "n": 556, "o": 500,
	"p": 556, "q": 556, "r": 444, "s": 389, "t": 333, "u": 556, "v": 500, "w": 722,
	"x": 500, "y": 500, "z": 444, "{": 394, "|": 220, "}": 394, "~": 520
], extended: [
	"€": 500, "‚": 333, "ƒ": 500, "„": 500, "…": 1000, "†": 500, "‡": 500, "ˆ": 333,
	"‰": 1000, "Š": 556, "‹": 333, "Œ": 1000, "Ž": 667, "‘": 333, "’": 333, "“": 500,
	"”": 500, "•": 350, "–": 500, "—": 1000, "˜": 333, "™": 1000, "š": 389, "›": 333,
	"œ": 722, "ž": 444, "Ÿ": 722, "\u{00A0}": 250, "¡": 333, "¢": 500, "£": 500, "¤": 500,
	"¥": 500, "¦": 220, "§": 500, "¨": 333, "©": 747, "ª": 300, "«": 500, "¬": 570,
	"\u{00AD}": 333, "®": 747, "¯": 333, "°": 400, "±": 570, "²": 300, "³": 300, "´": 333,
	"µ": 556, "¶": 540, "·": 250, "¸": 333, "¹": 300, "º": 330, "»": 500, "¼": 750,
	"½": 750, "¾": 750, "¿": 500, "À": 722, "Á": 722, "Â": 722, "Ã": 722, "Ä": 722,
	"Å": 722, "Æ": 1000, "Ç": 722, "È": 667, "É": 667, "Ê": 667, "Ë": 667, "Ì": 389,
	"Í": 389, "Î": 389, "Ï": 389, "Ð": 722, "Ñ": 722, "Ò": 778, "Ó": 778, "Ô": 778,
	"Õ": 778, "Ö": 778, "×": 570, "Ø": 778, "Ù": 722, "Ú": 722, "Û": 722, "Ü": 722,
	"Ý": 722, "Þ": 611, "ß": 556, "à": 500, "á": 500, "â": 500, "ã": 500, "ä": 500,
	"å": 500, "æ": 722, "ç": 444, "è": 444, "é": 444, "ê": 444, "ë": 444, "ì": 278,
	"í": 278, "î": 278, "ï": 278, "ð": 500, "ñ": 556, "ò": 500, "ó": 500, "ô": 500,
	"õ": 500, "ö": 500, "÷": 570, "ø": 500, "ù": 556, "ú": 556, "û": 556, "ü": 556,
	"ý": 500, "þ": 556, "ÿ": 500
])

/// Adobe Times-BoldItalic advance widths for WinAnsiEncoding, in 1000-unit em space.
private let timesBoldItalicWidths = winAnsiWidths([
	" ": 250, "!": 389, "\"": 555, "#": 500, "$": 500, "%": 833, "&": 778, "'": 278,
	"(": 333, ")": 333, "*": 500, "+": 570, ",": 250, "-": 333, ".": 250, "/": 278,
	"0": 500, "1": 500, "2": 500, "3": 500, "4": 500, "5": 500, "6": 500, "7": 500,
	"8": 500, "9": 500, ":": 333, ";": 333, "<": 570, "=": 570, ">": 570, "?": 500,
	"@": 832, "A": 667, "B": 667, "C": 667, "D": 722, "E": 667, "F": 667, "G": 722,
	"H": 778, "I": 389, "J": 500, "K": 667, "L": 611, "M": 889, "N": 722, "O": 722,
	"P": 611, "Q": 722, "R": 667, "S": 556, "T": 611, "U": 722, "V": 667, "W": 889,
	"X": 667, "Y": 611, "Z": 611, "[": 333, "\\": 278, "]": 333, "^": 570, "_": 500,
	"`": 333, "a": 500, "b": 500, "c": 444, "d": 500, "e": 444, "f": 333, "g": 500,
	"h": 556, "i": 278, "j": 278, "k": 500, "l": 278, "m": 778, "n": 556, "o": 500,
	"p": 500, "q": 500, "r": 389, "s": 389, "t": 278, "u": 556, "v": 444, "w": 667,
	"x": 500, "y": 444, "z": 389, "{": 348, "|": 220, "}": 348, "~": 570
], extended: [
	"€": 500, "‚": 333, "ƒ": 500, "„": 500, "…": 1000, "†": 500, "‡": 500, "ˆ": 333,
	"‰": 1000, "Š": 556, "‹": 333, "Œ": 944, "Ž": 611, "‘": 333, "’": 333, "“": 500,
	"”": 500, "•": 350, "–": 500, "—": 1000, "˜": 333, "™": 1000, "š": 389, "›": 333,
	"œ": 722, "ž": 389, "Ÿ": 611, "\u{00A0}": 250, "¡": 389, "¢": 500, "£": 500, "¤": 500,
	"¥": 500, "¦": 220, "§": 500, "¨": 333, "©": 747, "ª": 266, "«": 500, "¬": 606,
	"\u{00AD}": 333, "®": 747, "¯": 333, "°": 400, "±": 570, "²": 300, "³": 300, "´": 333,
	"µ": 576, "¶": 500, "·": 250, "¸": 333, "¹": 300, "º": 300, "»": 500, "¼": 750,
	"½": 750, "¾": 750, "¿": 500, "À": 667, "Á": 667, "Â": 667, "Ã": 667, "Ä": 667,
	"Å": 667, "Æ": 944, "Ç": 667, "È": 667, "É": 667, "Ê": 667, "Ë": 667, "Ì": 389,
	"Í": 389, "Î": 389, "Ï": 389, "Ð": 722, "Ñ": 722, "Ò": 722, "Ó": 722, "Ô": 722,
	"Õ": 722, "Ö": 722, "×": 570, "Ø": 722, "Ù": 722, "Ú": 722, "Û": 722, "Ü": 722,
	"Ý": 611, "Þ": 611, "ß": 500, "à": 500, "á": 500, "â": 500, "ã": 500, "ä": 500,
	"å": 500, "æ": 722, "ç": 444, "è": 444, "é": 444, "ê": 444, "ë": 444, "ì": 278,
	"í": 278, "î": 278, "ï": 278, "ð": 500, "ñ": 556, "ò": 500, "ó": 500, "ô": 500,
	"õ": 500, "ö": 500, "÷": 570, "ø": 500, "ù": 556, "ú": 556, "û": 556, "ü": 556,
	"ý": 444, "þ": 500, "ÿ": 444
])

/// Adobe Helvetica-Bold advance widths for WinAnsiEncoding, in 1000-unit em space.
private let helveticaBoldWidths = winAnsiWidths([
		" ": 278, "!": 333, "\"": 474, "#": 556, "$": 556, "%": 889, "&": 722, "'": 238,
		"(": 333, ")": 333, "*": 389, "+": 584, ",": 278, "-": 333, ".": 278, "/": 278,
		"0": 556, "1": 556, "2": 556, "3": 556, "4": 556, "5": 556, "6": 556, "7": 556,
		"8": 556, "9": 556, ":": 333, ";": 333, "<": 584, "=": 584, ">": 584, "?": 611,
		"@": 975, "A": 722, "B": 722, "C": 722, "D": 722, "E": 667, "F": 611, "G": 778,
		"H": 722, "I": 278, "J": 556, "K": 722, "L": 611, "M": 833, "N": 722, "O": 778,
		"P": 667, "Q": 778, "R": 722, "S": 667, "T": 611, "U": 722, "V": 667, "W": 944,
		"X": 667, "Y": 667, "Z": 611, "[": 333, "\\": 278, "]": 333, "^": 584, "_": 556,
		"`": 333, "a": 556, "b": 611, "c": 556, "d": 611, "e": 556, "f": 333, "g": 611,
		"h": 611, "i": 278, "j": 278, "k": 556, "l": 278, "m": 889, "n": 611, "o": 611,
		"p": 611, "q": 611, "r": 389, "s": 556, "t": 333, "u": 611, "v": 556, "w": 778,
		"x": 556, "y": 556, "z": 500, "{": 389, "|": 280, "}": 389, "~": 584
], extended: [
	"€": 556, "‚": 278, "ƒ": 556, "„": 500, "…": 1000, "†": 556, "‡": 556, "ˆ": 333,
	"‰": 1000, "Š": 667, "‹": 333, "Œ": 1000, "Ž": 611, "‘": 278, "’": 278, "“": 500,
	"”": 500, "•": 350, "–": 556, "—": 1000, "˜": 333, "™": 1000, "š": 556, "›": 333,
	"œ": 944, "ž": 500, "Ÿ": 667, "\u{00A0}": 278, "¡": 333, "¢": 556, "£": 556, "¤": 556,
	"¥": 556, "¦": 280, "§": 556, "¨": 333, "©": 737, "ª": 370, "«": 556, "¬": 584,
	"\u{00AD}": 333, "®": 737, "¯": 333, "°": 400, "±": 584, "²": 333, "³": 333, "´": 333,
	"µ": 611, "¶": 556, "·": 278, "¸": 333, "¹": 333, "º": 365, "»": 556, "¼": 834,
	"½": 834, "¾": 834, "¿": 611, "À": 722, "Á": 722, "Â": 722, "Ã": 722, "Ä": 722,
	"Å": 722, "Æ": 1000, "Ç": 722, "È": 667, "É": 667, "Ê": 667, "Ë": 667, "Ì": 278,
	"Í": 278, "Î": 278, "Ï": 278, "Ð": 722, "Ñ": 722, "Ò": 778, "Ó": 778, "Ô": 778,
	"Õ": 778, "Ö": 778, "×": 584, "Ø": 778, "Ù": 722, "Ú": 722, "Û": 722, "Ü": 722,
	"Ý": 667, "Þ": 667, "ß": 611, "à": 556, "á": 556, "â": 556, "ã": 556, "ä": 556,
	"å": 556, "æ": 889, "ç": 556, "è": 556, "é": 556, "ê": 556, "ë": 556, "ì": 278,
	"í": 278, "î": 278, "ï": 278, "ð": 611, "ñ": 611, "ò": 611, "ó": 611, "ô": 611,
	"õ": 611, "ö": 611, "÷": 584, "ø": 611, "ù": 611, "ú": 611, "û": 611, "ü": 611,
	"ý": 556, "þ": 611, "ÿ": 556
])
