//
//  XHTMLRepair.swift
//  SwiftText
//

import Foundation

/// Makes an HTML fragment well-formed XML, for raw HTML passed through into XHTML
/// output (EPUB content documents).
///
/// The renderer's own markup is already well-formed and comes through unchanged
/// in meaning; this fixes what an author may write as raw HTML:
///
/// - HTML element and attribute names are lowercased, as XHTML is case-sensitive;
///   names inside `<svg>` and `<math>` keep their case (`viewBox`);
/// - an `<svg>` or `<math>` without `xmlns` gets its namespace, as the HTML
///   parser assigns it, and an `xlink:` attribute gets `xmlns:xlink`; other
///   names with a prefix that isn't declared are dropped (an element's tags,
///   not its content), as is anything namespace-aware XML parsing would reject;
/// - void elements (`<br>`, `<img …>`) are self-closed, unquoted attribute values
///   are quoted and attributes without a value take their XHTML form
///   (`hidden="hidden"`);
/// - an end tag closes the elements opened after its start tag, a stray one is
///   dropped and elements still open at the end are closed — so a raw `<div>`
///   and its `</div>` may sit in different HTML blocks around Markdown content;
/// - HTML's implied end tags are applied: an `<li>` closes the open item of its
///   list, `<dt>`/`<dd>`, `<tr>`, `<td>`/`<th>` and `<option>` likewise within
///   their container, and a `<p>` or other block start closes an open paragraph —
///   along with any element still open inside the closed one;
/// - HTML named character references become numeric ones (XML predefines only
///   five), and a bare or unknown `&` or `<` is escaped;
/// - the content of `<script>` and `<style>` is escaped, comments are kept with
///   any `--` inside split, and doctype declarations and processing
///   instructions are dropped.
enum XHTMLRepair {
	static func repair(_ html: String) -> String {
		var repairer = Repairer(input: Array(html.unicodeScalars))
		repairer.run()
		return repairer.output
	}
}

private struct Repairer {
	let input: [Unicode.Scalar]
	var index = 0
	var output = ""
	/// Elements opened and not yet closed, innermost last, as written.
	var open: [String] = []
	/// The namespace prefixes each element in `open` declares.
	var declaredPrefixes: [Set<String>] = []

	init(input: [Unicode.Scalar]) {
		self.input = input
	}

	private static let voidElements: Set<String> = [
		"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"
	]
	private static let foreignRoots: Set<String> = ["svg", "math"]
	private static let foreignNamespaces = ["svg": "http://www.w3.org/2000/svg", "math": "http://www.w3.org/1998/Math/MathML"]
	private static let xlinkNamespace = "http://www.w3.org/1999/xlink"
	/// Prefixes usable without a declaration in the fragment: `xml` and `xmlns`
	/// are built in, and EPUB content documents declare `epub` on their root.
	private static let predeclaredPrefixes: Set<String> = ["xml", "xmlns", "epub"]
	/// Start tags that close an open paragraph.
	private static let closesParagraph: Set<String> = [
		"address", "article", "aside", "blockquote", "details", "dialog", "div", "dl", "fieldset", "figcaption", "figure",
		"footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr", "main", "menu", "nav", "ol", "p",
		"pre", "section", "table", "ul"
	]
	/// For a start tag, the open elements it implicitly ends and the containers
	/// the search for one stops at.
	private static func impliedEnd(of name: String) -> (targets: Set<String>, boundaries: Set<String>)? {
		switch name {
		case "li": return (["li"], ["ul", "ol", "menu", "table"])
		case "dt", "dd": return (["dt", "dd"], ["dl", "table"])
		case "tr": return (["tr"], ["table", "thead", "tbody", "tfoot"])
		case "td", "th": return (["td", "th"], ["tr", "table"])
		case "option": return (["option"], ["select", "datalist", "optgroup"])
		case _ where closesParagraph.contains(name):
			return (["p"], ["button", "caption", "object", "table", "td", "th", "template"])
		default: return nil
		}
	}
	private static let rawTextElements: Set<String> = ["script", "style"]

