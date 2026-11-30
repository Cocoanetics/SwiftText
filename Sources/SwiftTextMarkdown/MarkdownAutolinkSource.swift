import Markdown

/// Keeps named entity spellings visible to the scanner while emitting their
/// parsed values. A literal © and a source `&copy;` have different URL boundaries.
struct MarkdownAutolinkText {
	struct Entity {
		let bytes: Range<Int>
		let value: String
	}

	var string = ""
	var entities: [Entity] = []

	mutating func append(_ text: MarkdownAutolinkText) {
		let offset = string.utf8.count
		entities += text.entities.map { Entity(bytes: ($0.bytes.lowerBound + offset)..<($0.bytes.upperBound + offset), value: $0.value) }
		string += text.string
	}

	func decoded(_ slice: Substring) -> String {
		guard !entities.isEmpty else { return String(slice) }
		let lower = string.utf8.distance(from: string.startIndex, to: slice.startIndex)
		let upper = lower + slice.utf8.count
		var result = ""
		var cursor = slice.startIndex
		var first = 0
		var end = entities.count
		while first < end {
			let middle = first + (end - first) / 2
			if entities[middle].bytes.lowerBound < lower { first = middle + 1 } else { end = middle }
		}
		for entity in entities[first...] {
			guard entity.bytes.upperBound <= upper else { break }
			let start = string.utf8.index(string.startIndex, offsetBy: entity.bytes.lowerBound)
			let end = string.utf8.index(string.startIndex, offsetBy: entity.bytes.upperBound)
			result += string[cursor..<start]
			result += entity.value
			cursor = end
		}
		result += string[cursor..<slice.endIndex]
		return result
	}
}

struct MarkdownAutolinkSource {
	private let lines: [Substring]
	private var entityValues: [String: String] = [:]

	init(_ source: String) {
		lines = source.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
	}

	mutating func text(_ text: Text) -> MarkdownAutolinkText {
		let plain = MarkdownAutolinkText(string: text.string)
		guard let range = text.range, range.lowerBound.line == range.upperBound.line,
		      range.lowerBound.line > 0, range.lowerBound.line <= lines.count,
		      range.lowerBound.column > 0, range.upperBound.column > 0 else { return plain }
		let line = lines[range.lowerBound.line - 1].utf8
		guard let start = line.index(line.startIndex, offsetBy: range.lowerBound.column - 1, limitedBy: line.endIndex),
		      let end = line.index(line.startIndex, offsetBy: range.upperBound.column - 1, limitedBy: line.endIndex), start <= end else { return plain }
		let source = String(decoding: line[start..<end], as: UTF8.self)
		guard source.contains("&") else { return plain }
		var result = MarkdownAutolinkText()
		var rest = source[...]
		var parsed = text.string[...]
		while let scalar = rest.unicodeScalars.first {
			var consumed = rest.unicodeScalars.index(after: rest.startIndex)
			var value = scalar.value == 0 ? "\u{FFFD}" : String(scalar)
			var spelling: String?
			if scalar == "\\", let next = rest[consumed...].unicodeScalars.first, Self.isEscapable(next) {
				value = String(next)
				consumed = rest.unicodeScalars.index(after: consumed)
			} else if scalar == "&" {
				let name = rest[consumed...].prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "#") }
				if !name.isEmpty, name.endIndex < rest.endIndex, rest[name.endIndex] == ";" {
					let entityEnd = rest.index(after: name.endIndex)
					let entity = String(rest[..<entityEnd])
					let decoded: String
					if let cached = entityValues[entity] {
						decoded = cached
					} else {
						decoded = swiftMarkdownPlainText(of: Document(parsing: entity, options: [.disableSmartOpts]))
						entityValues[entity] = decoded
					}
					if decoded != entity {
						value = decoded
						consumed = entityEnd
						spelling = entity
					}
				}
			}
			// Rewritten nodes and unusual parser normalizations must keep their
			// parsed content; source information is only used when it matches.
			guard parsed.utf8.starts(with: value.utf8) else { return plain }
			parsed = parsed[parsed.utf8.index(parsed.startIndex, offsetBy: value.utf8.count)...]
			if let spelling {
				let offset = result.string.utf8.count
				result.entities.append(.init(bytes: offset..<(offset + spelling.utf8.count), value: value))
				result.string += spelling
			} else {
				result.string += value
			}
			rest = rest[consumed...]
		}
		return parsed.isEmpty ? result : plain
	}

	private static func isEscapable(_ scalar: Unicode.Scalar) -> Bool {
		(33...47).contains(scalar.value) || (58...64).contains(scalar.value)
			|| (91...96).contains(scalar.value) || (123...126).contains(scalar.value)
	}
}

