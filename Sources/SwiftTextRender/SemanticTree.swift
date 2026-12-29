import Foundation
import SwiftTextPDFWriter

/// Render-lifetime identities: layout may replace lines, but never these boxes.
final class SemanticTree {
	final class Node {
		let tag: String
		var language: String?
		var alternative: String?
		var attributes: PDFDictionary?
		/// The target of a `Link`.
		var href: String?
		var place = Place(position: 0)
		var isImplicit = false
		var children: [Node] = []
		init(_ tag: String, language: String?) {
			self.tag = tag
			self.language = language
		}
	}

	/// Where something comes among its parent's children in reading order. MCIDs
	/// are allocated in painting order, which differs: right-to-left lines are
	/// painted from their left end, and notes at the foot of the page.
	struct Place: Comparable {
		/// The position of a box in the source.
		var position: Int
		/// Whether it was moved there, to follow what has that position.
		var isInserted = false
		/// The place in reading order of a piece of the text at that position.
		var ordinal = 0

		static func < (lhs: Place, rhs: Place) -> Bool {
			if lhs.position != rhs.position { return lhs.position < rhs.position }
			if lhs.isInserted != rhs.isInserted { return rhs.isInserted }
			return lhs.ordinal < rhs.ordinal
		}
	}

	struct Sequence {
		let node: Node
		let place: Place
	}

	/// What the box being visited is to the table around it. Only the boxes
	/// table layout places take part in the grid.
	private enum TableContext {
		case none, table, row
	}

	/// A link on the page: one in a table has an element in each cell it covers.
	private struct LinkKey: Hashable {
		let anchor: ObjectIdentifier
		let cell: ObjectIdentifier?
	}

	/// What a box's descendants inherit from its ancestors.
	private struct Context {
		var link: (anchor: StyledElement, node: Node)?
		var table = TableContext.none
		var cell: ObjectIdentifier?
	}

	private(set) var positions: [ObjectIdentifier: Int] = [:]
	private var nextPosition = 1
	/// Fragments painted so far, counted in reading order across all pages.
	private var paintedFragments = 0
	private var links: [LinkKey: Node] = [:]
	private var spans: [ObjectIdentifier: (rows: Int, columns: Int)] = [:]
	private(set) var linkOwners: [ObjectIdentifier: Node] = [:]
	var annotations: [(page: PDFDictionary, annotation: PDFDictionary, node: Node)] = []
	let root: Node
	private(set) var owners: [ObjectIdentifier: Node] = [:]
	private(set) var labels: [ObjectIdentifier: Node] = [:]
	/// The outermost node made for a note definition, and the node it is under.
	private var definitions: [ObjectIdentifier: (node: Node, parent: Node)] = [:]

	init(box: BlockBox, language: String?) {
		root = Node("Document", language: language?.trimmingCharacters(in: .whitespacesAndNewlines))
		visit(box, parent: root, context: Context())
	}

	/// Number the fragments of a line about to be painted, following on from the
	/// line before. Returns the ordinal of its first fragment; a list marker, which
	/// has a position of its own, comes just before that.
	func reserveOrdinals(for line: LineBox) -> Int {
		defer { paintedFragments += (line.fragments.map(\.logicalIndex).max() ?? -1) + 1 }
		return paintedFragments
	}

	// MARK: - Building

	private func append(_ tag: String, box: Box, to parent: Node) -> Node {
		append(tag, to: parent, language: box.style.language ?? parent.language)
	}

	/// An explicit language context may be nil; never infer it from a split descendant.
	private func append(_ tag: String, to parent: Node, language: String?) -> Node {
		let node = Node(tag, language: language)
		node.place = Place(position: nextPosition)
		nextPosition += 1
		parent.children.append(node)
		return node
	}

	private func visit(_ box: Box, parent: Node, context inherited: Context) {
		if let inline = box as? InlineBox, let atomic = inline.atomicBlock {
			visit(atomic, parent: parent, context: inherited)
			return
		}
		var context = inherited
		let owner: Node
		if let tablePart = visitTablePart(box, parent: parent, context: &context) {
			owner = tablePart
			linkOwners[ObjectIdentifier(box)] = context.link?.node
		} else {
			let container = enclosingLink(of: box, parent: parent, context: &context)
			linkOwners[ObjectIdentifier(box)] = context.link?.node
			owner = visitContent(box, container: container)
		}
		owners[ObjectIdentifier(box)] = owner
		positions[ObjectIdentifier(box)] = nextPosition
		nextPosition += 1
		let children = (box as? BlockBox)?.children ?? (box as? InlineBox)?.children ?? []
		for child in children { visit(child, parent: owner, context: context) }
	}

