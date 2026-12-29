import Testing
import Foundation
@testable import SwiftTextRender
import SwiftTextHTML
import SwiftTextCSS

@Suite struct TaggedStructureTests {
	@Test func paragraphAcrossPages() async throws {
		let data = try await HTMLRenderer.renderPDF(html: "<p>" + String(repeating: "A paragraph continues across pages. ", count: 100) + "</p>",
			options: RenderOptions(pageWidthPx: 240, pageHeightPx: 180, pageMarginPx: 16, compressStreams: false))
		let pdf = String(decoding: data, as: UTF8.self)
		#expect(pdf.contains("/StructTreeRoot"))
		#expect(pdf.contains("/StructParents"))
		#expect(pdf.contains("/MCID 0"))
		let parsed = TaggedPDF(data)
		try parsed.validate()
		#expect(parsed.pages.count > 1)
		#expect(parsed.elements("P").count == 1)
		let paragraph = try #require(parsed.elements("P").first)
		#expect(TaggedPDF.matches("/MCID", in: paragraph.1).count == parsed.pages.count)
	}
}

/// A reader for the writer's uncompressed test fixtures. Reads actual indirect
/// objects and follows references, rather than inspecting renderer internals.
struct TaggedPDF {
	let text: String
	let objects: [Int: String]
	init(_ data: Data) {
		// One character per byte, so string operands keep their codes.
		text = String(data: data, encoding: .isoLatin1) ?? ""
		var result: [Int: String] = [:]
		for match in Self.matches(#"(?s)(\d+) 0 obj\n(.*?)\nendobj"#, in: text) {
			if let number = Int(match[1]) { result[number] = match[2] }
		}
		objects = result
	}
	static func matches(_ pattern: String, in text: String) -> [[String]] {
		guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
		return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
			(0..<match.numberOfRanges).map { index in
				Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
			}
		}
	}
	static func refs(_ text: String) -> [Int] { matches(#"(\d+) 0 R"#, in: text).compactMap { Int($0[1]) } }
	func reference(_ key: String, in body: String) throws -> Int {
		let match = try #require(Self.matches("/" + key + #" (\d+) 0 R"#, in: body).first)
		return try #require(Int(match[1]))
	}
	var pages: [(Int, String)] { objects.filter { $0.value.contains("/Type /Page/") }.sorted { $0.key < $1.key } }
	var streams: [String] {
		pages.compactMap { _, body in
			guard let ref = try? reference("Contents", in: body), let stream = objects[ref],
			      let start = stream.range(of: "stream\n"), let end = stream.range(of: "\nendstream") else { return nil }
			return String(stream[start.upperBound..<end.lowerBound])
		}
	}
	func elements(_ tag: String) -> [(Int, String)] {
		objects.filter { $0.value.contains("/Type /StructElem/S /\(tag)/") }.sorted { $0.key < $1.key }
	}
	func children(of body: String) -> [Int] {
		guard let start = body.range(of: "/K ["), let end = body[start.upperBound...].firstIndex(of: "]") else { return [] }
		return Self.refs(String(body[start.upperBound..<end]))
	}
	/// Whether the catalog declares the document tagged.
	var isDeclaredTagged: Bool {
		objects.values.contains { $0.contains("/Type /Catalog") && $0.contains("/MarkInfo <</Marked true>>") }
	}
	/// Checks the mappings between pages and structure, that everything painted
	/// is marked, and that the document says so.
	func validate() throws {
		#expect(isDeclaredTagged)
		let catalog = try #require(objects.values.first { $0.contains("/Type /Catalog") })
		let rootID = try reference("StructTreeRoot", in: catalog)
		let root = try #require(objects[rootID])
		let parentID = try reference("ParentTree", in: root)
		let parents = try #require(objects[parentID])
		let allMCRs = objects.values.filter { $0.contains("/Type /StructElem/") }
			.reduce(0) { $0 + Self.matches("/Type /MCR/", in: $1).count }
		#expect(allMCRs == streams.reduce(0) { $0 + Self.matches("/MCID", in: $1).count })
		for (index, page) in pages.enumerated() {
			let stream = streams[index]
			let mcids = Self.matches(#"/MCID (\d+)"#, in: stream).compactMap { Int($0[1]) }
			#expect(mcids == Array(0..<mcids.count))
			// Whether each open sequence claims its content; an ActualText span does not.
			var scopes: [Bool] = []
			var textOpen = false
			for line in stream.components(separatedBy: "\n") {
				if line.hasSuffix("BDC") {
					let claims = line.hasPrefix("/Artifact ") || line.contains("<</MCID ")
					#expect(!textOpen && scopes.contains(true) != claims)
					scopes.append(claims)
				} else if line == "EMC" {
					#expect(!scopes.isEmpty && !textOpen)
					_ = scopes.popLast()
				} else if line == "BT" { textOpen = true
				} else if line == "ET" { textOpen = false
				} else if [" Tj", " TJ", " Do", " sh"].contains(where: line.hasSuffix) || ["f", "f*", "S", "B", "B*"].contains(line) {
					#expect(scopes.contains(true), "unmarked: \(line)")
				}
			}
			#expect(scopes.isEmpty && !textOpen)
			guard !mcids.isEmpty else { continue }
			let keyMatch = try #require(Self.matches(#"/StructParents (\d+)"#, in: page.1).first)
			let entry = try #require(Self.matches(#"(?:\[| )"# + keyMatch[1] + #" \[([^\]]*)\]"#, in: parents).first)
			let owners = Self.refs(entry[1])
			#expect(owners.count == mcids.count)
			for (mcid, owner) in owners.enumerated() {
				let element = try #require(objects[owner])
				let sequence = Self.matches(#"/([^ /]+) <</MCID (\d+)>> BDC"#, in: stream)[mcid]
				#expect(element.contains("/S /\(sequence[1])/"))
				let needle = "<</Type /MCR/Pg \(page.0) 0 R/MCID \(mcid)>>"
				#expect(element.components(separatedBy: needle).count == 2)
			}
		}
	}
}

extension TaggedStructureTests {
	@Test func parentTreeMatchesPageMCIDs() async throws {
		let html = """
		<h1>Title</h1><p lang="de">Ein Absatz mit <u>Unterstreichung</u> und mehr Text.</p>
		<ol><li><ul><li>Nested first child</li></ul><p>After nested list</p></li>
		<li><p>Descendant paragraph</p><p>Another block</p></li><li style="list-style:none">No marker</li></ol>
		"""
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: html, options: RenderOptions(compressStreams: false), language: "en"))
		try pdf.validate()
		#expect(pdf.elements("Document").count == 1)
		#expect(pdf.elements("LI").count == 4)
		#expect(pdf.elements("Lbl").count == 3)
		#expect(pdf.elements("LBody").count == 4)
		let document = try #require(pdf.elements("Document").first)
		let children = pdf.children(of: document.1).compactMap { pdf.objects[$0] }
		#expect(children.count == 3)
		#expect(children[0].contains("/S /H1/"))
		#expect(children[1].contains("/S /P/"))
		#expect(children[2].contains("/S /L/"))
		#expect(children[1].contains("/Lang (de)"))
		#expect(!children[0].contains("/Lang"))
		let firstItem = try #require(pdf.elements("LI").first)
		let itemChildren = pdf.children(of: firstItem.1).compactMap { pdf.objects[$0] }
		#expect(itemChildren.count == 2)
		#expect(itemChildren[0].contains("/S /Lbl/"))
		let bodyChildren = pdf.children(of: itemChildren[1]).compactMap { pdf.objects[$0] }
		#expect(bodyChildren.count == 2)
		#expect(bodyChildren[0].contains("/S /L/"))
		#expect(bodyChildren[1].contains("/S /P/"))
	}

	@Test func listMarkerProvenanceAcrossRelayout() async throws {
		let html = """
		<h1>Before</h1><section class="narrow"><ol><li><ul><li>Nested first child</li></ul>
		<p>Descendant paragraph</p></li><li><p>Second item</p></li></ol></section><p>After</p>
		"""
		let options = RenderOptions(pageWidthPx: 400, pageHeightPx: 200, pageMarginPx: 20, compressStreams: false)
		let normal = TaggedPDF(try await HTMLRenderer.renderPDF(html: html, options: options))
		let rerun = TaggedPDF(try await HTMLRenderer.renderPDF(html: html,
			css: ["@page narrow { size: 250px 200px; } .narrow { page: narrow; }"], options: options))
		try normal.validate()
		try rerun.validate()
		let tags = ["Document", "H1", "P", "L", "LI", "Lbl", "LBody"]
		for tag in tags { #expect(normal.elements(tag).count == rerun.elements(tag).count) }
		#expect(rerun.elements("Lbl").count == 3)
		for (_, label) in rerun.elements("Lbl") {
			#expect(TaggedPDF.matches("/MCID", in: label).count == 1)
		}
	}

	@Test func listItemAcrossPages() async throws {
		let html = "<ol><li>" + String(repeating: "Continuing list body with words. ", count: 100) + "</li></ol>"
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: html,
			options: RenderOptions(pageWidthPx: 240, pageHeightPx: 180, pageMarginPx: 16, compressStreams: false)))
		try pdf.validate()
		#expect(pdf.pages.count > 1)
		#expect(pdf.elements("LI").count == 1)
		let label = try #require(pdf.elements("Lbl").first)
		#expect(TaggedPDF.matches("/MCID", in: label.1).count == 1)
		let body = try #require(pdf.elements("LBody").first)
		#expect(TaggedPDF.matches("/MCID", in: body.1).count == pdf.pages.count)
	}
}

