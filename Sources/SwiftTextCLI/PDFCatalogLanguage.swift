//
//  PDFCatalogLanguage.swift
//  SwiftText
//
//  Sets the document catalog's `/Lang` on a PDF the writer didn't build itself.
//  The WebKit path finishes in PDFKit, which records the title and author in the
//  Info dictionary and has no key for the catalog language. The update is
//  appended, so the pages PDFKit already wrote stay where they are.
//

import Foundation
#if os(macOS)
import CryptoKit
#endif

/// Writes a BCP-47 language tag into a PDF's catalog `/Lang` entry.
enum PDFCatalogLanguage {
	#if os(macOS)
	/// Quartz uses a classic xref table. Patch only its Info strings and trailer
	/// IDs, keeping every replacement the same size so stream bytes and offsets
	/// remain intact. Visit older revisions too: superseded metadata is still
	/// part of the file and must not contain volatile dates or identifiers.
	static func normalizingMetadata(in data: Data, date: Date) throws -> Data {
		guard var offset = startXRefOffset(in: data) else { throw MetadataError.unsupportedPDF }
		var tables: [CrossReference] = []
		var visited = Set<Int>()
		while visited.insert(offset).inserted {
			guard let table = crossReferenceTable(in: data, at: offset) else { throw MetadataError.unsupportedPDF }
			tables.append(table)
			guard let previous = table.previous else { break }
			offset = previous
		}
		var result = data
		var idRanges: [Range<Int>] = []
		var infoNumbers = Set<Int>()
		for table in tables {
			if let number = trailerInteger("Info", in: table.trailer, pattern: "/Info\\s+(\\d+)\\s+\\d+\\s+R") { infoNumbers.insert(number) }
			if let token = langToken(in: table.trailer, name: "ID") {
				var cursor = token.upperBound
				skipWhitespace(in: table.trailer, at: &cursor)
				guard cursor < table.trailer.count, table.trailer[cursor] == 0x5B else { throw MetadataError.unsupportedPDF }
				cursor += 1
				for _ in 0 ..< 2 {
					guard let value = pdfValue(in: table.trailer, from: cursor) else { throw MetadataError.unsupportedPDF }
					let range = (table.trailerOffset + value.lowerBound) ..< (table.trailerOffset + value.upperBound)
					guard range.count >= 34 else { throw MetadataError.unsupportedPDF }
					idRanges.append(range)
					result.replaceSubrange(range, with: padded(Data(("<" + String(repeating: "0", count: 32) + ">").utf8), to: range.count))
					cursor = value.upperBound
				}
			}
		}
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.timeZone = TimeZone(secondsFromGMT: 0)
		formatter.dateFormat = "'D:'yyyyMMddHHmmss'Z'"
		let fixedDate = Data(("(" + formatter.string(from: date) + ")").utf8)
		for table in tables {
			for number in infoNumbers {
				guard let start = table.objects[number], let info = objectDictionary(in: data, at: start, number: number),
				      let body = data.range(of: info, in: start ..< data.count) else { continue }
				for name in ["CreationDate", "ModDate"] {
					guard let token = langToken(in: info, name: name), let value = pdfValue(in: info, from: token.upperBound) else { continue }
					guard value.count >= fixedDate.count else { throw MetadataError.unsupportedPDF }
					let range = (body.lowerBound + value.lowerBound) ..< (body.lowerBound + value.upperBound)
					result.replaceSubrange(range, with: padded(fixedDate, to: range.count))
				}
			}
		}
		// Hash after neutralizing all IDs; hashing the original random ID would
		// just replace one random identifier with another.
		let identifier = SHA256.hash(data: result).prefix(16).map { String(format: "%02x", $0) }.joined()
		for range in idRanges {
			result.replaceSubrange(range, with: padded(Data("<\(identifier)>".utf8), to: range.count))
		}
		return result
	}

	private static func padded(_ data: Data, to count: Int) -> Data {
		data + Data(repeating: 0x20, count: count - data.count)
	}

	private enum MetadataError: LocalizedError {
		case unsupportedPDF
		var errorDescription: String? { "Cannot normalize the generated PDF's metadata for deterministic output." }
	}
	#endif

	/// `data` with `/Lang` set to `language`. A tag that is already current, or a
	/// file whose catalog can't be found, is returned unchanged.
	static func settingLanguage(_ language: String, in data: Data) -> Data {
		let tag = language.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !tag.isEmpty, let revised = revisedCatalog(in: data, language: tag) else { return data }
		return data + revision(revised.dictionary, rootNumber: revised.nextNumber, size: revised.size,
		                       trailer: revised.trailer, previousXRef: revised.xrefOffset, appendedTo: data)
	}