	/// The node for a box table layout places, by its display type rather than
	/// its HTML name, or nil for any other box.
	private func visitTablePart(_ box: Box, parent: Node, context: inout Context) -> Node? {
		guard let block = box as? BlockBox, block.image == nil else { return nil }
		switch (context.table, block.style.display) {
		case (_, .table):
			let container = enclosingLink(of: box, parent: parent, context: &context)
			context.table = .table
			let grid = LayoutEngine.tableGrid(for: block)
			for placement in grid.placements {
				spans[ObjectIdentifier(placement.cell)] = (min(placement.rowspan, grid.rows.count - placement.row), placement.colspan)
			}
			return append("Table", box: box, to: container)
		case (.table, .tableRow):
			context.table = .row
			return append("TR", box: box, to: parent)
		case (.table, .tableHeaderGroup) where parent.tag == "Table":
			return append("THead", box: box, to: parent)
		case (.table, .tableRowGroup) where parent.tag == "Table":
			return append("TBody", box: box, to: parent)
		case (.table, .tableFooterGroup) where parent.tag == "Table":
			return append("TFoot", box: box, to: parent)
		case (.table, .tableCaption):
			context.table = .none
			context.cell = ObjectIdentifier(box)
			return enclosingLink(of: box, parent: append("Caption", box: box, to: parent), context: &context)
		case (.table, _):
			return parent // Layout looks for rows through any other box.
		case (.row, _):
			context.table = .none
			context.cell = ObjectIdentifier(box)
			let isHeader = Self.isHeaderCell(block)
			let cell = append(isHeader ? "TH" : "TD", box: box, to: parent)
			cell.attributes = cellAttributes(of: block, isHeader: isHeader)
			// A link around the row or its group can only start inside the cell.
			return enclosingLink(of: box, parent: cell, context: &context)
		case (.none, _):
			return nil
		}
	}

	/// Whether a cell is a `<th>`, or the anonymous cell around ones that are not
	/// displayed as cells.
	private static func isHeaderCell(_ cell: BlockBox) -> Bool {
		if let element = cell.element { return element.localName == "th" }
		return !cell.children.isEmpty && cell.children.allSatisfy { $0.element?.localName == "th" }
	}

	private func cellAttributes(of cell: BlockBox, isHeader: Bool) -> PDFDictionary? {
		let attributes = PDFDictionary([("O", PDFName("Table"))])
		if let span = spans[ObjectIdentifier(cell)] {
			if span.rows > 1 { attributes["RowSpan"] = span.rows }
			if span.columns > 1 { attributes["ColSpan"] = span.columns }
		}
		if isHeader {
			switch (cell.element ?? cell.children.first?.element)?.attributeValue("scope")?.lowercased() {
			case "row", "rowgroup": attributes["Scope"] = PDFName("Row")
			case "col", "colgroup": attributes["Scope"] = PDFName("Column")
			default: break
			}
		}
		return attributes.keys.count > 1 ? attributes : nil
	}

	/// The node a box's content goes in: a new or continued `Link` when an anchor
	/// is around it, else `parent`.
	private func enclosingLink(of box: Box, parent: Node, context: inout Context) -> Node {
		// DOM ancestry survives CSS splitting an inline link around block content.
		var source = box.element
		while let element = source {
			if element.localName == "a", let href = element.attributeValue("href") {
				if context.link?.anchor === element { return parent }
				let key = LinkKey(anchor: ObjectIdentifier(element), cell: context.cell)
				let link = links[key] ?? append("Link", to: parent, language: element.computedStyle.language ?? parent.language)
				link.href = href
				links[key] = link
				context.link = (element, link)
				return link
			}
			source = element.parent
		}
		return parent
	}

