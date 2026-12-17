//  SVGImageTests.swift
//  SwiftTextRenderTests

import Foundation
import Testing
import SwiftTextHTML
import SwiftTextCSS
@testable import SwiftTextRender
@testable import SwiftTextPDFWriter

#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(PDFKit)
import PDFKit
#endif

@Suite("SVG images")
struct SVGImageTests {

	private let squares = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10" width="100" height="100"><rect width="10" height="10" fill="#fff"/><path fill="#000" d="M1 1h3v3h-3zM6 6h3v3h-3z"/></svg>"##

	// MARK: - Path data

	@Test("Relative and absolute commands, implicit repeats")
	func pathCommands() {
		#expect(SVGPathData.parse("M10 20 L30 40 50 60") == [.move(10, 20), .line(30, 40), .line(50, 60)])
		#expect(SVGPathData.parse("m1 1 2 2 h3 v-1 H0 V0 z") == [
			.move(1, 1), .line(3, 3), .line(6, 3), .line(6, 2), .line(0, 2), .line(0, 0), .close])
	}

	@Test("Compact number syntax")
	func compactNumbers() {
		#expect(SVGPathData.parse("M1.5.5-1-2") == [.move(1.5, 0.5), .line(-1, -2)])
		#expect(SVGPathData.parse("M1e1,2E-1") == [.move(10, 0.2)])
	}

	@Test("Cubic, smooth, quadratic and smooth quadratic curves")
	func curves() {
		#expect(SVGPathData.parse("M0 0C1 1 2 2 3 3S5 5 6 6") == [
			.move(0, 0), .cubic(1, 1, 2, 2, 3, 3), .cubic(4, 4, 5, 5, 6, 6)])
		let quad = SVGPathData.parse("M0 0Q3 0 3 3T6 6")
		#expect(quad.count == 3)
		#expect(quad[1] == .cubic(2, 0, 3, 1, 3, 3))
		#expect(quad[2] == .cubic(3, 5, 4, 6, 6, 6))
	}

	@Test("Arcs become Béziers and accept flags without separators")
	func arcs() throws {
		let segments = SVGPathData.parse("M0 0a5 5 0 1010 0")
		#expect(segments.count == 3) // a half circle → two quarter arcs
		guard case .cubic(_, _, _, _, let x, let y) = try #require(segments.last) else { Issue.record("not a curve"); return }
		#expect(abs(x - 10) < 1e-9 && abs(y) < 1e-9)
		#expect(SVGPathData.parse("M0 0A0 5 0 0 0 4 4") == [.move(0, 0), .line(4, 4)])
	}

	@Test("Malformed data keeps what came before the error")
	func malformedPath() {
		#expect(SVGPathData.parse("M1 1 L2 2 L3") == [.move(1, 1), .line(2, 2)])
		#expect(SVGPathData.parse("L1 1").isEmpty)
	}

	// MARK: - Transforms

	@Test("Transform lists compose left to right")
	func transforms() throws {
		#expect(SVGValues.transform("translate(10 20)") == SVGMatrix(e: 10, f: 20))
		#expect(SVGValues.transform("scale(2)") == SVGMatrix(a: 2, d: 2))
		let combined = try #require(SVGValues.transform("translate(10,0) scale(2)"))
		#expect(combined == SVGMatrix(a: 2, d: 2, e: 10))
		let rotated = try #require(SVGValues.transform("rotate(90 5 5)"))
		#expect(abs(rotated.e - 10) < 1e-9 && abs(rotated.f) < 1e-9 && abs(rotated.b - 1) < 1e-9)
		#expect(SVGValues.transform("matrix(1 0 0 1 3 4)") == SVGMatrix(e: 3, f: 4))
		#expect(abs(try #require(SVGValues.transform("skewX(45)")).c - 1) < 1e-9)
		#expect(SVGValues.transform("bogus(1)") == nil)
	}

	// MARK: - viewBox

	@Test("viewBox and preserveAspectRatio map into the viewport")
	func viewBoxMapping() throws {
		func tree(_ attributes: String) throws -> SVGTree {
			try #require(SVGTree(data: Data(#"<svg xmlns="http://www.w3.org/2000/svg" \#(attributes)/>"#.utf8)))
		}
		let meet = try tree(#"viewBox="0 0 10 5" width="100" height="100""#)
		#expect(meet.viewBoxTransform == SVGMatrix(a: 10, d: 10, f: 25))
		let min = try tree(#"viewBox="0 0 10 5" width="100" height="100" preserveAspectRatio="xMinYMin""#)
		#expect(min.viewBoxTransform == SVGMatrix(a: 10, d: 10))
		let slice = try tree(#"viewBox="0 0 10 5" width="100" height="100" preserveAspectRatio="xMidYMid slice""#)
		#expect(slice.viewBoxTransform == SVGMatrix(a: 20, d: 20, e: -50))
		let none = try tree(#"viewBox="0 0 10 5" width="100" height="100" preserveAspectRatio="none""#)
		#expect(none.viewBoxTransform == SVGMatrix(a: 10, d: 20))
	}

	@Test("Intrinsic size comes from width/height, then viewBox, then 300×150")
	func intrinsicSize() throws {
		func size(_ attributes: String) throws -> (Double, Double) {
			let tree = try #require(SVGTree(data: Data("<svg \(attributes)/>".utf8)))
			return (tree.width, tree.height)
		}
		#expect(try size(#"width="2in" height="1in""#) == (192, 96))
		#expect(try size(#"viewBox="0 0 40 20""#) == (40, 20))
		#expect(try size(#"viewBox="0 0 40 20" width="80""#) == (80, 40))
		#expect(try size("") == (300, 150))
	}

	// MARK: - Parsing

	@Test("Styles, inheritance and colours resolve")
	func styles() throws {
		let svg = """
			<?xml version="1.0"?><!DOCTYPE svg><!-- c --><svg viewBox="0 0 10 10">
			<g fill="red" stroke="#00f" stroke-width="2">
			<rect width="5" height="5" style="fill: rgb(0,255,0); fill-opacity:.5"/>
			<circle r="2" fill="none"/></g></svg>
			"""
		let tree = try #require(SVGTree(data: Data(svg.utf8)))
		guard case .group(_, _, let nodes) = tree.children[0], case .path(let rect) = nodes[0], case .path(let circle) = nodes[1] else {
			Issue.record("unexpected tree"); return
		}
		#expect(rect.fill?.color == SVGColor(red: 0, green: 1, blue: 0))
		#expect(rect.fill?.opacity == 0.5)
		#expect(rect.stroke?.width == 2)
		#expect(circle.fill == nil)
		#expect(circle.stroke?.color == SVGColor(red: 0, green: 0, blue: 1))
	}

	@Test("Malformed or non-SVG input is rejected")
	func rejectsMalformed() {
		#expect(ImageDecoder.decode(Data("<svg><rect></svg>".utf8)) == nil)
		#expect(ImageDecoder.decode(Data("<html></html>".utf8)) == nil)
		#expect(ImageDecoder.decode(Data("<svg width=".utf8)) == nil)
	}

	@Test("SVG data URIs decode, base64 and percent-encoded")
	func dataURIs() {
		let base64 = "data:image/svg+xml;base64," + Data(squares.utf8).base64EncodedString()
		#expect(ImageDecoder.decode(dataURI: base64)?.width == 100)
		let encoded = "data:image/svg+xml;utf8," + (squares.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
		#expect(ImageDecoder.decode(dataURI: encoded)?.pdfStream != nil)
	}

	// MARK: - Rendering

	@Test("Oversized SVG attributes and viewBox dimensions use bounded metadata", arguments: [
		#"width="1e19" height="10""#, #"viewBox="0 0 1e19 1""#,
		#"width="9223372036854775808" height="10""#, #"width="1e308" height="10""#
	])
	func oversizedDimensions(attributes: String) async throws {
		let svg = #"<svg \#(attributes)><path d="M0 0H10V10H0Z"/></svg>"#
		let image = try #require(ImageDecoder.decode(Data(svg.utf8)))
		#expect(image.width == 100_000)
		#expect(image.pdfStream != nil)
		let pdf = try await HTMLRenderer.renderPDF(html: svg)
		#expect(pdf.starts(with: Data("%PDF".utf8)))
	}

	@Test("CSS viewport sizes beyond Int.max cannot trap SVG painting")
	func oversizedCSSViewport() async throws {
		let pdf = try await HTMLRenderer.renderPDF(html: """
		<svg viewBox="0 0 10 10" style="width:1e19px;height:10px"><path d="M0 0H10V10H0Z"/></svg>
		""")
		#expect(pdf.starts(with: Data("%PDF".utf8)))
		let tree = try #require(SVGTree(data: Data(#"<svg viewBox="0 0 10 10"/>"#.utf8)))
		#expect(SVGImage.render(tree, viewport: (1e19, 10)).width == 100_000)
		#expect(SVGImage.render(tree, viewport: (10, 1e19)).height == 100_000)
		#expect(ImageDecoder.decode(Data(#"<svg width="1e308in" height="10"/>"#.utf8)) == nil)
	}

	@Test("SVG metadata and inline box CSS do not produce unsupported warnings", arguments: [false, true])
	func harmlessSVGFeatures(referenced: Bool) async throws {
		let svg = """
		<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" xml:space="preserve"
		version="1.1" focusable="false" viewBox="0 0 100 100"
		style="enable-background:new 0 0 100 100;vertical-align:middle;margin-right:4px;max-width:100%;min-width:10px">
		<rect width="100" height="100" fill="red"/></svg>
		"""
		let html = referenced ? #"<img src="data:image/svg+xml;base64,\#(Data(svg.utf8).base64EncodedString())">"# : svg
		var warnings: [String] = []
		let pdf = try await HTMLRenderer.renderPDF(html: html, warningHandler: { warnings.append($0) })
		#expect(warnings.isEmpty)
		#if canImport(CoreGraphics)
		#expect(try redBounds(in: pdf).count > 5_000)
		#endif
	}

	@Test("Inline SVG keeps intrinsic dimensions and CSS sizing", arguments: [
		(#"width="100" height="50""#, "", 100.0, 50.0),
		(#"viewBox="10 20 100 50""#, "", 100.0, 50.0),
		(#"viewBox="0 0 100 50" width="80""#, "", 80.0, 40.0),
		(#"viewBox="0 0 100 50""#, "width: 60px", 60.0, 30.0),
		(#"viewBox="0 0 100 50""#, "display: block; width: 60px", 60.0, 30.0),
		(#"width="1em" height="1em" viewBox="0 0 24 24""#, "font-size:32px", 32.0, 32.0),
		(#"width="1ex" height="1ex" viewBox="0 0 24 24""#, "font-size:32px", 16.0, 16.0),
		(#"width="0" height="100" viewBox="0 0 100 100""#, "width:100px", 100.0, 100.0)
	])
	func inlineSize(attributes: String, css: String, width: Double, height: Double) async throws {
		let html = #"<svg \#(attributes) style="\#(css)"><rect width="100" height="50"/></svg>"#
		let dom = try await DomBuilder(html: Data(html.utf8), baseURL: nil)
		let styled = StyledElement.build(domElement: try #require(dom.root), resolver: StyleResolver())
		let root = try #require(BoxTreeBuilder.build(from: styled) as? BlockBox)
		_ = LayoutEngine(fonts: FontBook()).layout(root: root, contentWidth: 400, originX: 0, originY: 0)
		func sizes(in box: BlockBox) -> [(Double, Double)] {
			if let image = box.image {
				#expect(image.pdfStream != nil)
				return [(box.width, box.height)]
			}
			let inlineSizes = box.lines.flatMap(\.fragments).compactMap { fragment -> (Double, Double)? in
				guard case .image(let image, let metrics, _) = fragment.inlineControl else { return nil }
				#expect(image.pdfStream != nil)
				return (metrics.contentWidth, metrics.contentHeight)
			}
			return inlineSizes + box.children.compactMap { $0 as? BlockBox }.flatMap { sizes(in: $0) }
		}
		let size = try #require(sizes(in: root).first)
		#expect(size.0 == width)
		#expect(size.1 == height)
	}

	@Test("Unsupported SVG elements and paints warn while supported shapes render", arguments: [false, true])
	func unsupportedFeatures(referenced: Bool) async throws {
		let svg = ##"<svg id="mark" width="100" height="100"><text>Unsupported text</text><rect width="100" height="100" fill="#d00000" filter="url(#blur)"/><circle r="5" fill="url(#gradient)"/></svg>"##
		let html = referenced ? #"<img src="data:image/svg+xml;base64,\#(Data(svg.utf8).base64EncodedString())">"# : svg
		var warnings: [String] = []
		let pdf = try await HTMLRenderer.renderPDF(html: html, warningHandler: { warnings.append($0) })
		#expect(warnings.contains { $0.contains("<text>") })
		#expect(warnings.contains { $0.contains("'filter'") })
		#expect(warnings.contains { $0.contains("paint server 'fill'") })
		#expect(warnings.allSatisfy { $0.contains(referenced ? "image data URI" : "inline <svg id='mark'>") })
		#if canImport(CoreGraphics)
		let square = try redBounds(in: pdf)
		#expect(square.width == 75 && square.height == 75)
		#endif
	}

	@Test("An unusable inline SVG warns and draws a placeholder")
	func invalidInlineSVG() async throws {
		var warnings: [String] = []
		let pdf = try await HTMLRenderer.renderPDF(html: #"<svg width="-1" height="100"><path d="M0 0H100V100Z"/></svg>"#,
		                                          options: RenderOptions(compressStreams: false),
		                                          warningHandler: { warnings.append($0) })
		#expect(warnings.contains { $0.contains("inline <svg> could not be decoded") })
		#expect(pdf.range(of: Data("0.9 0.9 0.9 rg".utf8)) != nil)
	}

	@Test("Zero-sized and hidden SVG draw nothing and reserve no space", arguments: [
		#"width="0" height="0" style="position:absolute""#,
		#"width="0" height="100""#, #"width="100" height="0""#,
		#"viewBox="0 0 100 100" style="width:0px;height:100px""#, #"hidden="""#
	])
	func emptySVG(attributes: String) async throws {
		var warnings: [String] = []
		let options = RenderOptions(pageHeightPx: nil, compressStreams: false)
		let html = """
		<p>Before</p><svg \(attributes)><defs><linearGradient id="g"/></defs></svg><p>After</p>
		"""
		let pdf = try await HTMLRenderer.renderPDF(html: html, options: options, warningHandler: { warnings.append($0) })
		#expect(warnings.isEmpty)
		#expect(pdf.range(of: Data("0.9 0.9 0.9 rg".utf8)) == nil)
		#if canImport(CoreGraphics)
		let baseline = try await HTMLRenderer.renderPDF(html: "<p>Before</p><p>After</p>", options: options)
		func pageHeight(_ data: Data) throws -> Double {
			let provider = try #require(CGDataProvider(data: data as CFData))
			return try #require(CGPDFDocument(provider)?.page(at: 1)).getBoxRect(.mediaBox).height
		}
		let actualHeight = try pageHeight(pdf)
		let baselineHeight = try pageHeight(baseline)
		#expect(actualHeight == baselineHeight)
		#endif
	}

	#if canImport(CoreGraphics)
	@Test("Responsive SVG width attributes fit the HTML column", arguments: [("100%", 300, 120), ("50%", 150, 60)])
	func responsiveSVG(width: String, pixelWidth: Int, pixelHeight: Int) async throws {
		var warnings: [String] = []
		let pdf = try await HTMLRenderer.renderPDF(html: """
		<div style="width:400px"><svg width="\(width)" viewBox="0 0 1000 400">
		<rect width="1000" height="400" fill="red"/></svg></div>
		""", warningHandler: { warnings.append($0) })
		#expect(warnings.isEmpty)
		let red = try redBounds(in: pdf)
		#expect(abs(red.width - pixelWidth) <= 1)
		#expect(abs(red.height - pixelHeight) <= 1)
	}

	@Test("Inline currentColor inherits HTML color and keeps SVG overrides", arguments: ["fill", "stroke"], ["ancestor", "stylesheet", "root", "child"])
	func inlineCurrentColor(paint: String, source: String) async throws {
		let ancestorColor = source == "ancestor" ? "#d00000" : "blue"
		let rootStyle = source == "root" ? "color: #d00000" : ""
		let childColor = source == "child" ? ##"color="#d00000""## : ""
		let css = source == "stylesheet" ? "svg { color: #d00000 }" : ""
		let paintAttributes = paint == "fill" ? #"fill="currentColor""# : #"fill="none" stroke="currentColor" stroke-width="20""#
		var warnings: [String] = []
		let pdf = try await HTMLRenderer.renderPDF(html: """
		<style>\(css)</style><div style="color:\(ancestorColor)">
		<svg viewBox="0 0 100 100" style="\(rootStyle)"><g \(childColor)>
		<rect x="10" y="10" width="80" height="80" \(paintAttributes)/></g></svg></div>
		""", warningHandler: { warnings.append($0) })
		#expect(warnings.isEmpty)
		let red = try redBounds(in: pdf)
		#expect(red.width >= 59 && red.height >= 59)
		#expect(red.count > 1_000)
	}

	@Test("Inline SVG resolves its viewport after CSS sizing", arguments: [
		("width:200px;height:100px", false),
		("width:200px;height:100px", true),
		("width:50%;height:100px", false),
		("width:50%;height:100px", true),
		("width:300px;height:100px;max-width:200px", false),
		("width:100px;height:100px;min-width:200px", true)
	])
	func cssViewport(css: String, block: Bool) async throws {
		var warnings: [String] = []
		let pdf = try await HTMLRenderer.renderPDF(html: """
		<div style="width:400px"><svg viewBox="0 0 100 100" style="\(css);display:\(block ? "block" : "inline")">
		<circle cx="50" cy="50" r="40" fill="red"/></svg></div>
		""", warningHandler: { warnings.append($0) })
		#expect(warnings.isEmpty)
		let circle = try redBounds(in: pdf)
		#expect(abs(circle.width - 60) <= 1)
		#expect(abs(circle.height - 60) <= 1)
	}

	@Test("CSS-sized inline SVG honors preserveAspectRatio", arguments: [
		("xMidYMid meet", 60), ("xMinYMin meet", 60), ("none", 120), ("xMidYMid slice", 120)
	])
	func cssAspectRatio(aspect: String, width: Int) async throws {
		let pdf = try await HTMLRenderer.renderPDF(html: """
		<svg viewBox="0 0 100 100" preserveAspectRatio="\(aspect)" style="width:200px;height:100px">
		<circle cx="50" cy="50" r="40" fill="red"/></svg>
		""")
		let circle = try redBounds(in: pdf)
		#expect(abs(circle.width - width) <= 1)
		#expect(abs(circle.height - (aspect.hasSuffix("slice") ? 75 : 60)) <= 1)
	}

	@Test("CSS-sized SVG without a viewBox keeps its user units")
	func cssViewportWithoutViewBox() async throws {
		let pdf = try await HTMLRenderer.renderPDF(html: """
		<svg width="100" height="100" style="width:200px;height:100px">
		<circle cx="50" cy="50" r="40" fill="red"/></svg>
		""")
		let circle = try redBounds(in: pdf)
		#expect(abs(circle.width - 60) <= 1)
		#expect(abs(circle.height - 60) <= 1)
	}

	@Test("Issue 295: the Markdown's inline SVG paints a 100 CSS pixel red square", arguments: [
		(#"width="100" height="100" viewBox="0 0 100 100""#, "M0 0H100V100H0Z"),
		(#"width="100" height="100""#, "M0 0H100V100H0Z"),
		(#"viewBox="10 20 100 100""#, "M10 20H110V120H10Z"),
		(#"width="100" viewBox="0 0 100 50" preserveAspectRatio="none" height="100""#, "M0 0H100V50H0Z")
	])
	func inlineMarkdownPixels(attributes: String, path: String) async throws {
		let markdown = """
		# Synthetic SVG check

		Before the image.

		<svg xmlns="http://www.w3.org/2000/svg" \(attributes)><path fill="#d00000" d="\(path)"/></svg>

		After the image.
		"""
		var warnings: [String] = []
		let pdf = try await HTMLRenderer.renderPDF(html: MarkdownToHTML.convert(markdown, options: [.passThroughRawHTML]),
		                                          warningHandler: { warnings.append($0) })
		#expect(warnings.isEmpty)
		let square = try redBounds(in: pdf)
		// PDF points are 3/4 of a CSS pixel. Fractional positioning and edge
		// antialiasing can exclude one row. The interior must be solid red.
		#expect(abs(square.width - 75) <= 1)
		#expect(abs(square.height - 75) <= 1)
		#expect(square.count == square.width * square.height)
		#if canImport(PDFKit)
		let page = try #require(PDFDocument(data: pdf)?.page(at: 0))
		#expect(page.string?.contains("Before the image.") == true)
		#expect(page.string?.contains("After the image.") == true)
		#endif
	}

	private func redBounds(in data: Data) throws -> (width: Int, height: Int, count: Int) {
		let provider = try #require(CGDataProvider(data: data as CFData))
		let page = try #require(CGPDFDocument(provider)?.page(at: 1))
		let bounds = page.getBoxRect(.mediaBox)
		let width = Int(ceil(bounds.width)), height = Int(ceil(bounds.height))
		let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
		                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
		                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
		context.fill(bounds)
		context.drawPDFPage(page)
		let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
		var minX = width, minY = height, maxX = -1, maxY = -1, count = 0
		for y in 0 ..< height {
			for x in 0 ..< width {
				let offset = y * context.bytesPerRow + x * 4
				if pixels[offset] > 150, pixels[offset + 1] < 30, pixels[offset + 2] < 30 {
					minX = min(minX, x); maxX = max(maxX, x)
					minY = min(minY, y); maxY = max(maxY, y)
					count += 1
				}
			}
		}
		return (maxX - minX + 1, maxY - minY + 1, count)
	}
	#endif

	@Test("An <img> SVG renders as a vector Form XObject, not a placeholder")
	func rendersVector() async throws {
		let directory = FileManager.default.temporaryDirectory
			.appendingPathComponent("swifttext-render-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		try Data(squares.utf8).write(to: directory.appendingPathComponent("square.svg"))

		var warnings: [String] = []
		let pdf = try await HTMLRenderer.renderPDF(
			html: #"<h1>SVG test</h1><p><img src="square.svg" alt="Two black squares"></p>"#,
			baseURL: directory,
			options: RenderOptions(compressStreams: false),
			warningHandler: { warnings.append($0) })

		#expect(warnings.isEmpty)
		func contains(_ marker: String) -> Bool { pdf.range(of: Data(marker.utf8)) != nil }
		#expect(contains("/Subtype /Form"))
		#expect(contains("/BBox [0 0 1 1]"))
		#expect(contains("0 0 0 rg"))
		#expect(contains(" l\n") && contains("\nf\n"))
		#expect(!contains("0.9 0.9 0.9 rg"))
	}

	@Test("Opacity is carried by an ExtGState in the form's own resources")
	func opacityState() throws {
		let svg = #"<svg viewBox="0 0 10 10"><rect width="5" height="5" fill-opacity=".5" stroke="red"/></svg>"#
		let image = try #require(ImageDecoder.decode(Data(svg.utf8)))
		let form = try #require(image.pdfStream)
		let text = String(decoding: form.data, as: UTF8.self)
		#expect(text.contains("/ExtGState"))
		#expect(text.contains("/ca 0.5"))
		#expect(text.contains("gs"))
	}

	@Test("Presentation attributes on the root <svg> are inherited")
	func rootStyleInherits() throws {
		let tree = try #require(SVGTree(data: Data(##"<svg viewBox="0 0 4 4" fill="#f00"><rect width="2" height="2"/></svg>"##.utf8)))
		guard case .path(let rect) = tree.children[0] else { Issue.record("unexpected tree"); return }
		#expect(rect.fill?.color == SVGColor(red: 1, green: 0, blue: 0))
	}

	@Test("Group opacity composites the children as a transparency group")
	func groupOpacity() throws {
		let svg = #"<svg viewBox="0 0 10 10"><g opacity=".5"><rect width="6" height="6"/><rect x="3" y="3" width="6" height="6"/></g></svg>"#
		let image = try #require(ImageDecoder.decode(Data(svg.utf8)))
		#expect(image.dependencies.count == 1)
		let pdf = PDF()
		let builder = FontResourceBuilder(pdf: pdf, compress: false)
		_ = builder.imageResourceName(for: try #require(image.pdfStream), dependencies: image.dependencies, link: image.link)
		let text = String(decoding: try #require(image.pdfStream).data, as: UTF8.self)
		#expect(text.contains("/Fm1 Do"))
		#expect(text.contains("/XObject"))
		#expect(text.contains("/ca 0.5"))
		let group = String(decoding: image.dependencies[0].data, as: UTF8.self)
		#expect(group.contains("/S /Transparency"))
		#expect(!group.contains("/ca"))
	}

	@Test("Fractional intrinsic sizes fill the unit square exactly")
	func fractionalSize() throws {
		let svg = #"<svg viewBox="0 0 10 10" width="10.4" height="10.4"><rect width="10" height="10"/></svg>"#
		let image = try #require(ImageDecoder.decode(Data(svg.utf8)))
		let text = String(decoding: try #require(image.pdfStream).data, as: UTF8.self)
		#expect(text.contains("0.1 0 0 -0.1 0 1 cm"))
	}

	@Test("A gradient paint is not drawn, or falls back to its colour, rather than inheriting")
	func paintServers() throws {
		let svg = ##"<svg viewBox="0 0 10 10" stroke="blue"><rect width="5" height="5" fill="url(#g)" stroke="url(#g)"/><rect width="5" height="5" fill="url(#g) #0f0"/></svg>"##
		let tree = try #require(SVGTree(data: Data(svg.utf8)))
		#expect(tree.children.count == 1) // the first rect paints nothing
		guard case .path(let rect) = tree.children[0] else { Issue.record("unexpected tree"); return }
		#expect(rect.fill?.color == SVGColor(red: 0, green: 1, blue: 0))
	}
}