	// MARK: - Catalog

	private struct RevisedCatalog {
		var dictionary: Data
		var nextNumber: Int
		var size: Int
		var trailer: Data
		var xrefOffset: Int
	}

	/// The catalog dictionary with `/Lang` replaced, plus where the update has to point.
	private static func revisedCatalog(in data: Data, language: String) -> RevisedCatalog? {
		guard let xrefOffset = startXRefOffset(in: data),
		      let xref = crossReference(in: data, at: xrefOffset),
		      let root = rootObject(in: xref.trailer),
		      let size = trailerInteger("Size", in: xref.trailer),
		      let catalogAt = xref.offset(of: root.number),
		      let catalog = objectDictionary(in: data, at: catalogAt, number: root.number),
		      let updated = settingLang(language, in: catalog) else { return nil }
		let number = xref.offset(of: size) == nil ? size : (xref.highestNumber + 1)
		return RevisedCatalog(dictionary: updated, nextNumber: number, size: max(size, number + 1),
		                      trailer: xref.trailer, xrefOffset: xrefOffset)
	}

	/// The catalog dictionary with `/Lang` set. `nil` when it already matches,
	/// so the caller leaves the file alone.
	private static func settingLang(_ language: String, in dictionary: Data) -> Data? {
		let literal = Data(pdfLiteral(language).utf8)
		if let token = langToken(in: dictionary) {
			guard let value = pdfValue(in: dictionary, from: token.upperBound) else { return nil }
			guard !dictionary[value].elementsEqual(literal) else { return nil }
			var updated = Data(dictionary[..<token.lowerBound])
			updated.append(Data("/Lang ".utf8))
			updated.append(literal)
			updated.append(dictionary[value.upperBound...])
			return updated
		}
		guard dictionary.count >= 2 else { return nil }
		var updated = Data(dictionary.dropLast(2))
		updated.append(Data(" /Lang ".utf8))
		updated.append(literal)
		updated.append(Data(">>".utf8))
		return updated
	}

	/// `/Lang` as its own name, not the start of a longer name.
	private static func langToken(in data: Data, name: String = "Lang") -> Range<Int>? {
		let token = Array("/\(name)".utf8)
		guard data.count >= token.count else { return nil }
		var index = 0
		while index + token.count <= data.count {
			if data[index] == 0x28, let string = literalString(in: data, from: index) {
				index = string.upperBound
				continue
			}
			if data[index ..< index + token.count].elementsEqual(token) {
				let follows = index + token.count
				let boundedBefore = index == 0 || isDelimiter(data[index - 1])
				let boundedAfter = follows == data.count || isDelimiter(data[follows])
				if boundedBefore && boundedAfter { return index ..< follows }
			}
			index += 1
		}
		return nil
	}

	/// The PDF string or hex string that starts at or after `index`.
	private static func pdfValue(in data: Data, from index: Int) -> Range<Int>? {
		var cursor = index
		skipWhitespace(in: data, at: &cursor)
		guard cursor < data.count else { return nil }
		let start = cursor
		if data[cursor] == 0x28 { return literalString(in: data, from: start) }
		if data[cursor] == 0x3C, cursor + 1 < data.count, data[cursor + 1] != 0x3C {
			cursor += 1
			while cursor < data.count, data[cursor] != 0x3E { cursor += 1 }
			guard cursor < data.count else { return nil }
			return start ..< cursor + 1
		}
		return nil
	}

	private static func literalString(in data: Data, from start: Int) -> Range<Int>? {
		var cursor = start + 1
		var depth = 1
		while cursor < data.count, depth > 0 {
			if data[cursor] == 0x5C {
				cursor += cursor + 1 < data.count ? 2 : 1
				continue
			}
			if data[cursor] == 0x28 { depth += 1 } else if data[cursor] == 0x29 { depth -= 1 }
			cursor += 1
		}
		guard depth == 0 else { return nil }
		return start ..< cursor
	}

	/// `(text)`, or a UTF-16 hex string when the tag isn't ASCII.
	private static func pdfLiteral(_ text: String) -> String {
		var literal = "("
		for scalar in text.unicodeScalars {
			guard scalar.value < 128 else { return pdfHex(text) }
			if scalar == "\\" || scalar == "(" || scalar == ")" { literal.append("\\") }
			literal.append(Character(scalar))
		}
		literal.append(")")
		return literal
	}