	private func visitContent(_ box: Box, container outer: Node) -> Node {
		let name = box.element?.localName
		var container = outer
		// A list item keeps its place in the list; `placeNotes` wraps one it moves.
		if box is BlockBox, FootnoteSet.isDefinition(box) {
			if name != "li" || outer.tag != "L" { container = append("Note", box: box, to: outer) }
			definitions[ObjectIdentifier(box)] = (container, outer)
		}
		if (box as? BlockBox)?.image != nil || (box as? InlineBox)?.image != nil {
			let figure = append("Figure", box: box, to: container)
			figure.alternative = box.element?.attributeValue("alt")
			return figure
		}
		switch name {
		case "ul", "ol", "menu", "dir":
			return append("L", box: box, to: container)
		case "li" where container.tag == "L":
			let item = append("LI", box: box, to: container)
			if let definition = definitions[ObjectIdentifier(box)] { definitions[ObjectIdentifier(box)] = (item, definition.parent) }
			if let block = box as? BlockBox, block.marker != nil { labels[ObjectIdentifier(box)] = append("Lbl", box: box, to: item) }
			return append("LBody", box: box, to: item)
		case let name? where ["h1", "h2", "h3", "h4", "h5", "h6"].contains(name):
			return append(name.uppercased(), box: box, to: container)
		case "p":
			return append("P", box: box, to: container)
		default:
			var owner = container
			if !(box is BlockBox), box.style.language != nil, box.style.language != container.language {
				owner = append("Span", box: box, to: container)
			}
			if let block = box as? BlockBox, block.establishesInlineContext,
			   !["P", "H1", "H2", "H3", "H4", "H5", "H6"].contains(container.tag) {
				owner = append("P", box: box, to: container)
				owner.isImplicit = true
			}
			return owner
		}
	}

	// MARK: - Notes

	/// Move the notes set at the foot of the page to where they are read: right
	/// after their first reference on the page. Call it once everything is
	/// painted: a reference layout leaves out, such as one in a table caption, has
	/// no annotation, and the note belongs with one a reader finds. A note another
	/// note refers to goes inside that one, as `FootnoteSet` places it with that
	/// one on the page. A note no painted text reaches keeps its place in the
	/// source.
	func placeNotes(_ footnotes: FootnoteSet) {
		var pending: [String: Node] = [:]
		for note in footnotes.notes {
			guard let definition = definitions[ObjectIdentifier(note.box)] else { continue }
			var node = definition.node
			if node.tag == "LI" {
				// An item needs a list around it wherever it goes.
				let list = Node("L", language: node.language)
				list.children = [node]
				let wrapper = Node("Note", language: node.language)
				wrapper.children = [list]
				wrapper.place = node.place
				definition.parent.children = definition.parent.children.map { $0 === node ? wrapper : $0 }
				node = wrapper
			}
			pending[note.id] = node
		}
		let notes = Set(pending.values.map(ObjectIdentifier.init))
		let paintedLinks = Set(annotations.map { ObjectIdentifier($0.node) })

		/// The first reference in `node` to a note still to be placed, with its parent.
		func placeReferences(in node: Node) {
			for child in node.children where !notes.contains(ObjectIdentifier(child)) {
				placeReferences(in: child)
				guard paintedLinks.contains(ObjectIdentifier(child)), let href = child.href,
				      let id = FootnoteSet.noteID(inHref: href, baseURL: footnotes.baseURL),
				      let note = pending.removeValue(forKey: id) else { continue }
				move(note, to: node, after: child)
				placeReferences(in: note)
			}
		}
		func move(_ note: Node, to parent: Node, after link: Node) {
			remove(note, from: root)
			// Unknown stays unknown under a parent whose language is known.
			if note.language == nil, parent.language != nil { note.language = "" }
			note.place = Place(position: link.place.position, isInserted: true)
			let index = parent.children.firstIndex { $0 === link } ?? parent.children.count - 1
			parent.children.insert(note, at: index + 1)
		}
		placeReferences(in: root)
		for note in footnotes.notes {
			if let node = pending.removeValue(forKey: note.id) { placeReferences(in: node) }
		}
	}

	@discardableResult
	private func remove(_ node: Node, from parent: Node) -> Bool {
		if let index = parent.children.firstIndex(where: { $0 === node }) {
			parent.children.remove(at: index)
			return true
		}
		return parent.children.contains { remove(node, from: $0) }
	}

	// MARK: - Writing