/// Resolves entity-containing text runs before another AST rewrite (footnotes
/// or alert extraction) can discard their source ranges.
struct MarkdownAutolinkEntityRewriter: MarkupRewriter {
	var source: MarkdownAutolinkSource
	let passThroughRawHTML: Bool
	let footnoteIDs: Set<String>
	private var insideRawAnchor = false

	init(source: String, options: SwiftMarkdownHTMLRenderer.Options, footnoteIDs: Set<String>) {
		self.source = MarkdownAutolinkSource(source)
		passThroughRawHTML = options.contains(.passThroughRawHTML)
		self.footnoteIDs = footnoteIDs
	}

	mutating func visitLink(_ link: Link) -> Markup? { link }
	mutating func visitImage(_ image: Image) -> Markup? { image }

	mutating func defaultVisit(_ markup: Markup) -> Markup? {
		let blockInlines = markup is Paragraph || markup is Heading || markup is Table.Cell
		if blockInlines { insideRawAnchor = false }
		defer { if blockInlines { insideRawAnchor = false } }
		var children: [Markup] = []
		var pending: [Text] = []
		for child in markup.children {
			if let text = child as? Text {
				pending.append(text)
				continue
			}
			children += links(in: pending)
			pending.removeAll(keepingCapacity: true)
			if passThroughRawHTML, let html = child as? InlineHTML {
				let tag = html.rawHTML.lowercased()
				if tag.hasPrefix("<a"), let next = tag.dropFirst(2).first,
				   next.isWhitespace || next == ">" || next == "/" {
					insideRawAnchor = true
				} else if tag.hasPrefix("</a"), let next = tag.dropFirst(3).first,
				          next.isWhitespace || next == ">" {
					insideRawAnchor = false
				}
			}
			if let rewritten = visit(child) { children.append(rewritten) }
		}
		children += links(in: pending)
		return markup.withUncheckedChildren(children)
	}

	private mutating func links(in texts: [Text]) -> [Markup] {
		guard !texts.isEmpty, !insideRawAnchor else { return texts }
		var content = MarkdownAutolinkText()
		for text in texts { content.append(source.text(text)) }
		guard !content.entities.isEmpty else { return texts }
		let segments = segments(in: content)
		guard segments.contains(where: { if case .link = $0 { return true }; return false }) else { return texts }
		return segments.map { segment in
			switch segment {
			case .text(let text):
				return Text(content.decoded(text))
			case .link(let text, let href):
				let label = content.decoded(text)
				return Link(destination: String(href.dropLast(text.count)) + label, Text(label))
			}
		}
	}

	private func segments(in content: MarkdownAutolinkText) -> [GFMAutolinkScanner.Segment] {
		guard !footnoteIDs.isEmpty else { return GFMAutolinkScanner.segments(in: Substring(content.string)) }
		// Find references in the parsed text, just as the later footnote rewriter
		// does. Entities may encode a bracket or part of the identifier itself.
		let decoded = content.decoded(Substring(content.string))
		var referenceLengths: [Int] = []
		let events = scanFootnoteReferences(in: decoded) { id in
			guard footnoteIDs.contains(id) else { return nil }
			referenceLengths.append(id.utf8.count + 3) // [^id]
			return referenceLengths.count - 1
		}
		// Map decoded boundaries back to entity-preserving slices. Both the
		// boundaries and entities are visited in order, without rescanning.
		var entities = content.entities.makeIterator()
		var entity = entities.next()
		var adjustment = 0
		func sourceIndex(at offset: Int) -> String.Index {
			while let current = entity,
			      current.bytes.lowerBound - adjustment + current.value.utf8.count <= offset {
				adjustment += current.bytes.count - current.value.utf8.count
				entity = entities.next()
			}
			return content.string.utf8.index(content.string.startIndex, offsetBy: offset + adjustment)
		}
		var result: [GFMAutolinkScanner.Segment] = []
		var start = content.string.startIndex
		var offset = 0
		for event in events {
			switch event {
			case .literal(let text):
				offset += text.utf8.count
				let end = sourceIndex(at: offset)
				result += GFMAutolinkScanner.segments(in: content.string[start..<end])
				start = end
			case .reference(let index):
				offset += referenceLengths[index]
				let end = sourceIndex(at: offset)
				result.append(.text(content.string[start..<end]))
				start = end
			}
		}
		return result
	}
}