	private static func pdfHex(_ text: String) -> String {
		var bytes: [UInt8] = [0xFE, 0xFF]
		for unit in text.utf16 {
			bytes.append(UInt8(unit >> 8))
			bytes.append(UInt8(unit & 0xFF))
		}
		return "<" + bytes.map { String(format: "%02x", $0) }.joined() + ">"
	}

	// MARK: - Cross-reference

	private struct CrossReference {
		var objects: [Int: Int]
		var trailer: Data
		var previous: Int?
		var trailerOffset: Int = 0

		func offset(of number: Int) -> Int? { objects[number] }

		var highestNumber: Int { objects.keys.max() ?? 0 }
	}

	/// The newest cross-reference table, following `/Prev` until the root object is found.
	private static func crossReference(in data: Data, at offset: Int) -> CrossReference? {
		var cursor = offset
		var combined: [Int: Int] = [:]
		var trailer: Data?
		for _ in 0 ..< 8 {
			guard let table = crossReferenceTable(in: data, at: cursor) else { return nil }
			if trailer == nil { trailer = table.trailer }
			for (number, objectOffset) in table.objects where combined[number] == nil {
				combined[number] = objectOffset
			}
			guard let root = trailer.flatMap({ rootObject(in: $0) }), combined[root.number] == nil,
			      let previous = table.previous else { break }
			cursor = previous
		}
		guard let trailer else { return nil }
		return CrossReference(objects: combined, trailer: trailer, previous: nil)
	}

	private static func crossReferenceTable(in data: Data, at offset: Int) -> CrossReference? {
		var cursor = offset
		guard hasPrefix("xref", data, at: cursor) else { return nil }
		cursor += 4
		var objects: [Int: Int] = [:]
		while cursor < data.count {
			skipWhitespace(in: data, at: &cursor)
			if hasPrefix("trailer", data, at: cursor) { break }
			guard let start = integer(in: data, at: &cursor), let count = integer(in: data, at: &cursor) else { return nil }
			skipWhitespace(in: data, at: &cursor)
			for number in start ..< start + count {
				guard cursor + 20 <= data.count else { return nil }
				if data[cursor + 17] == 0x6E, let objectOffset = integer(ascii: data[cursor ..< cursor + 10]) {
					objects[number] = objectOffset
				}
				cursor += 20
			}
		}
		guard hasPrefix("trailer", data, at: cursor) else { return nil }
		cursor += 7
		guard let trailer = dictionary(in: data, from: cursor) else { return nil }
		return CrossReference(objects: objects, trailer: Data(data[trailer]), previous: trailerInteger("Prev", in: Data(data[trailer])), trailerOffset: trailer.lowerBound)
	}

	private struct RootObject {
		var number: Int
	}

	private static func rootObject(in trailer: Data) -> RootObject? {
		guard let number = trailerInteger("Root", in: trailer, pattern: "/Root\\s+(\\d+)\\s+\\d+\\s+R") else { return nil }
		return RootObject(number: number)
	}

	private static func trailerInteger(_ name: String, in trailer: Data, pattern: String? = nil) -> Int? {
		let text = String(decoding: trailer, as: UTF8.self)
		let expression = pattern ?? "/\(name)\\s+(\\d+)"
		guard let regex = try? NSRegularExpression(pattern: expression),
		      let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
		      let range = Range(match.range(at: 1), in: text) else { return nil }
		return Int(text[range])
	}

	/// The dictionary of indirect object `number` at `offset`, when it isn't a stream.
	private static func objectDictionary(in data: Data, at offset: Int, number: Int) -> Data? {
		var cursor = offset
		guard integer(in: data, at: &cursor) == number, integer(in: data, at: &cursor) != nil else { return nil }
		skipWhitespace(in: data, at: &cursor)
		guard hasPrefix("obj", data, at: cursor) else { return nil }
		cursor += 3
		guard let body = dictionary(in: data, from: cursor) else { return nil }
		var after = body.upperBound
		skipWhitespace(in: data, at: &after)
		guard !hasPrefix("stream", data, at: after) else { return nil }
		return Data(data[body])
	}