	/// The nodes to write: those with content, and the empty rows and cells of a
	/// table that has some, without which its columns would not line up.
	private func liveNodes(used: Set<ObjectIdentifier>) -> Set<ObjectIdentifier> {
		var live: Set<ObjectIdentifier> = [ObjectIdentifier(root)]
		func keepGrid(_ node: Node) {
			for child in node.children where ["THead", "TBody", "TFoot", "TR", "TH", "TD"].contains(child.tag) {
				let isCell = child.tag == "TH" || child.tag == "TD"
				if !isCell, child.children.isEmpty { continue } // no cells to keep in line
				live.insert(ObjectIdentifier(child))
				keepGrid(child)
			}
		}
		func visit(_ node: Node) -> Bool {
			var isLive = used.contains(ObjectIdentifier(node))
			for child in node.children where visit(child) { isLive = true }
			guard isLive else { return false }
			live.insert(ObjectIdentifier(node))
			if node.tag == "Table" { keepGrid(node) }
			return true
		}
		_ = visit(root)
		return live
	}

	/// Create children in reading order, then replay sequences in page emission
	/// order. MCID allocation is independent of tree traversal, including when a
	/// descendant line carries an ancestor's marker or decorations split text.
	///
	/// - Parameter isCovered: Whether everything on the pages is marked as content
	///   or artifact. The document is declared tagged only if it is and every
	///   sequence and annotation has found its element here.
	func materialize(in pdf: PDF, pages: [(PDFDictionary, [Sequence])], isCovered: Bool) {
		let used = Set(pages.flatMap { $0.1 }.map { ObjectIdentifier($0.node) } + annotations.map { ObjectIdentifier($0.node) })
		// An inline context containing only semantic atomic children needs no
		// paragraph wrapper of its own. Preserve those children's reading order.
		func prune(_ node: Node) {
			for child in node.children { prune(child) }
			node.children = node.children.flatMap { child in
				child.isImplicit && !used.contains(ObjectIdentifier(child)) ? child.children : [child]
			}
		}
		prune(root)
		let live = liveNodes(used: used)
		var elements: [ObjectIdentifier: PDFStructureElement] = [:]
		var orderedKids: [ObjectIdentifier: [(place: Place, kid: PDFValue)]] = [:]
		var isComplete = isCovered
		func create(_ node: Node, parent: PDFStructureElement?, language: String?) {
			guard live.contains(ObjectIdentifier(node)) else { return }
			let element = pdf.addStructureElement(node.tag, parent: parent)
			elements[ObjectIdentifier(node)] = element
			if let attributes = node.attributes { element.dictionary["A"] = attributes }
			if let alternative = node.alternative { element.dictionary["Alt"] = PDFString(alternative) }
			// An empty string explicitly means unknown language and must override inheritance.
			if let own = node.language, own != language { element.dictionary["Lang"] = PDFString(own) }
			for child in node.children {
				create(child, parent: element, language: node.language)
				if let childElement = elements[ObjectIdentifier(child)] {
					orderedKids[ObjectIdentifier(node), default: []].append((child.place, childElement.dictionary.reference))
				}
			}
		}
		create(root, parent: nil, language: root.language)
		/// The element for a node. Content whose node is not in the tree goes to the
		/// document, so the MCIDs after it stay right.
		func owner(of node: Node) -> (node: Node, element: PDFStructureElement)? {
			if let element = elements[ObjectIdentifier(node)] { return (node, element) }
			isComplete = false
			return elements[ObjectIdentifier(root)].map { (root, $0) }
		}
		for (page, sequences) in pages {
			for (index, sequence) in sequences.enumerated() {
				guard let (node, element) = owner(of: sequence.node) else { continue }
				if pdf.addMarkedContent(to: element, on: page) != index { isComplete = false }
				if let kids = element.dictionary["K"] as? PDFArray, let mcr = kids.elements.last {
					orderedKids[ObjectIdentifier(node), default: []].append((sequence.place, mcr))
				}
			}
		}
		for entry in annotations {
			guard let (node, element) = owner(of: entry.node) else { continue }
			pdf.addAnnotation(entry.annotation, to: element, on: entry.page)
			if let kids = element.dictionary["K"] as? PDFArray, let objr = kids.elements.last {
				orderedKids[ObjectIdentifier(node), default: []].append((Place(position: Int.max), objr))
			}
		}
		// Keep the writer's MCRs and references intact, ordering mixed content by
		// place rather than by allocation time. What shares a place keeps the
		// order it was painted in, such as an image cut by a page break.
		for (key, entries) in orderedKids {
			if let kids = elements[key]?.dictionary["K"] as? PDFArray {
				kids.elements = entries.enumerated()
					.sorted { ($0.element.place, $0.offset) < ($1.element.place, $1.offset) }
					.map(\.element.kid)
			}
		}
		if isComplete { pdf.catalog["MarkInfo"] = PDFDictionary([("Marked", "true")]) }
	}
}
