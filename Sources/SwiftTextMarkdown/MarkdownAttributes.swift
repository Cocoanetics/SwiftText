import Foundation
import Markdown

/// Pandoc attributes shared by the HTML, EPUB and editable-document renderers.
/// Only structural attributes and image dimensions are emitted as HTML; arbitrary
/// key/value pairs are consumed without enabling raw HTML or event handlers.
public struct MarkdownAttributes: Sendable {
	public var id: String?
	public var classes: [String] = []
	public var width: String?
	public var height: String?

	public var isUnlisted: Bool { classes.contains("unlisted") }

	/// Parses a complete `{#id .class width="35%"}` attribute list.
	public static func parse(_ text: String) -> Self? {
		guard text.hasPrefix("{"), text.hasSuffix("}") else { return nil }
		var rest = text.dropFirst().dropLast()[...]
		var result = Self()
		var found = false
		while !rest.isEmpty {
			rest = rest.drop(while: \.isWhitespace)
			if rest.isEmpty { break }
			let token = rest.prefix { !$0.isWhitespace && $0 != "=" }
			guard !token.isEmpty else { return nil }
			rest = rest.dropFirst(token.count)
			if rest.first == "=" {
				rest = rest.dropFirst()
				let value: String
				if let quote = rest.first, quote == "\"" || quote == "'" {
					rest = rest.dropFirst()
					guard let end = rest.firstIndex(of: quote) else { return nil }
					value = String(rest[..<end])
					rest = rest[rest.index(after: end)...]
					guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
				} else {
					let unquoted = rest.prefix { !$0.isWhitespace }
					guard !unquoted.isEmpty else { return nil }
					value = String(unquoted)
					rest = rest.dropFirst(unquoted.count)
				}
				switch token {
				case "id": result.id = value
				case "class": result.classes += value.split(whereSeparator: \.isWhitespace).map(String.init)
				case "width": result.width = value
				case "height": result.height = value
				default: break
				}
			} else {
				guard let prefix = token.first, prefix == "." || prefix == "#", token.count > 1,
				      !token.contains(where: { "{}<>\"'".contains($0) }) else { return nil }
				if prefix == "#" { result.id = String(token.dropFirst()) } else { result.classes.append(String(token.dropFirst())) }
			}
			found = true
		}
		return found ? result : nil
	}

	/// Splits a trailing attribute list from plain text. Inline code is handled by
	/// `heading(_:)`, which only examines the final text node of the heading.
	public static func splitTrailing(_ text: String) -> (text: String, attributes: Self?) {
		var trimmed = text
		while trimmed.last?.isWhitespace == true { trimmed.removeLast() }
		guard trimmed.hasSuffix("}"), let open = trimmed.lastIndex(of: "{"),
		      let attributes = parse(String(trimmed[open...])) else { return (text, nil) }
		var content = String(trimmed[..<open])
		while content.last?.isWhitespace == true { content.removeLast() }
		return (content, attributes)
	}

	/// The heading without its attribute suffix, with inline formatting intact.
	public static func heading(_ heading: Heading) -> (heading: Heading, attributes: Self?) {
		var children = coalescingText(in: heading)
		guard let last = children.last as? Text else { return (heading, nil) }
		if children.count > 1, children[children.count - 2] is Image {
			let image = imageSuffix(last.string)
			if image.attributes != nil, image.text.allSatisfy(\.isWhitespace) { return (heading, nil) }
		}
		let split = splitTrailing(last.string)
		guard split.attributes != nil else { return (heading, nil) }
		children[children.count - 1] = Text(split.text)
		return (heading.withUncheckedChildren(children) as? Heading ?? heading, split.attributes)
	}

	/// Visible heading text, omitting both heading and inline-image attributes.
	public static func headingPlainText(_ heading: Heading) -> String {
		var rewriter = AttributeRewriter(strippingAttributes: true)
		return swiftMarkdownPlainText(of: rewriter.visit(heading) ?? heading)
	}

