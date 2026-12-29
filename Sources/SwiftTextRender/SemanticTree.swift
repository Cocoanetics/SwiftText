import Foundation
import SwiftTextPDFWriter

/// Render-lifetime identities: layout may replace lines, but never these boxes.
final class SemanticTree {
	final class Node {
		let tag: String
		let language: String?
		var children: [Node] = []
		init(_ tag: String, language: String?) {
			self.tag = tag
			self.language = language
		}
	}

	let root: Node
	private(set) var owners: [ObjectIdentifier: Node] = [:]
	private(set) var labels: [ObjectIdentifier: Node] = [:]

	init(box: BlockBox, language: String?) {
		root = Node("Document", language: language?.trimmingCharacters(in: .whitespacesAndNewlines))
		visit(box, parent: root)
	}

	private func append(_ tag: String, box: BlockBox, to parent: Node) -> Node {
		let node = Node(tag, language: box.style.language ?? parent.language)
		parent.children.append(node)
		return node
	}

	private func visit(_ box: BlockBox, parent: Node) {
		guard box.style.display != .table, box.image == nil else { return }
		let name = box.element?.localName
		var owner = parent
		switch name {
		case "ul", "ol": owner = append("L", box: box, to: parent)
		case "li" where parent.tag == "L":
			let item = append("LI", box: box, to: parent)
			if box.marker != nil { labels[ObjectIdentifier(box)] = append("Lbl", box: box, to: item) }
			owner = append("LBody", box: box, to: item)
		case let name? where ["h1", "h2", "h3", "h4", "h5", "h6"].contains(name):
			owner = append(name.uppercased(), box: box, to: parent)
		case "p": owner = append("P", box: box, to: parent)
		default:
			if box.establishesInlineContext {
				owner = append("P", box: box, to: parent)
			}
		}
		owners[ObjectIdentifier(box)] = owner
		for child in box.children {
			if let block = child as? BlockBox { visit(block, parent: owner) }
		}
	}

	/// Create children in reading order, then replay sequences in page emission
	/// order. MCID allocation is independent of tree traversal, including when a
	/// descendant line carries an ancestor's marker or decorations split text.
	func materialize(in pdf: PDF, pages: [(PDFDictionary, [Node])]) {
		let used = Set(pages.flatMap { $0.1 }.map(ObjectIdentifier.init))
		var elements: [ObjectIdentifier: PDFStructureElement] = [:]
		func hasContent(_ node: Node) -> Bool {
			used.contains(ObjectIdentifier(node)) || node.children.contains(where: hasContent)
		}
		func create(_ node: Node, parent: PDFStructureElement?, language: String?) {
			guard hasContent(node) else { return }
			let element = pdf.addStructureElement(node.tag, parent: parent)
			elements[ObjectIdentifier(node)] = element
			// An empty string explicitly means unknown language and must override inheritance.
			if let own = node.language, own != language { element.dictionary["Lang"] = PDFString(own) }
			for child in node.children { create(child, parent: element, language: node.language) }
		}
		create(root, parent: nil, language: root.language)
		for (page, sequences) in pages {
			for node in sequences {
				if let element = elements[ObjectIdentifier(node)] { pdf.addMarkedContent(to: element, on: page) }
			}
		}
	}
}
