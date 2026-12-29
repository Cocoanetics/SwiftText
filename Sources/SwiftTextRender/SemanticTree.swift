import Foundation
import SwiftTextPDFWriter

/// Render-lifetime identities: layout may replace lines, but never these boxes.
final class SemanticTree {
	final class Node {
		let tag: String
		let language: String?
		var order = 0
		var isImplicit = false
		var children: [Node] = []
		init(_ tag: String, language: String?) {
			self.tag = tag
			self.language = language
		}
	}

	struct Sequence {
		let node: Node
		let order: Int
	}

	private(set) var positions: [ObjectIdentifier: Int] = [:]
	private var nextPosition = 1
	let root: Node
	private(set) var owners: [ObjectIdentifier: Node] = [:]
	private(set) var labels: [ObjectIdentifier: Node] = [:]

	init(box: BlockBox, language: String?) {
		root = Node("Document", language: language?.trimmingCharacters(in: .whitespacesAndNewlines))
		visit(box, parent: root)
	}

	private func append(_ tag: String, box: Box, to parent: Node) -> Node {
		let node = Node(tag, language: box.style.language ?? parent.language)
		node.order = nextPosition
		nextPosition += 1
		parent.children.append(node)
		return node
	}

	private func visit(_ box: Box, parent: Node) {
		guard box.style.display != .table else { return }
		if let block = box as? BlockBox, block.image != nil { return }
		if let inline = box as? InlineBox, let atomic = inline.atomicBlock {
			visit(atomic, parent: parent)
			return
		}
		let name = box.element?.localName
		var owner = parent
		switch name {
		case "ul", "ol", "menu", "dir": owner = append("L", box: box, to: parent)
		case "li" where parent.tag == "L":
			let item = append("LI", box: box, to: parent)
			if let block = box as? BlockBox, block.marker != nil { labels[ObjectIdentifier(box)] = append("Lbl", box: box, to: item) }
			owner = append("LBody", box: box, to: item)
		case let name? where ["h1", "h2", "h3", "h4", "h5", "h6"].contains(name):
			owner = append(name.uppercased(), box: box, to: parent)
		case "p": owner = append("P", box: box, to: parent)
		default:
			if let block = box as? BlockBox, block.establishesInlineContext,
			   !["P", "H1", "H2", "H3", "H4", "H5", "H6"].contains(parent.tag) {
				owner = append("P", box: box, to: parent)
				owner.isImplicit = true
			}
		}
		owners[ObjectIdentifier(box)] = owner
		positions[ObjectIdentifier(box)] = nextPosition
		nextPosition += 1
		let children = (box as? BlockBox)?.children ?? (box as? InlineBox)?.children ?? []
		for child in children { visit(child, parent: owner) }
	}

	/// Create children in reading order, then replay sequences in page emission
	/// order. MCID allocation is independent of tree traversal, including when a
	/// descendant line carries an ancestor's marker or decorations split text.
	func materialize(in pdf: PDF, pages: [(PDFDictionary, [Sequence])]) {
		let used = Set(pages.flatMap { $0.1 }.map { ObjectIdentifier($0.node) })
		// An inline context containing only semantic atomic children needs no
		// paragraph wrapper of its own. Preserve those children's reading order.
		func prune(_ node: Node) {
			for child in node.children { prune(child) }
			node.children = node.children.flatMap { child in
				child.isImplicit && !used.contains(ObjectIdentifier(child)) ? child.children : [child]
			}
		}
		prune(root)
		var elements: [ObjectIdentifier: PDFStructureElement] = [:]
		var orderedKids: [ObjectIdentifier: [(Int, Int, PDFValue)]] = [:]
		func hasContent(_ node: Node) -> Bool {
			used.contains(ObjectIdentifier(node)) || node.children.contains(where: hasContent)
		}
		func create(_ node: Node, parent: PDFStructureElement?, language: String?) {
			guard hasContent(node) else { return }
			let element = pdf.addStructureElement(node.tag, parent: parent)
			elements[ObjectIdentifier(node)] = element
			// An empty string explicitly means unknown language and must override inheritance.
			if let own = node.language, own != language { element.dictionary["Lang"] = PDFString(own) }
			for child in node.children {
				create(child, parent: element, language: node.language)
				if let childElement = elements[ObjectIdentifier(child)] {
					orderedKids[ObjectIdentifier(node), default: []].append((child.order, 0, childElement.dictionary.reference))
				}
			}
		}
		create(root, parent: nil, language: root.language)
		for (page, sequences) in pages {
			for sequence in sequences {
				if let element = elements[ObjectIdentifier(sequence.node)] {
					pdf.addMarkedContent(to: element, on: page)
					if let kids = element.dictionary["K"] as? PDFArray, let mcr = kids.elements.last {
						let key = ObjectIdentifier(sequence.node)
						let index = orderedKids[key, default: []].count
						orderedKids[key, default: []].append((sequence.order, index, mcr))
					}
				}
			}
		}
		// Keep the writer's MCRs and references intact, ordering mixed content by
		// source position rather than by allocation time. Equal positions retain
		// page/sequence order for text split across lines and pages.
		for (key, entries) in orderedKids {
			if let kids = elements[key]?.dictionary["K"] as? PDFArray {
				kids.elements = entries.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { $0.2 }
			}
		}
	}
}
