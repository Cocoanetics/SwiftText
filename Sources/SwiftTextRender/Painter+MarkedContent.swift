import SwiftTextPDFWriter

extension Painter {
	enum Marking: Equatable {
		case none
		case content(ObjectIdentifier)
		case artifact(String)
	}

	func markContent(_ node: SemanticTree.Node?, order: Int) {
		guard let node else { finishMarking(); return }
		let next = Marking.content(ObjectIdentifier(node))
		guard semanticTree != nil, marking != next else { return }
		finishMarking()
		stream.beginMarkedContent(node.tag, mcid: markedOwners.count)
		markedOwners.append(SemanticTree.Sequence(node: node, order: order))
		marking = next
	}

	func markArtifact(_ type: String, top: Bool? = nil) {
		guard semanticTree != nil else { return }
		let next = Marking.artifact(type + (top.map { $0 ? "Header" : "Footer" } ?? ""))
		guard marking != next else { return }
		finishMarking()
		let properties = PDFDictionary([("Type", PDFName(type))])
		if let top {
			properties["Subtype"] = PDFName(top ? "Header" : "Footer")
			properties["Attached"] = PDFArray([PDFName(top ? "Top" : "Bottom")])
		}
		stream.beginMarkedContent("Artifact", properties: properties)
		marking = next
	}

	func finishMarking() {
		guard marking != .none else { return }
		stream.endMarkedContent()
		marking = .none
	}
}