	/// The outermost `<<…>>` starting at or after `index`, respecting strings.
	private static func dictionary(in data: Data, from index: Int) -> Range<Int>? {
		var cursor = index
		skipWhitespace(in: data, at: &cursor)
		guard cursor + 1 < data.count, data[cursor] == 0x3C, data[cursor + 1] == 0x3C else { return nil }
		let start = cursor
		var depth = 0
		while cursor < data.count {
			let byte = data[cursor]
			if byte == 0x28, let string = literalString(in: data, from: cursor) {
				cursor = string.upperBound
				continue
			}
			if byte == 0x3C {
				if cursor + 1 < data.count, data[cursor + 1] == 0x3C {
					depth += 1
					cursor += 2
					continue
				}
				cursor += 1
				while cursor < data.count, data[cursor] != 0x3E { cursor += 1 }
				if cursor < data.count { cursor += 1 }
				continue
			}
			if byte == 0x3E, cursor + 1 < data.count, data[cursor + 1] == 0x3E {
				depth -= 1
				cursor += 2
				if depth == 0 { return start ..< cursor }
				continue
			}
			cursor += 1
		}
		return nil
	}

	// MARK: - Incremental update

	private static func revision(_ dictionary: Data, rootNumber: Int, size: Int, trailer: Data, previousXRef: Int, appendedTo data: Data) -> Data {
		var trailerText = String(decoding: trailer, as: UTF8.self)
		trailerText = replacing("/Size\\s+\\d+", in: trailerText, with: "/Size \(size)") ?? trailerText
		trailerText = replacing("/Root\\s+\\d+\\s+\\d+\\s+R", in: trailerText, with: "/Root \(rootNumber) 0 R") ?? trailerText
		if trailerText.contains("/Prev") {
			trailerText = replacing("/Prev\\s+\\d+", in: trailerText, with: "/Prev \(previousXRef)") ?? trailerText
		} else if let close = trailerText.range(of: ">>", options: .backwards) {
			trailerText.insert(contentsOf: " /Prev \(previousXRef)", at: close.lowerBound)
		}

		var appended = Data()
		if data.last != 0x0A { appended.append(0x0A) }
		let objectStart = data.count + appended.count
		appended.append(Data("\(rootNumber) 0 obj\n".utf8))
		appended.append(dictionary)
		appended.append(Data("\nendobj\n".utf8))
		let xrefStart = data.count + appended.count
		appended.append(Data("xref\n\(rootNumber) 1\n".utf8))
		appended.append(Data(String(format: "%010d 00000 n \n", objectStart).utf8))
		appended.append(Data("trailer\n\(trailerText)\nstartxref\n\(xrefStart)\n%%EOF\n".utf8))
		return appended
	}

	private static func replacing(_ pattern: String, in text: String, with template: String) -> String? {
		guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
		let range = NSRange(text.startIndex..., in: text)
		guard regex.firstMatch(in: text, range: range) != nil else { return nil }
		return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
	}

	// MARK: - Bytes

	private static func startXRefOffset(in data: Data) -> Int? {
		guard let marker = lastIndex(of: Array("startxref".utf8), in: data) else { return nil }
		var cursor = marker + 9
		guard let offset = integer(in: data, at: &cursor), offset >= 0, offset < data.count else { return nil }
		return offset
	}

	private static func lastIndex(of needle: [UInt8], in data: Data) -> Int? {
		guard !needle.isEmpty, needle.count <= data.count else { return nil }
		var index = data.count - needle.count
		while true {
			if data[index ..< index + needle.count].elementsEqual(needle) { return index }
			if index == 0 { return nil }
			index -= 1
		}
	}

	private static func integer(in data: Data, at cursor: inout Int) -> Int? {
		skipWhitespace(in: data, at: &cursor)
		let start = cursor
		while cursor < data.count, data[cursor] >= 0x30, data[cursor] <= 0x39 { cursor += 1 }
		guard cursor > start else { return nil }
		return integer(ascii: data[start ..< cursor])
	}

	private static func integer(ascii bytes: Data) -> Int? {
		Int(String(decoding: bytes, as: UTF8.self))
	}

	private static func skipWhitespace(in data: Data, at cursor: inout Int) {
		while cursor < data.count, isWhitespace(data[cursor]) { cursor += 1 }
	}

	private static func hasPrefix(_ ascii: String, _ data: Data, at index: Int) -> Bool {
		let bytes = Array(ascii.utf8)
		guard index >= 0, index + bytes.count <= data.count else { return false }
		return data[index ..< index + bytes.count].elementsEqual(bytes)
	}

	private static func isWhitespace(_ byte: UInt8) -> Bool {
		byte == 0x00 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D || byte == 0x20
	}

	private static func isDelimiter(_ byte: UInt8) -> Bool {
		isWhitespace(byte) || byte == 0x28 || byte == 0x29 || byte == 0x3C || byte == 0x3E
			|| byte == 0x5B || byte == 0x5D || byte == 0x7B || byte == 0x7D || byte == 0x2F || byte == 0x25
	}
}
