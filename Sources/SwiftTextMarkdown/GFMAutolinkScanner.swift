/// Finds GFM autolink literals in parsed text, without touching code or link nodes.
/// See https://github.github.com/gfm/#autolinks-extension-.
enum GFMAutolinkScanner {
	enum Segment {
		case text(Substring)
		case link(text: Substring, href: String)
	}

	static func segments(in text: Substring) -> [Segment] {
		guard text.contains(":") || text.contains("@") || text.contains("www.") else {
			return [.text(text)]
		}
		var result: [Segment] = []
		var pending = text.startIndex
		var index = pending
		while index < text.endIndex {
			var match: (range: Range<Substring.Index>, href: String)?
			if canStart(at: index, in: text) {
				match = url(at: index, in: text) ?? protocolLink(at: index, in: text)
			}
			if match == nil, text[index] == "@" {
				match = email(at: index, after: pending, in: text)
			}
			if let match {
				if pending < match.range.lowerBound { result.append(.text(text[pending..<match.range.lowerBound])) }
				result.append(.link(text: text[match.range], href: match.href))
				index = match.range.upperBound
				pending = index
			} else {
				text.formIndex(after: &index)
			}
		}
		if pending < text.endIndex { result.append(.text(text[pending...])) }
		return result
	}

	private static func canStart(at index: Substring.Index, in text: Substring) -> Bool {
		guard index > text.startIndex else { return true }
		let previous = text[text.index(before: index)]
		return previous.isWhitespace || "*_~(".contains(previous)
	}

	private static func url(at start: Substring.Index, in text: Substring)
		-> (range: Range<Substring.Index>, href: String)? {
		let rest = text[start...]
		let prefixLength: Int
		let hrefPrefix: String
		switch text[start] {
		case "h", "H":
			let prefix = rest.prefix(8).lowercased()
			if prefix.hasPrefix("https://") {
				prefixLength = 8
			} else if prefix.hasPrefix("http://") {
				prefixLength = 7
			} else {
				return nil
			}
			hrefPrefix = ""
		case "w":
			guard rest.hasPrefix("www.") else { return nil }
			prefixLength = 0
			hrefPrefix = "http://"
		default:
			return nil
		}
		// Reject invalid hosts before walking a possibly long path. Repeated
		// invalid starts in one whitespace-free run must not rescan that run.
		let rawHost = rest.dropFirst(prefixLength).prefix { isDomainCharacter($0) || $0 == "." }
		let host = trimmedURL(rawHost)
		guard validDomain(host, allowsUnderscores: false) else { return nil }
		if host.endIndex != rawHost.endIndex, !isTrimmableSuffix(rest[rawHost.endIndex...]) { return nil }
		let candidate = rest.prefix { !isURLTerminator($0) }
		let link = trimmedURL(candidate)
		return (start..<link.endIndex, hrefPrefix + link)
	}

	private static func isURLTerminator(_ character: Character) -> Bool {
		// HTML and EPUB expand these markers after rendering. They must never
		// enter a destination or be duplicated into a link's label.
		character.isWhitespace || character == "<"
			|| character == footnoteSentinelOpen || character == footnoteSentinelClose
	}

	/// A stripped host suffix is punctuation only when no path follows it.
	private static func isTrimmableSuffix(_ suffix: Substring) -> Bool {
		var rest = suffix
		while let first = rest.first {
			if isURLTerminator(first) { return true }
			if "?!.,:*_~)".contains(first) {
				rest = rest.dropFirst()
			} else if first == "&" {
				let name = rest.dropFirst().prefix(while: isASCIIAlphanumeric)
				guard !name.isEmpty, name.endIndex < rest.endIndex, rest[name.endIndex] == ";" else { return false }
				rest = rest[rest.index(after: name.endIndex)...]
			} else {
				return false
			}
		}
		return true
	}

	private static func email(at atSign: Substring.Index, after lowerBound: Substring.Index, in text: Substring)
		-> (range: Range<Substring.Index>, href: String)? {
		var start = atSign
		while start > lowerBound {
			let previous = text.index(before: start)
			guard isLocalCharacter(text[previous]) else { break }
			start = previous
		}
		guard start < atSign, canStart(at: start, in: text) else { return nil }
		guard let domain = emailDomain(after: atSign, in: text) else { return nil }
		let range = start..<domain.endIndex
		return (range, "mailto:" + text[range])
	}

	private static func protocolLink(at start: Substring.Index, in text: Substring)
		-> (range: Range<Substring.Index>, href: String)? {
		let rest = text[start...]
		let prefixLength: Int
		let isXMPP: Bool
		switch text[start] {
		case "m", "M":
			guard rest.prefix(7).lowercased() == "mailto:" else { return nil }
			prefixLength = 7
			isXMPP = false
		case "x", "X":
			guard rest.prefix(5).lowercased() == "xmpp:" else { return nil }
			prefixLength = 5
			isXMPP = true
		default:
			return nil
		}
		let local = rest.dropFirst(prefixLength).prefix(while: isLocalCharacter)
		guard !local.isEmpty, local.endIndex < text.endIndex, text[local.endIndex] == "@",
		      let domain = emailDomain(after: local.endIndex, in: text) else { return nil }
		var end = domain.endIndex
		if isXMPP, end < text.endIndex, text[end] == "/" {
			var resource = text[text.index(after: end)...].prefix { isASCIIAlphanumeric($0) || "@.".contains($0) }
			while resource.last == "." { resource = resource.dropLast() }
			if !resource.isEmpty { end = resource.endIndex }
		}
		let range = start..<end
		return (range, String(text[range]))
	}

	private static func emailDomain(after atSign: Substring.Index, in text: Substring) -> Substring? {
		let domainStart = text.index(after: atSign)
		var domain = text[domainStart...].prefix { isDomainCharacter($0) || $0 == "." }
		while domain.last == "." { domain = domain.dropLast() }
		guard let last = domain.last, last != "-", last != "_",
		      validDomain(domain, allowsUnderscores: true) else { return nil }
		return domain
	}

	private static func isLocalCharacter(_ character: Character) -> Bool {
		isASCIIAlphanumeric(character) || ".-_+".contains(character)
	}

	private static func isASCIIAlphanumeric(_ character: Character) -> Bool {
		character.isASCII && (character.isLetter || character.isNumber)
	}

	private static func isDomainCharacter(_ character: Character) -> Bool {
		character.isLetter || character.isNumber || character == "-" || character == "_"
	}

	private static func validDomain(_ domain: Substring, allowsUnderscores: Bool) -> Bool {
		let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
		guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return false }
		return allowsUnderscores || labels.suffix(2).allSatisfy { !$0.contains("_") }
	}

	private static func trimmedURL(_ candidate: Substring) -> Substring {
		var link = candidate
		var balance = 0
		for character in link {
			if character == "(" { balance += 1 }
			if character == ")" { balance -= 1 }
		}
		while let last = link.last {
			if "?!.,:*_~".contains(last) {
				link = link.dropLast()
			} else if last == ")", balance < 0 {
				link = link.dropLast()
				balance += 1
			} else if last == ";" {
				let name = link.dropLast().reversed().prefix(while: isASCIIAlphanumeric)
				let ampersand = link.index(link.endIndex, offsetBy: -(name.count + 2), limitedBy: link.startIndex)
				guard !name.isEmpty, let ampersand, link[ampersand] == "&" else { break }
				link = link[..<ampersand]
			} else {
				break
			}
		}
		return link
	}
}