	mutating func run() {
		while index < input.count {
			let scalar = input[index]
			switch scalar {
			case "<":
				markup()
			case "&":
				let (text, next) = Self.reference(in: input, at: index)
				output += text
				index = next
			case ">":
				output += "&gt;"
				index += 1
			default:
				if Self.isXMLCharacter(scalar) { output.unicodeScalars.append(scalar) }
				index += 1
			}
		}
		while !open.isEmpty { output += "</\(popOpen())>" }
	}

	private mutating func popOpen() -> String {
		declaredPrefixes.removeLast()
		return open.removeLast()
	}

	// MARK: - Markup

	private mutating func markup() {
		if starts(with: "<!--", at: index) {
			if comment() { return }
		} else if starts(with: "<![CDATA[", at: index), let end = find("]]>", from: index + 9) {
			output += String(String.UnicodeScalarView(input[index..<end + 3]))
			index = end + 3
			return
		} else if starts(with: "</", at: index) {
			if endTag() { return }
		} else if index + 1 < input.count, Self.isNameStart(input[index + 1]) {
			if startTag() { return }
		} else if starts(with: "<!", at: index) || starts(with: "<?", at: index), let end = find(">", from: index) {
			index = end + 1
			return
		}
		output += "&lt;"
		index += 1
	}

	private mutating func comment() -> Bool {
		guard let end = find("-->", from: index + 4) else { return false }
		var body = String(String.UnicodeScalarView(input[index + 4..<end]))
		while body.contains("--") { body = body.replacingOccurrences(of: "--", with: "- -") }
		if body.hasSuffix("-") { body += " " }
		output += "<!--\(body)-->"
		index = end + 3
		return true
	}

	private mutating func endTag() -> Bool {
		var position = index + 2
		let name = readName(at: &position)
		guard !name.isEmpty, let end = find(">", from: position) else { return false }
		index = end + 1
		let lowered = name.lowercased()
		guard let match = open.lastIndex(where: { $0.lowercased() == lowered }) else { return true }
		while open.count > match { output += "</\(popOpen())>" }
		return true
	}

	private mutating func startTag() -> Bool {
		var position = index + 1
		var name = readName(at: &position)
		let inForeign = open.contains { Self.foreignRoots.contains($0.lowercased()) }
		if !inForeign { name = name.lowercased() }
		var attributes: [(name: String, value: String?)] = []
		var selfClosing = false
		while true {
			while position < input.count, input[position].properties.isWhitespace { position += 1 }
			guard position < input.count else { return false }
			if input[position] == ">" { position += 1; break }
			if starts(with: "/>", at: position) { selfClosing = true; position += 2; break }
			let attributeStart = position
			while position < input.count, !Self.endsAttributeName(input[position]) { position += 1 }
			if position == attributeStart { position += 1; continue }
			let attributeName = String(String.UnicodeScalarView(input[attributeStart..<position]))
			while position < input.count, input[position].properties.isWhitespace { position += 1 }
			guard position < input.count, input[position] == "=" else {
				attributes.append((attributeName, nil))
				continue
			}
			position += 1
			while position < input.count, input[position].properties.isWhitespace { position += 1 }
			guard position < input.count else { return false }
			let quote = input[position]
			if quote == "\"" || quote == "'" {
				guard let close = input[(position + 1)...].firstIndex(of: quote) else { return false }
				attributes.append((attributeName, String(String.UnicodeScalarView(input[position + 1..<close]))))
				position = close + 1
			} else {
				let valueStart = position
				while position < input.count, !input[position].properties.isWhitespace, input[position] != ">" { position += 1 }
				attributes.append((attributeName, String(String.UnicodeScalarView(input[valueStart..<position]))))
			}
		}
		index = position

		let lowered = name.lowercased()
		let keepsCase = inForeign || Self.foreignRoots.contains(lowered)
		var seen = Set<String>()
		attributes = attributes.compactMap { attribute in
			guard Self.isXMLName(attribute.name) else { return nil }
			let attributeName = keepsCase ? attribute.name : attribute.name.lowercased()
			return seen.insert(attribute.name.lowercased()).inserted ? (name: attributeName, value: attribute.value) : nil
		}
		let declared = Set(attributes.compactMap { Self.prefix(of: $0.name) == "xmlns" ? String($0.name.dropFirst(6)) : nil })
		let inScope = declaredPrefixes.reduce(Self.predeclaredPrefixes.union(declared)) { $0.union($1) }
		// An element in an undeclared namespace has no meaning here; keep its content.
		if let prefix = Self.prefix(of: name), !inScope.contains(prefix) { return true }

		if !inForeign, let implied = Self.impliedEnd(of: lowered) {
			closeImplied(implied.targets, within: implied.boundaries)
		}
		output += "<\(name)"
		if !inForeign, let namespace = Self.foreignNamespaces[lowered], !attributes.contains(where: { $0.name == "xmlns" }) {
			output += " xmlns=\"\(namespace)\""
		}
		var addedXlink = false
		for attribute in attributes {
			if let prefix = Self.prefix(of: attribute.name), !inScope.contains(prefix) {
				guard prefix == "xlink" else { continue }
				if !addedXlink { output += " xmlns:xlink=\"\(Self.xlinkNamespace)\"" }
				addedXlink = true
			}
			output += " \(attribute.name)=\"\(attributeValue(attribute.value ?? attribute.name))\""
		}
		if selfClosing || Self.voidElements.contains(lowered) {
			output += " />"
			return true
		}
		output += ">"
		open.append(name)
		declaredPrefixes.append(addedXlink ? declared.union(["xlink"]) : declared)
		if Self.rawTextElements.contains(lowered) { rawText(until: lowered) }
		return true
	}

