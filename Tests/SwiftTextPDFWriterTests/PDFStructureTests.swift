import Foundation
import Testing
@testable import SwiftTextPDFWriter

@Suite("PDF structure")
struct PDFStructureTests {
	private func text(_ data: Data) -> String {
		String(decoding: data, as: UTF8.self)
	}

	/// Read an indirect object's body from the serialized file, rather than
	/// checking only the mutable dictionaries that were used to build it.
	private func body(_ object: PDFObject, in bytes: Data) throws -> String {
		let number = try #require(object.number)
		let file = text(bytes)
		let start = try #require(file.range(of: "\n\(number) 0 obj\n"))
		let end = try #require(file.range(of: "\nendobj", range: start.upperBound ..< file.endIndex))
		return String(file[start.upperBound ..< end.lowerBound])
	}

	private func page(_ pdf: PDF, content: PDFStream) -> PDFDictionary {
		pdf.addObject(content)
		let page = PDFDictionary([
			("Type", "/Page"), ("Parent", pdf.pages.reference),
			("MediaBox", PDFArray([0, 0, 612, 792])),
			("Resources", PDFDictionary()), ("Contents", content.reference)
		])
		pdf.addPage(page)
		return page
	}

	@Test("Annotation and page parent-tree keys share a collision-free namespace")
	func annotationParents() throws {
		let pdf = PDF()
		let first = page(pdf, content: PDFStream())
		let second = page(pdf, content: PDFStream())
		let link = pdf.addStructureElement("Link")
		let annotation = PDFDictionary([("Type", "/Annot"), ("Subtype", "/Link")])
		pdf.addObject(annotation)
		#expect(pdf.addMarkedContent(to: link, on: first) == 0)
		pdf.addAnnotation(annotation, to: link, on: first)
		#expect(pdf.addMarkedContent(to: link, on: second) == 0)
		#expect(pdf.addMarkedContent(to: link, on: first) == 1)
		let bytes = pdf.write()
		let file = text(bytes)
		let firstBody = try body(first, in: bytes)
		let secondBody = try body(second, in: bytes)
		let annotationBody = try body(annotation, in: bytes)
		let linkBody = try body(link.dictionary, in: bytes)
		#expect(firstBody.contains("/StructParents 0"))
		#expect(annotationBody.contains("/StructParent 1"))
		#expect(secondBody.contains("/StructParents 2"))
		let ref = text(link.dictionary.reference)
		#expect(file.contains("/Nums [0 [\(ref) \(ref)] 1 \(ref) 2 [\(ref)]]"))
		#expect(file.contains("/ParentTreeNextKey 3"))
		#expect(linkBody.contains("<</Type /OBJR/Pg \(text(first.reference))/Obj \(text(annotation.reference))>>"))
		#expect(!file.contains("/MarkInfo"))
	}