	/// Splits attributes immediately following an image from the remaining text.
	public static func imageSuffix(_ text: String) -> (text: String, attributes: Self?) {
		guard text.hasPrefix("{") else { return (text, nil) }
		// A quoted value can contain a closing brace.
		var quote: Character?
		for index in text.indices.dropFirst() {
			let char = text[index]
			if char == quote { quote = nil } else if quote == nil, char == "\"" || char == "'" { quote = char } else if quote == nil, char == "}",
			          let attributes = parse(String(text[...index])) {
				return (String(text[text.index(after: index)...]), attributes)
			}
		}
		return (text, nil)
	}

	/// HTML attribute values, always escaped independently of raw-HTML policy.
	public var html: String { html(image: false) }

	/// The attributes of an `<img>`. The width is an inline style: HTML's `width`
	/// attribute reads `3cm` as 3 pixels, and any stylesheet rule overrides it.
	var imageHTML: String { html(image: true) }

	private func html(image: Bool) -> String {
		var pairs: [(String, String)] = []
		if let id { pairs.append(("id", id)) }
		if !classes.isEmpty { pairs.append(("class", classes.joined(separator: " "))) }
		if image {
			if let cssWidth = width.flatMap(MarkdownLength.imageWidthCSS) { pairs.append(("style", "width: \(cssWidth)")) }
		} else if let width { pairs.append(("width", width)) }
		if let height { pairs.append(("height", height)) }
		return pairs.map { key, value in
			let escaped = value.replacingOccurrences(of: "&", with: "&amp;")
				.replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
				.replacingOccurrences(of: ">", with: "&gt;")
			return " \(key)=\"\(escaped)\""
		}.joined()
	}

	/// Recognises fenced divs in parsed block containers. Code and raw HTML stay
	/// opaque. Editable formats may discard wrappers and consume inline attributes.
	public static func prepare(_ document: Document, strippingAttributes: Bool = false) -> Document {
		var rewriter = AttributeRewriter(strippingAttributes: strippingAttributes)
		return rewriter.visit(document) as? Document ?? document
	}

	/// A block of a prepared document as the editable formats write it: without its
	/// attributes and fenced-div wrappers, as `prepare(_:strippingAttributes: true)`.
	public static func stripping<Block: Markup>(_ block: Block) -> Block {
		var rewriter = AttributeRewriter(strippingAttributes: true)
		return rewriter.visit(block) as? Block ?? block
	}

	/// The attributes directly after an image that is alone in its paragraph.
	public static func soleImage(in paragraph: Paragraph) -> Self? {
		let children = coalescingText(in: paragraph)
		guard children.count == 2, children[0] is Image, let suffix = children[1] as? Text else { return nil }
		return imageSuffix(suffix.string).attributes
	}

	/// cmark may split unresolved brackets into adjacent text nodes.
	static func coalescingText(in markup: Markup) -> [Markup] {
		var children: [Markup] = []
		for child in markup.children {
			if let text = child as? Text, let previous = children.last as? Text {
				children[children.count - 1] = Text(previous.string + text.string)
			} else { children.append(child) }
		}
		return children
	}
}

private struct AttributeRewriter: MarkupRewriter {
	let strippingAttributes: Bool

	mutating func defaultVisit(_ markup: Markup) -> Markup? {
		let original = strippingAttributes ? MarkdownAttributes.coalescingText(in: markup) : Array(markup.children)
		var children = original.compactMap { visit($0) }
		if markup is BlockContainer {
			let blocks = FencedDivs.group(children.compactMap { $0 as? BlockMarkup })
			children = (strippingAttributes ? blocks.flatMap(FencedDivs.unwrapping) : blocks).map { $0 as Markup }
		} else if strippingAttributes, markup is InlineContainer {
			for index in children.indices.dropFirst() where children[index - 1] is Image {
				if let text = children[index] as? Text {
					children[index] = Text(MarkdownAttributes.imageSuffix(text.string).text)
				}
			}
			children.removeAll { ($0 as? Text)?.string.isEmpty == true }
		}
		return markup.withUncheckedChildren(children)
	}

	mutating func visitHeading(_ heading: Heading) -> Markup? {
		defaultVisit(strippingAttributes ? MarkdownAttributes.heading(heading).heading : heading)
	}
}

/// Fences can share a CommonMark paragraph with their content. Split only lines
/// containing a fence, then pair them within their block container. Unmatched
/// fences remain literal text, and nested fences form nested directives.
private enum FencedDivs {
	static let directiveName = "SwiftTextFencedDiv"