	/// Closes the innermost open element named in `targets`, and everything open
	/// inside it, unless one of `boundaries` is reached first.
	private mutating func closeImplied(_ targets: Set<String>, within boundaries: Set<String>) {
		for position in open.indices.reversed() {
			let name = open[position].lowercased()
			if targets.contains(name) {
				while open.count > position { output += "</\(popOpen())>" }
				return
			}
			if boundaries.contains(name) { return }
		}
	}

	/// Escapes the content of a `<script>` or `<style>` up to its end tag.
	private mutating func rawText(until name: String) {
		while index < input.count {
			if starts(with: "</", at: index) {
				var position = index + 2
				if readName(at: &position).lowercased() == name { return }
			}
			let scalar = input[index]
			switch scalar {
			case "&": output += "&amp;"
			case "<": output += "&lt;"
			case ">": output += "&gt;"
			default: if Self.isXMLCharacter(scalar) { output.unicodeScalars.append(scalar) }
			}
			index += 1
		}
	}

	private func attributeValue(_ value: String) -> String {
		let scalars = Array(value.unicodeScalars)
		var result = ""
		var position = 0
		while position < scalars.count {
			let scalar = scalars[position]
			switch scalar {
			case "&":
				let (text, next) = Self.reference(in: scalars, at: position)
				result += text
				position = next
				continue
			case "<": result += "&lt;"
			case ">": result += "&gt;"
			case "\"": result += "&quot;"
			default: if Self.isXMLCharacter(scalar) { result.unicodeScalars.append(scalar) }
			}
			position += 1
		}
		return result
	}

	// MARK: - Scanning

	private func starts(with prefix: String, at position: Int) -> Bool {
		var offset = position
		for scalar in prefix.unicodeScalars {
			guard offset < input.count, input[offset].properties.lowercaseMapping == String(scalar).lowercased() else { return false }
			offset += 1
		}
		return true
	}

	private func find(_ needle: String, from position: Int) -> Int? {
		var offset = position
		while offset < input.count {
			if starts(with: needle, at: offset) { return offset }
			offset += 1
		}
		return nil
	}

	private func readName(at position: inout Int) -> String {
		let start = position
		guard position < input.count, Self.isNameStart(input[position]) else { return "" }
		while position < input.count, Self.isNameCharacter(input[position]) { position += 1 }
		return String(String.UnicodeScalarView(input[start..<position]))
	}

	private static func isNameStart(_ scalar: Unicode.Scalar) -> Bool {
		scalar.isASCII && scalar.properties.isAlphabetic
	}

