import Foundation
import SwiftTextPDFWriter

extension Painter {
	enum Marking: Equatable {
		case none
		case content(ObjectIdentifier)
		case artifact(String)
	}

	/// Mark what is painted next as `node`'s content. `source` is the box it came
	/// from and `ordinal` its place in the reading order of that box's text.
	/// Without either it stays unmarked, and the document is not declared tagged:
	/// content nobody claims must not pass for decoration.
	func markContent(_ node: SemanticTree.Node?, source: ObjectIdentifier?, ordinal: Int = 0) {
		guard let semanticTree else { return }
		if paintingRepeatedHeader { markArtifact("Pagination"); return }
		guard let node, let source, let position = semanticTree.positions[source] else { finishMarking(); return }
		let place = SemanticTree.Place(position: position, ordinal: ordinal)
		let next = Marking.content(ObjectIdentifier(node))
		// One sequence holds text that is read in one go: in the order it is
		// painted, with none of the node's children in between.
		if marking == next, let last = lastMarkedPlace, place.ordinal == last.ordinal + 1,
		   last.position == position || !node.children.contains(where: { last < $0.place && $0.place < place }) {
			lastMarkedPlace = place
			return
		}
		finishMarking()
		stream.beginMarkedContent(node.tag, mcid: markedOwners.count)
		markedOwners.append(SemanticTree.Sequence(node: node, place: place))
		lastMarkedPlace = place
		marking = next
	}

	func markArtifact(_ type: String, top: Bool? = nil) {
		guard semanticTree != nil else { return }
		// Everything about a repeated header is there because of the page break.
		let type = paintingRepeatedHeader ? "Pagination" : type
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

	/// Run `paint` with `text` as the replacement for what it draws, when a
	/// reader could not get `text` from the drawing itself.
	func withActualText(_ text: String?, paint: () -> Void) {
		guard let text, case .content = marking else { paint(); return }
		stream.beginMarkedContent("Span", properties: PDFDictionary([("ActualText", PDFString(text))]))
		paint()
		stream.endMarkedContent()
	}

	/// Whether everything this page draws, and every link on it, is claimed by
	/// the structure or is an artifact.
	var isFullyMarked: Bool {
		marking == .none && !hasUnownedAnnotation
			&& MarkedContentAudit.isComplete(stream.stream, sequenceCount: markedOwners.count)
	}
}

/// Checks a finished page's operators, so that no painting code can forget to
/// mark what it draws without it showing.
enum MarkedContentAudit {
	private enum Scope { case content, artifact, span }

	private static let paintingOperators: Set<String> = [
		"Tj", "TJ", "'", "\"", "Do", "sh", "f", "F", "f*", "S", "s", "B", "B*", "b", "b*", "EI"
	]

	/// Whether every painting operator is inside a structure sequence or an
	/// artifact, sequences are numbered from zero and stand alone, and all are closed.
	/// A `Span` with `/ActualText` owns nothing by itself.
	static func isComplete(_ operators: [PDFValue], sequenceCount: Int) -> Bool {
		var scopes: [Scope] = []
		var nextSequence = 0
		for value in operators {
			let token = value.pdfData
			let name = String(decoding: token.suffix(while: { $0 != 0x20 && $0 != 0x0A }), as: UTF8.self)
			switch name {
			case "BDC", "BMC":
				let (scope, mcid) = scope(opening: token)
				if scope != .span, scopes.contains(where: { $0 != .span }) { return false }
				if scope == .content {
					guard mcid == nextSequence else { return false }
					nextSequence += 1
				}
				scopes.append(scope)
			case "EMC":
				guard scopes.popLast() != nil else { return false }
			case _ where paintingOperators.contains(name):
				guard scopes.contains(where: { $0 != .span }) else { return false }
			default:
				break
			}
		}
		return scopes.isEmpty && nextSequence == sequenceCount
	}

	private static func scope(opening token: Data) -> (Scope, mcid: Int?) {
		// `/P <</MCID 3>> BDC`: the tag, its properties and the operator.
		let text = String(decoding: token, as: UTF8.self)
		if text.hasPrefix("/Artifact ") { return (.artifact, nil) }
		let properties = text.drop { $0 != " " }.dropFirst()
		guard properties.hasPrefix("<</MCID ") else { return (.span, nil) }
		return (.content, Int(properties.dropFirst(8).prefix { $0.isNumber }))
	}
}

private extension Data {
	/// The longest suffix whose bytes all satisfy `predicate`.
	func suffix(while predicate: (UInt8) -> Bool) -> Data {
		self[(lastIndex { !predicate($0) }.map { $0 + 1 } ?? startIndex)...]
	}
}