	@Test("Two-page structure preserves hierarchy, reading order and page-local MCIDs")
	func twoPageStructure() throws {
		let pdf = PDF()
		let firstStream = PDFStream()
		let secondStream = PDFStream()
		let firstPage = page(pdf, content: firstStream)
		let secondPage = page(pdf, content: secondStream)
		let document = pdf.addStructureElement("Document")
		let paragraph = pdf.addStructureElement("P", parent: document)
		let heading = pdf.addStructureElement("H1", parent: document)

		let firstID = pdf.addMarkedContent(to: paragraph, on: firstPage)
		let headingID = pdf.addMarkedContent(to: heading, on: firstPage)
		let secondID = pdf.addMarkedContent(to: paragraph, on: secondPage)
		let continuationID = pdf.addMarkedContent(to: paragraph, on: secondPage)
		#expect(firstID == 0)
		#expect(headingID == 1)
		#expect(secondID == 0)
		#expect(continuationID == 1)
		for (stream, tag, mcid) in [
			(firstStream, "P", firstID), (firstStream, "H1", headingID),
			(secondStream, "P", secondID), (secondStream, "P", continuationID)
		] {
			stream.beginMarkedContent(tag, mcid: mcid)
			stream.endMarkedContent()
		}

		let bytes = pdf.write()
		let rootReference = try #require(pdf.catalog["StructTreeRoot"] as? Data)
		let root = try #require(pdf.objects.first { $0.reference == rootReference })
		let rootBody = try body(root, in: bytes)
		#expect(rootBody.contains("/Type /StructTreeRoot/K [\(text(document.dictionary.reference))]"))
		#expect(rootBody.contains("/ParentTreeNextKey 2"))
		let rootDictionary = try #require(root as? PDFDictionary)
		let parentReference = try #require(rootDictionary["ParentTree"] as? Data)
		let parentTree = try #require(pdf.objects.first { $0.reference == parentReference })
		let parentBody = try body(parentTree, in: bytes)
		let pRef = text(paragraph.dictionary.reference)
		let hRef = text(heading.dictionary.reference)
		#expect(parentBody == "<</Nums [0 [\(pRef) \(hRef)] 1 [\(pRef) \(pRef)]]>>")
		let documentBody = try body(document.dictionary, in: bytes)
		#expect(documentBody == "<</Type /StructElem/S /Document/P \(text(rootReference))/K [\(pRef) \(hRef)]>>")
		let paragraphBody = try body(paragraph.dictionary, in: bytes)
		let firstRef = text(firstPage.reference)
		let secondRef = text(secondPage.reference)
		let expectedParagraph = "<</Type /StructElem/S /P/P \(text(document.dictionary.reference))/K ["
			+ "<</Type /MCR/Pg \(firstRef)/MCID 0>> <</Type /MCR/Pg \(secondRef)/MCID 0>> "
			+ "<</Type /MCR/Pg \(secondRef)/MCID 1>>]>>"
		#expect(paragraphBody == expectedParagraph)
		let headingBody = try body(heading.dictionary, in: bytes)
		#expect(headingBody.contains("/P \(text(document.dictionary.reference))/K [<</Type /MCR/Pg \(firstRef)/MCID 1>>]"))
		let firstPageBody = try body(firstPage, in: bytes)
		let secondPageBody = try body(secondPage, in: bytes)
		#expect(firstPageBody.contains("/StructParents 0"))
		#expect(secondPageBody.contains("/StructParents 1"))
		let firstContent = try body(firstStream, in: bytes)
		let secondContent = try body(secondStream, in: bytes)
		#expect(firstContent.contains("stream\n/P <</MCID 0>> BDC\nEMC\n/H1 <</MCID 1>> BDC\nEMC\nendstream"))
		#expect(secondContent.contains("stream\n/P <</MCID 0>> BDC\nEMC\n/P <</MCID 1>> BDC\nEMC\nendstream"))
		#expect(!text(bytes).contains("/Marked true"))
		#expect(pdf.catalog["MarkInfo"] == nil)
		let objectCount = pdf.objects.count
		#expect(pdf.write() == bytes)
		#expect(pdf.objects.count == objectCount)
	}

	@Test("Property artifacts use BDC while bare sequences retain BMC and EMC")
	func artifactAndBareContent() {
		let stream = PDFStream()
		stream.beginMarkedContent("Span")
		stream.endMarkedContent()
		stream.beginMarkedContent("Artifact", properties: PDFDictionary([
			("Type", "/Pagination"), ("Subtype", "/Header"),
			("BBox", PDFArray([0, 750, 612, 792])), ("Attached", PDFArray(["/Top"]))
		]))
		stream.endMarkedContent()
		#expect(stream.stream.map { text($0.pdfData) }.joined(separator: "\n") == "/Span BMC\nEMC\n/Artifact <</Type /Pagination/Subtype /Header/BBox [0 750 612 792]/Attached [/Top]>> BDC\nEMC")
	}

	@Test("Unstructured documents do not acquire tagging dictionaries")
	func unstructuredDocument() {
		let pdf = PDF()
		let unstructuredPage = page(pdf, content: PDFStream())
		let bytes = text(pdf.write())
		#expect(!bytes.contains("/StructTreeRoot"))
		#expect(!bytes.contains("/ParentTree"))
		#expect(!bytes.contains("/MarkInfo"))
		#expect(unstructuredPage["StructParents"] == nil)
	}

	@Test("Content registered after a write updates existing structure objects")
	func appendAfterWrite() throws {
		let pdf = PDF()
		let element = pdf.addStructureElement("P")
		let content = PDFStream()
		let firstPage = page(pdf, content: content)
		let firstID = pdf.addMarkedContent(to: element, on: firstPage)
		content.beginMarkedContent("P", mcid: firstID)
		content.endMarkedContent()
		let first = pdf.write()
		let count = pdf.objects.count
		let nextID = pdf.addMarkedContent(to: element, on: firstPage)
		content.beginMarkedContent("P", mcid: nextID)
		content.endMarkedContent()
		let second = pdf.write()
		#expect(nextID == 1)
		#expect(first != second)
		#expect(pdf.objects.count == count)
		#expect(pdf.write() == second)
		let elementBody = try body(element.dictionary, in: second)
		#expect(elementBody.contains("/MCID 1"))
	}
}