	private static func isNameCharacter(_ scalar: Unicode.Scalar) -> Bool {
		scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil || "-_:.".unicodeScalars.contains(scalar))
	}

	private static func endsAttributeName(_ scalar: Unicode.Scalar) -> Bool {
		scalar.properties.isWhitespace || "/>=\"'<".unicodeScalars.contains(scalar)
	}

	/// The namespace prefix of a qualified name, `nil` for an unprefixed one.
	private static func prefix(of name: String) -> String? {
		guard let colon = name.firstIndex(of: ":") else { return nil }
		return String(name[..<colon])
	}

	private static func isXMLName(_ name: String) -> Bool {
		guard let first = name.unicodeScalars.first, isNameStart(first) || first == "_" || first == ":" else { return false }
		return name.unicodeScalars.allSatisfy(isNameCharacter)
	}

	private static func isXMLCharacter(_ scalar: Unicode.Scalar) -> Bool {
		switch scalar.value {
		case 0x9, 0xA, 0xD, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: return true
		default: return false
		}
	}

	// MARK: - Character references

	/// The XML for the `&` at `position` and the index after what it consumed: a
	/// valid character reference stays, a known HTML name becomes numeric, and
	/// anything else escapes the ampersand.
	private static func reference(in scalars: [Unicode.Scalar], at position: Int) -> (String, Int) {
		var offset = position + 1
		var body = ""
		while offset < scalars.count, scalars[offset].isASCII,
		      scalars[offset].properties.isAlphabetic || scalars[offset].properties.numericType != nil || scalars[offset] == "#" {
			body.unicodeScalars.append(scalars[offset])
			offset += 1
		}
		guard offset < scalars.count, scalars[offset] == ";", !body.isEmpty else { return ("&amp;", position + 1) }
		let next = offset + 1
		if body.hasPrefix("#") {
			let digits = body.dropFirst()
			let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
			guard let value, let scalar = Unicode.Scalar(value), isXMLCharacter(scalar) else { return ("&amp;", position + 1) }
			return ("&#\(value);", next)
		}
		if ["amp", "lt", "gt", "quot", "apos"].contains(body) { return ("&\(body);", next) }
		guard let value = namedReferences[body] else { return ("&amp;", position + 1) }
		return ("&#\(value);", next)
	}

	/// HTML's Latin-1, typographic, arrow, mathematical and Greek named references.
	private static let namedReferences: [String: UInt32] = {
		var table: [String: UInt32] = [:]
		let latin1 = """
			nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 \
			acute micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde \
			Auml Aring AElig Ccedil Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc \
			Otilde Ouml times Oslash Ugrave Uacute Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml \
			aring aelig ccedil egrave eacute ecirc euml igrave iacute icirc iuml eth ntilde ograve oacute ocirc \
			otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml
			"""
		for (offset, name) in latin1.split(separator: " ").enumerated() { table[String(name)] = 160 + UInt32(offset) }
		let greek = "Alpha Beta Gamma Delta Epsilon Zeta Eta Theta Iota Kappa Lambda Mu Nu Xi Omicron Pi Rho - Sigma Tau Upsilon Phi Chi Psi Omega"
		for (offset, name) in greek.split(separator: " ").enumerated() where name != "-" {
			table[String(name)] = 913 + UInt32(offset)
			table[String(name).lowercased()] = 945 + UInt32(offset)
		}
		table["sigmaf"] = 962
		let others: [String: UInt32] = [
			"OElig": 338, "oelig": 339, "Scaron": 352, "scaron": 353, "Yuml": 376, "fnof": 402, "circ": 710, "tilde": 732,
			"ensp": 8194, "emsp": 8195, "thinsp": 8201, "zwnj": 8204, "zwj": 8205, "lrm": 8206, "rlm": 8207,
			"ndash": 8211, "mdash": 8212, "lsquo": 8216, "rsquo": 8217, "sbquo": 8218, "ldquo": 8220, "rdquo": 8221,
			"bdquo": 8222, "dagger": 8224, "Dagger": 8225, "bull": 8226, "hellip": 8230, "permil": 8240, "prime": 8242,
			"Prime": 8243, "lsaquo": 8249, "rsaquo": 8250, "oline": 8254, "frasl": 8260, "euro": 8364, "trade": 8482,
			"larr": 8592, "uarr": 8593, "rarr": 8594, "darr": 8595, "harr": 8596, "lArr": 8656, "rArr": 8658, "hArr": 8660,
			"part": 8706, "nabla": 8711, "isin": 8712, "prod": 8719, "sum": 8721, "minus": 8722, "radic": 8730,
			"infin": 8734, "asymp": 8776, "ne": 8800, "le": 8804, "ge": 8805
		]
		table.merge(others) { current, _ in current }
		return table
	}()
}