	static func unwrapping(_ block: BlockMarkup) -> [BlockMarkup] {
		guard let directive = block as? BlockDirective, MarkdownAttributes.fencedDiv(directive) != nil else { return [block] }
		return directive.children.compactMap { $0 as? BlockMarkup }.flatMap(unwrapping)
	}

	static func fence(_ block: BlockMarkup) -> String? {
		guard let paragraph = block as? Paragraph, paragraph.children.allSatisfy({ $0 is Text }) else { return nil }
		let text = paragraph.children.compactMap { ($0 as? Text)?.string }.joined().trimmingCharacters(in: .whitespaces)
		let colons = text.prefix { $0 == ":" }
		guard colons.count >= 3 else { return nil }
		let rest = text.dropFirst(colons.count).trimmingCharacters(in: .whitespaces)
		if rest.isEmpty { return "" }
		if MarkdownAttributes.parse(rest) != nil { return rest }
		if rest.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) { return "{.\(rest)}" }
		return nil
	}

	static func split(_ block: BlockMarkup) -> [BlockMarkup] {
		// CommonMark treats an unindented closing fence immediately after a list
		// item as a lazy continuation of that item. Move those trailing fences
		// back to the surrounding block container before pairing them.
		if block is ListItemContainer {
			var items = Array(block.children)
			if let last = items.last {
				var children: [Markup] = last.children.flatMap { child in
					guard let block = child as? BlockMarkup else { return [child] }
					return split(block).map { $0 as Markup }
				}
				var closers: [BlockMarkup] = []
				while let closing = children.last as? BlockMarkup, fence(closing) == "" {
					closers.insert(closing, at: 0)
					children.removeLast()
				}
				if !closers.isEmpty {
					items[items.count - 1] = last.withUncheckedChildren(children)
					if let list = block.withUncheckedChildren(items) as? BlockMarkup { return [list] + closers }
				}
			}
		}
		guard let paragraph = block as? Paragraph else { return [block] }
		var lines: [(inlines: [InlineMarkup], breakBefore: InlineMarkup?)] = [([], nil)]
		for child in paragraph.children {
			if child is SoftBreak || child is LineBreak {
				lines.append(([], child as? InlineMarkup))
			} else if let inline = child as? InlineMarkup { lines[lines.count - 1].inlines.append(inline) }
		}
		guard lines.contains(where: { fence(Paragraph($0.inlines)) != nil }) else { return [block] }
		var result: [BlockMarkup] = []
		var pending: [InlineMarkup] = []
		for line in lines {
			let paragraph = Paragraph(line.inlines)
			if fence(paragraph) != nil {
				if !pending.isEmpty { result.append(Paragraph(pending)); pending = [] }
				result.append(paragraph)
			} else {
				if !pending.isEmpty, let lineBreak = line.breakBefore { pending.append(lineBreak) }
				pending += line.inlines
			}
		}
		if !pending.isEmpty { result.append(Paragraph(pending)) }
		return result
	}

	static func group(_ blocks: [BlockMarkup]) -> [BlockMarkup] {
		let expanded = blocks.flatMap(split)
		var stack: [(attributes: String, opening: BlockMarkup, blocks: [BlockMarkup])] = []
		var result: [BlockMarkup] = []
		var matched = false
		for block in expanded {
			if let attributes = fence(block), !attributes.isEmpty {
				stack.append((attributes, block, []))
				continue
			}
			var next = block
			if fence(block) == "", let frame = stack.popLast() {
				matched = true
				next = BlockDirective(name: directiveName, argumentText: frame.attributes, children: frame.blocks)
			}
			if stack.isEmpty { result.append(next) } else { stack[stack.count - 1].blocks.append(next) }
		}
		while let frame = stack.popLast() {
			let literal = [frame.opening] + frame.blocks
			if stack.isEmpty { result += literal } else { stack[stack.count - 1].blocks += literal }
		}
		return matched ? result : blocks
	}
}

extension MarkdownAttributes {
	/// Attributes on the internal directive produced by `prepare(_:)`.
	public static func fencedDiv(_ directive: BlockDirective) -> Self? {
		guard directive.name == FencedDivs.directiveName else { return nil }
		return parse(directive.argumentText.segments.map(\.untrimmedText).joined(separator: "\n"))
	}
}
