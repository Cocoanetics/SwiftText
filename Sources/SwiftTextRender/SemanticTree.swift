import Foundation
import SwiftTextPDFWriter

/// Render-lifetime identities: layout may replace lines, but never these boxes.
final class SemanticTree {
	final class Node {
		let tag: String
		let language: String?
		var alternative: String?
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
	private var links: [ObjectIdentifier: Node] = [:]
	private(set) var linkOwners: [ObjectIdentifier: Node] = [:]
	var annotations: [(page: PDFDictionary, annotation: PDFDictionary, node: Node)] = []
	let root: Node
	private(set) var owners: [ObjectIdentifier: Node] = [:]
	private(set) var labels: [ObjectIdentifier: Node] = [:]

	init(box: BlockBox, language: String?) {
		root = Node("Document", language: language?.trimmingCharacters(in: .whitespacesAndNewlines))
		visit(box, parent: root)
	}

	private func append(_ tag: String, box: Box, to parent: Node) -> Node {
		append(tag, to: parent, language: box.style.language ?? parent.language)
	}

	/// An explicit language context may be nil; never infer it from a split descendant.
	private func append(_ tag: String, to parent: Node, language: String?) -> Node {
		let node = Node(tag, language: language)
		node.order = nextPosition
		nextPosition += 1
		parent.children.append(node)
		return node
	}

	private func visit(_ box: Box, parent: Node, link inheritedLink: Node? = nil) {
		guard box.style.display != .table else { return }
		if let inline = box as? InlineBox, let atomic = inline.atomicBlock {
			visit(atomic, parent: parent, link: inheritedLink)
			return
		}
		let name = box.element?.localName
		var owner = parent
		var activeLink = inheritedLink
		// DOM ancestry survives CSS splitting an inline link around block content.
		var source = box.element
		while let element = source {
			if element.localName == "a", element.attributeValue("href") != nil {
				let key = ObjectIdentifier(element)
				if let link = links[key] {
					if link !== inheritedLink { owner = link }
					activeLink = link
				} else {
					owner = append("Link", to: parent, language: element.computedStyle.language ?? parent.language)
					links[key] = owner
					activeLink = owner
				}
				break
			}
			source = element.parent
		}
		linkOwners[ObjectIdentifier(box)] = activeLink
		let container = owner
		let isImage = (box as? BlockBox)?.image != nil || (box as? InlineBox)?.image != nil
		switch name {
		case _ where isImage:
			owner = append("Figure", box: box, to: container)
			owner.alternative = box.element?.attributeValue("alt")
		case "ul", "ol", "menu", "dir": owner = append("L", box: box, to: container)
		case "li" where container.tag == "L":
			let item = append("LI", box: box, to: container)
			if let block = box as? BlockBox, block.marker != nil { labels[ObjectIdentifier(box)] = append("Lbl", box: box, to: item) }
			owner = append("LBody", box: box, to: item)
		case let name? where ["h1", "h2", "h3", "h4", "h5", "h6"].contains(name):
			owner = append(name.uppercased(), box: box, to: container)
		case "p": owner = append("P", box: box, to: container)
		default:
			if !(box is BlockBox), box.style.language != nil, box.style.language != container.language {
				owner = append("Span", box: box, to: container)
			}
			if let block = box as? BlockBox, block.establishesInlineContext,
			   !["P", "H1", "H2", "H3", "H4", "H5", "H6"].contains(container.tag) {
				owner = append("P", box: box, to: container)
				owner.isImplicit = true
			}
		}
		owners[ObjectIdentifier(box)] = owner
		positions[ObjectIdentifier(box)] = nextPosition
		nextPosition += 1
		let children = (box as? BlockBox)?.children ?? (box as? InlineBox)?.children ?? []
		for child in children { visit(child, parent: owner, link: activeLink) }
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
			if let alternative = node.alternative { element.dictionary["Alt"] = PDFString(alternative) }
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
		for entry in annotations {
			if let element = elements[ObjectIdentifier(entry.node)] {
				pdf.addAnnotation(entry.annotation, to: element, on: entry.page)
				if let kids = element.dictionary["K"] as? PDFArray, let objr = kids.elements.last {
					orderedKids[ObjectIdentifier(entry.node), default: []].append((Int.max, 0, objr))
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
