import Foundation
import Testing
@testable import SwiftTextRender

/// Reads a document's text the way assistive technology does: down the
/// structure tree in `/K` order, through page-qualified MCRs to the content
/// streams, honouring `/ActualText` and decoding the rest with the page's fonts.
/// Everything comes from the serialized file.
extension TaggedPDF {
	enum Kid: Equatable {
		case content(page: Int, mcid: Int)
		case element(Int)
		case annotation(Int)
	}

	/// The ordered, mixed contents of an element's `/K`.
	func kids(of id: Int) throws -> [Kid] {
		let body = try #require(objects[id])
		let list = try #require(Self.matches(#"/K \[([^\]]*)\]"#, in: body).first)[1]
		let pattern = #"<</Type /MCR/Pg (\d+) 0 R/MCID (\d+)>>|<</Type /OBJR/Pg \d+ 0 R/Obj (\d+) 0 R>>|(\d+) 0 R"#
		return try Self.matches(pattern, in: list).map { match in
			if let page = Int(match[1]), let mcid = Int(match[2]) { return .content(page: page, mcid: mcid) }
			if let annotation = Int(match[3]) { return .annotation(annotation) }
			return .element(try #require(Int(match[4])))
		}
	}

	func tag(of id: Int) -> String {
		Self.matches(#"/Type /StructElem/S /(\w+)"#, in: objects[id] ?? "").first?[1] ?? ""
	}

	/// All the text under an element, in logical order.
	func extractedText(of id: Int) throws -> String {
		let contents = try markedText()
		func text(_ id: Int) throws -> String {
			try kids(of: id).map { kid in
				switch kid {
				case .content(let page, let mcid): return try #require(contents[page]?[mcid])
				case .element(let child): return try text(child)
				case .annotation: return ""
				}
			}.joined()
		}
		return try text(id)
	}

	/// The element's contents one by one: the text of its own sequences, and its
	/// child elements as `<Tag>text`.
	func outline(of id: Int) throws -> [String] {
		let contents = try markedText()
		return try kids(of: id).compactMap { kid in
			switch kid {
			case .content(let page, let mcid): return try #require(contents[page]?[mcid])
			case .element(let child): return "<\(tag(of: child))>" + (try extractedText(of: child))
			case .annotation: return nil
			}
		}
	}

	/// The text of each marked-content sequence, by page object and MCID.
	private func markedText() throws -> [Int: [Int: String]] {
		var result: [Int: [Int: String]] = [:]
		for (index, page) in pages.enumerated() {
			let fonts = try fontMaps(ofPage: page.1)
			var font: [Int: String]?
			var scopes: [(mcid: Int?, isReplaced: Bool)] = []
			func add(_ text: String) {
				guard let mcid = scopes.lazy.compactMap(\.mcid).first else { return }
				result[page.0, default: [:]][mcid, default: ""] += text
			}
			for line in streams[index].components(separatedBy: "\n") {
				if line.hasSuffix(" BDC") {
					if let mcid = Self.matches(#"<</MCID (\d+)>> BDC$"#, in: line).first.flatMap({ Int($0[1]) }) {
						scopes.append((mcid, false))
						add("")
					} else if let actual = Self.matches(#"^/Span <</ActualText (.*)>> BDC$"#, in: line).first {
						if !scopes.contains(where: \.isReplaced) { add(Self.decodeTextString(actual[1])) }
						scopes.append((nil, true))
					} else {
						scopes.append((nil, false))
					}
				} else if line == "EMC" {
					scopes.removeLast()
				} else if let name = Self.matches(#"^/(F\d+) \S+ Tf$"#, in: line).first {
					font = fonts[name[1]] ?? nil
				} else if line.hasSuffix(" Tj"), !scopes.contains(where: \.isReplaced) {
					add(Self.decodeShown(String(line.dropLast(3)), toUnicode: font))
				}
			}
		}
		return result
	}

	/// The ToUnicode map of each font a page can use; nil for a WinAnsi one.
	private func fontMaps(ofPage page: String) throws -> [String: [Int: String]?] {
		let resources = try #require(objects[try reference("Resources", in: page)])
		var maps: [String: [Int: String]?] = [:]
		for match in Self.matches(#"/(F\d+) (\d+) 0 R"#, in: resources) {
			let font = try #require(Int(match[2]).flatMap { objects[$0] })
			guard font.contains("/Subtype /Type0") else { maps[match[1]] = .some(nil); continue }
			let cmap = try #require(objects[try reference("ToUnicode", in: font)])
			var map: [Int: String] = [:]
			for entry in Self.matches(#"(?m)^<([0-9A-F]{4})> <([0-9A-F]+)>$"#, in: cmap) {
				if let code = Int(entry[1], radix: 16) { map[code] = Self.utf16(entry[2]) }
			}
			maps[match[1]] = map
		}
		return maps
	}

	private static func decodeShown(_ operand: String, toUnicode: [Int: String]?) -> String {
		guard let toUnicode else {
			return String(data: Data(unescape(operand)), encoding: .windowsCP1252) ?? "\u{FFFD}"
		}
		let digits = Array(operand.dropFirst().dropLast())
		return stride(from: 0, to: digits.count, by: 4).map { start in
			Int(String(digits[start ..< start + 4]), radix: 16).flatMap { toUnicode[$0] } ?? "\u{FFFD}"
		}.joined()
	}

	/// A PDF text string: a literal, or UTF-16 in hex behind a byte-order mark.
	private static func decodeTextString(_ operand: String) -> String {
		operand.hasPrefix("<feff") ? utf16(String(operand.dropFirst(5).dropLast())) : String(decoding: unescape(operand), as: UTF8.self)
	}

	private static func utf16(_ hex: String) -> String {
		let digits = Array(hex)
		return String(decoding: stride(from: 0, to: digits.count, by: 4).compactMap {
			UInt16(String(digits[$0 ..< $0 + 4]), radix: 16)
		}, as: UTF16.self)
	}

	private static func unescape(_ literal: String) -> [UInt8] {
		var bytes: [UInt8] = []
		var isEscaped = false
		for scalar in literal.unicodeScalars.dropFirst().dropLast() {
			if !isEscaped, scalar == "\\" { isEscaped = true; continue }
			let byte = UInt8(truncatingIfNeeded: scalar.value)
			switch (isEscaped, scalar) {
			case (true, "n"): bytes.append(0x0A)
			case (true, "r"): bytes.append(0x0D)
			default: bytes.append(byte)
			}
			isEscaped = false
		}
		return bytes
	}
}

/// A TrueType font made for a test: blank glyphs, 500 units wide, for exactly
/// the given characters. It makes text in any script independent of what the
/// host has installed.
enum FixtureFont {
	private static func u16(_ value: Int) -> [UInt8] { [UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)] }
	private static func u32(_ value: Int) -> [UInt8] { u16(value >> 16) + u16(value & 0xFFFF) }

	static func make(covering ranges: [ClosedRange<Int>]) -> Data {
		let codes = Array(Set(ranges.flatMap { Array($0) })).sorted()
		let count = codes.count + 1
		func words(_ values: [Int]) -> [UInt8] { values.flatMap(u16) }
		func longs(_ values: [Int]) -> [UInt8] { values.flatMap(u32) }
		let descent = 0xFFFF - 199
		var head = longs([0x00010000, 0, 0, 0x5F0F3CF5]) + words([0, 1000])
		head += [UInt8](repeating: 0, count: 16)
		head += words([0, descent, 1000, 800, 0, 0, 0, 1, 0])
		var hhea = words([1, 0, 800, descent, 0, 0])
		hhea += [UInt8](repeating: 0, count: 22)
		hhea += u16(count)
		// One segment for each character, then the closing one.
		let segmentCodes = codes + [0xFFFF]
		let deltas = codes.enumerated().map { index, code in (index + 1 - code) & 0xFFFF } + [1]
		let segmentCount = segmentCodes.count
		var cmap = words([0, 1, 3, 1]) + u32(12)
		cmap += words([4, 16 + segmentCount * 8, 0, segmentCount * 2, 0, 0, 0])
		cmap += words(segmentCodes) + u16(0) + words(segmentCodes)
		cmap += words(deltas) + words([Int](repeating: 0, count: segmentCount))
		let tables: [(String, [UInt8])] = [
			("cmap", cmap),
			("glyf", [UInt8](repeating: 0, count: 10 * count)),
			("head", head), ("hhea", hhea),
			("hmtx", words([Int](repeating: 0, count: count * 2).enumerated().map { $0.offset % 2 == 0 ? 500 : 0 })),
			("loca", longs((0 ... count).map { $0 * 10 })),
			("maxp", u32(0x00010000) + u16(count))
		]
		var records: [UInt8] = []
		var body: [UInt8] = []
		for (tag, bytes) in tables {
			records += Array(tag.utf8)
			records += longs([0, 12 + tables.count * 16 + body.count, bytes.count])
			body += bytes
			while body.count % 4 != 0 { body.append(0) }
		}
		let header = u32(0x00010000) + words([tables.count, 64, 2, tables.count * 16 - 64])
		return Data(header + records + body)
	}
}