extension TaggedStructureTests {
	@Test func markerIdentitySurvivesNewLines() async throws {
		let builder = try await DomBuilder(html: Data("<ol><li><ul><li>Nested first</li></ul><p>Following words</p></li></ol>".utf8), baseURL: nil)
		let dom = try #require(builder.root)
		let styled = StyledElement.build(domElement: dom, resolver: StyleResolver())
		let root = try #require(BoxTreeBuilder.build(from: styled) as? BlockBox)
		let semantics = SemanticTree(box: root, language: "en")
		let engine = LayoutEngine(fonts: FontBook())
		func fragments(_ box: BlockBox) -> [TextFragment] {
			box.lines.flatMap(\.fragments) + box.children.compactMap { $0 as? BlockBox }.flatMap { fragments($0) }
		}
		var previous: [ObjectIdentifier] = []
		for width in [400.0, 180.0, 350.0] {
			engine.layout(root: root, contentWidth: width, originX: 0, originY: 0)
			let markers = fragments(root).compactMap(\.markerOwner)
			#expect(markers.count == 2)
			#expect(Set(markers).count == 2)
			#expect(markers.allSatisfy { semantics.labels[$0] != nil })
			if !previous.isEmpty { #expect(markers == previous) }
			previous = markers
		}
	}

	@Test func transparentContainersAndLooseListText() async throws {
		let html = "<section><div>Loose opening</div><ol><li>Before<ul><li>Inner</li></ul>After</li></ol></section>"
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: html, options: RenderOptions(compressStreams: false)))
		try pdf.validate()
		#expect(pdf.elements("P").count == 3)
		let body = try #require(pdf.elements("LBody").first)
		let children = pdf.children(of: body.1).compactMap { pdf.objects[$0] }
		#expect(children.count == 3)
		#expect(children[0].contains("/S /P/"))
		#expect(children[1].contains("/S /L/"))
		#expect(children[2].contains("/S /P/"))
	}

	@Test func headingLevelsAndLanguage() async throws {
		let html = "<div lang='de'>" + (1...6).map { "<h\($0)>Heading</h\($0)>" }.joined() + "<p>Silbentrennung</p></div><p>English sibling</p>"
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: html, options: RenderOptions(compressStreams: false), language: "en"))
		try pdf.validate()
		for level in 1...6 {
			let heading = try #require(pdf.elements("H\(level)").first)
			#expect(heading.1.contains("/Lang (de)"))
		}
		let paragraphs = pdf.elements("P")
		#expect(paragraphs.count == 2)
		#expect(paragraphs[0].1.contains("/Lang (de)"))
		#expect(!paragraphs[1].1.contains("/Lang"))
	}

	@Test(arguments: ["lang=''", "lang='  '", "xml:lang=''"])
	func explicitUnknownLanguageOverrides(_ attribute: String) async throws {
		let html = "<section lang='de'><p \(attribute)>Unknown language</p></section>"
			+ "<ol lang='de'><li \(attribute)><p>Inherited unknown language</p></li></ol><p>English sibling</p>"
		let pdf = TaggedPDF(try await HTMLRenderer.renderPDF(html: html, options: RenderOptions(compressStreams: false), language: "en"))
		try pdf.validate()
		#expect(pdf.text.contains("/Lang (en)"))
		let paragraphs = pdf.elements("P")
		#expect(paragraphs.count == 3)
		#expect(paragraphs[0].1.contains("/Lang ()"))
		#expect(!paragraphs[1].1.contains("/Lang"))
		#expect(!paragraphs[2].1.contains("/Lang"))
		let item = try #require(pdf.elements("LI").first)
		#expect(item.1.contains("/Lang ()"))
		let body = try #require(pdf.elements("LBody").first)
		#expect(!body.1.contains("/Lang"))
	}

}
