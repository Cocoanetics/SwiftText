//  EpubPackage.swift
//  SwiftTextEPUB
//
//  Assembles every file in the EPUB: the OCF `container.xml`, the OPF package
//  document (Dublin Core metadata + manifest + spine), the EPUB3 nav document
//  and legacy NCX, the optional cover and generated title page, the body images,
//  and one XHTML content document per chapter. Emits an ordered `[EpubFile]` for the archive
//  writer, with `mimetype` first and stored.

import Foundation
import SwiftTextMarkdown

enum EpubPackageBuilder {

	/// The container directory holding the OPF and content — `OEBPS` by convention.
	private static let contentDirectory = "OEBPS"

	/// Builds the ordered file list for an EPUB from its parts.
	static func build(metadata: EpubMetadata, chapters: [EpubChapter], cover: CoverImage?, images: [EpubImage] = [], userCSS: String?,
	                  tocPage: Bool = true, tocTitle: String? = nil) -> [EpubFile] {
		var files: [EpubFile] = []

		// 1. mimetype — MUST be first and stored, per the OCF spec.
		files.append(EpubFile(path: "mimetype", data: Data("application/epub+zip".utf8), compression: .stored))

		// 2. OCF container pointing at the package document.
		files.append(text("META-INF/container.xml", containerXML()))

		// 3. Stylesheet (bundled default + optional appended user CSS).
		var css = DefaultStylesheet.css
		if let userCSS, !userCSS.isEmpty {
			css += "\n\n/* User stylesheet */\n" + userCSS
		}
		files.append(text("\(contentDirectory)/styles/stylesheet.css", css))

		// 4. Cover image + cover page.
		if let cover {
			files.append(EpubFile(path: "\(contentDirectory)/\(cover.path)", data: cover.data, compression: .stored))
			files.append(text("\(contentDirectory)/text/cover.xhtml", coverXHTML(cover: cover, metadata: metadata)))
		}

		// 5. Images the chapters show: bitmaps stored like the cover, SVG text deflated.
		for image in images {
			let compression: EpubCompression = image.mediaType == "image/svg+xml" ? .deflate : .stored
			files.append(EpubFile(path: "\(contentDirectory)/\(image.path)", data: image.data, compression: compression))
		}

		// 6. Generated title page.
		files.append(text("\(contentDirectory)/text/titlepage.xhtml", titlePageXHTML(metadata: metadata)))

		// 7. Chapter content documents.
		let semantics = EpubSectionSemantics.resolve(chapters)
		for (chapter, semantics) in zip(chapters, semantics) {
			files.append(text("\(contentDirectory)/text/\(chapter.id).xhtml", chapterXHTML(chapter: chapter, semantics: semantics, language: metadata.language)))
		}

		// 8. Navigation documents.
		let firstBodyID = zip(chapters, semantics).first { $0.1.matter == .bodymatter }?.0.id
		files.append(text("\(contentDirectory)/nav.xhtml", navXHTML(metadata: metadata, chapters: chapters, firstBodyID: firstBodyID, hasCover: cover != nil,
		                                                         tocPage: tocPage, tocTitle: filled(tocTitle))))
		files.append(text("\(contentDirectory)/toc.ncx", ncx(metadata: metadata, chapters: chapters)))

		// 9. The package document last (its content depends on all the above).
		files.append(text("\(contentDirectory)/content.opf", opf(metadata: metadata, chapters: chapters, cover: cover, images: images, tocPage: tocPage)))

		return files
	}

	// MARK: - File helpers

	private static func text(_ path: String, _ content: String) -> EpubFile {
		EpubFile(path: path, data: Data(content.utf8), compression: .deflate)
	}

	/// Wraps a body fragment in a complete XHTML document.
	private static func xhtmlDocument(title: String, cssHref: String, bodyType: String?, bodyClass: String?, body: String, language: String) -> String {
		let lang = XML.escapeAttribute(language)
		let bodyAttrs = [
			bodyType.map { "epub:type=\"\($0)\"" },
			bodyClass.map { "class=\"\($0)\"" }
		].compactMap { $0 }.joined(separator: " ")
		let bodyTag = bodyAttrs.isEmpty ? "<body>" : "<body \(bodyAttrs)>"
		return """
		<?xml version="1.0" encoding="UTF-8"?>
		<!DOCTYPE html>
		<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="\(lang)" xml:lang="\(lang)">
		<head>
		<meta charset="utf-8"/>
		<title>\(XML.escapeText(title))</title>
		<link rel="stylesheet" type="text/css" href="\(cssHref)"/>
		</head>
		\(bodyTag)
		\(body)
		</body>
		</html>
		"""
	}

	// MARK: - Container

	private static func containerXML() -> String {
		"""
		<?xml version="1.0" encoding="UTF-8"?>
		<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
		  <rootfiles>
		    <rootfile full-path="\(contentDirectory)/content.opf" media-type="application/oebps-package+xml"/>
		  </rootfiles>
		</container>
		"""
	}

	// MARK: - Content documents

	private static func chapterXHTML(chapter: EpubChapter, semantics: EpubSectionSemantics, language: String) -> String {
		let attributes = [
			semantics.sectionType.map { " epub:type=\"\($0)\"" },
			semantics.role.map { " role=\"\($0)\"" },
			chapter.classes.isEmpty ? nil : " class=\"\(XML.escapeAttribute(chapter.classes.joined(separator: " ")))\""
		].compactMap { $0 }.joined()
		// No id on the section: heading ids (slugs or `{#custom}`) are the only
		// anchors in the body, so they can't collide with a wrapper id. The TOC
		// links a chapter by its file alone.
		let section = """
		<section\(attributes)>
		\(chapter.bodyXHTML)
		</section>
		"""
		return xhtmlDocument(
			title: chapter.title,
			cssHref: "../styles/stylesheet.css",
			bodyType: semantics.matter.rawValue,
			bodyClass: nil,
			body: section,
			language: language
		)
	}

	private static func titlePageXHTML(metadata: EpubMetadata) -> String {
		var body = "<section epub:type=\"titlepage\" class=\"titlepage\">\n"
		body += "<h1 class=\"title\">\(XML.escapeText(metadata.title))</h1>\n"
		if let subtitle = filled(metadata.subtitle) {
			body += "<p class=\"subtitle\">\(XML.escapeText(subtitle))</p>\n"
		}
		// Between the subtitle and the author, matching the PDF title page.
		if let series = filled(metadata.series) {
			body += "<p class=\"series\">\(XML.escapeText(series))</p>\n"
		}
		for author in metadata.authors where !author.isEmpty {
			body += "<p class=\"author\">\(XML.escapeText(author))</p>\n"
		}
		body += "</section>"
		return xhtmlDocument(
			title: metadata.title,
			cssHref: "../styles/stylesheet.css",
			bodyType: "frontmatter",
			bodyClass: nil,
			body: body,
			language: metadata.language
		)
	}

	private static func coverXHTML(cover: CoverImage, metadata: EpubMetadata) -> String {
		let href = "../\(cover.path)"
		// The accessible name, e.g. "Cover: The Title". Ace (axe) accepts
		// `doc-cover` only on an <img>, so the SVG wrapper is a plain `img` role.
		let name = XML.escapeAttribute("\(EpubNavLabels.labels(forLanguage: metadata.language).cover): \(metadata.title)")
		let inner: String
		if let width = cover.width, let height = cover.height, width > 0, height > 0 {
			// An SVG wrapper scaled to the image lets the cover fill the screen
			// while preserving aspect ratio — the technique reading systems expect.
			inner = """
			<div id="cover-image">
			<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" version="1.1" width="100%" height="100%" viewBox="0 0 \(width) \(height)" preserveAspectRatio="xMidYMid meet" role="img" aria-label="\(name)">
			<image width="\(width)" height="\(height)" xlink:href="\(XML.escapeAttribute(href))"/>
			</svg>
			</div>
			"""
		} else {
			inner = "<div id=\"cover-image\"><img src=\"\(XML.escapeAttribute(href))\" alt=\"\(name)\" role=\"doc-cover\"/></div>"
		}
		return xhtmlDocument(
			title: "Cover",
			cssHref: "../styles/stylesheet.css",
			bodyType: "cover",
			bodyClass: "cover",
			body: inner,
			language: metadata.language
		)
	}

	// MARK: - Navigation

	/// A listed chapter and, for a part, the listed chapters it holds.
	private struct TocItem {
		let chapter: EpubChapter
		var chapters: [EpubChapter] = []
	}

	/// The chapters the navigation documents list, each part holding the chapters
	/// after it (see `BookParts.nestedLevels`).
	private static func tocItems(_ chapters: [EpubChapter]) -> [TocItem] {
		let body = chapters.filter { !$0.isFrontmatter }
		let levels = BookParts.nestedLevels(body.map { (1, $0.classes) })
		var items: [TocItem] = []
		// A chapter one level down belongs to the part listed last; an unlisted part
		// groups nothing, so its chapters are never hidden with it.
		for (chapter, level) in zip(body, levels) where !chapter.isUnlisted {
			if level > 1, !items.isEmpty {
				items[items.count - 1].chapters.append(chapter)
			} else {
				items.append(TocItem(chapter: chapter))
			}
		}
		return items
	}

	/// The nav document. A `tocTitle` names the contents everywhere: its heading
	/// (otherwise the book title), the page `<title>` and the `toc` landmark.
	private static func navXHTML(metadata: EpubMetadata, chapters: [EpubChapter], firstBodyID: String?, hasCover: Bool, tocPage: Bool,
	                             tocTitle: String?) -> String {
		func item(_ chapter: EpubChapter, children: [EpubChapter], indent: String) -> String {
			let link = "<a href=\"\(href(chapterID: chapter.id, fragment: nil))\">\(XML.escapeText(chapter.title))</a>"
			guard !chapter.subentries.isEmpty || !children.isEmpty else { return "\(indent)<li>\(link)</li>" }
			// One `<ol>` per `<li>`: a part's own sub-headings come before its chapters.
			let nested = navItems(chapter.subentries, chapterID: chapter.id, indent: indent + "    ")
				+ children.map { item($0, children: [], indent: indent + "    ") + "\n" }.joined()
			return "\(indent)<li>\(link)\n\(indent)  <ol>\n" + nested + "\(indent)  </ol>\n\(indent)</li>"
		}
		let listItems = tocItems(chapters).map { item($0.chapter, children: $0.chapters, indent: "      ") }.joined(separator: "\n")

		let labels = EpubNavLabels.labels(forLanguage: metadata.language)
		let contentsTitle = tocTitle ?? labels.tableOfContents
		var landmarks = ""
		if hasCover {
			landmarks += "      <li><a href=\"text/cover.xhtml\" epub:type=\"cover\">\(XML.escapeText(labels.cover))</a></li>\n"
		}
		landmarks += "      <li><a href=\"text/titlepage.xhtml\" epub:type=\"titlepage\">\(XML.escapeText(labels.titlePage))</a></li>"
		// A page outside the spine is no link target (epubcheck RSC-011), so
		// without a contents page there is no contents landmark either.
		if tocPage {
			landmarks += "\n      <li><a href=\"nav.xhtml#toc\" epub:type=\"toc\">\(XML.escapeText(contentsTitle))</a></li>"
		}
		if let firstBodyID {
			landmarks += "\n      <li><a href=\"text/\(firstBodyID).xhtml\" epub:type=\"bodymatter\">\(XML.escapeText(labels.beginning))</a></li>"
		}

		let body = """
		<nav epub:type="toc" id="toc" role="doc-toc">
		<h1>\(XML.escapeText(tocTitle ?? metadata.title))</h1>
		    <ol>
		\(listItems)
		    </ol>
		</nav>
		<nav epub:type="landmarks" id="landmarks" hidden="hidden">
		    <ol>
		\(landmarks)
		    </ol>
		</nav>
		"""
		return xhtmlDocument(
			title: contentsTitle,
			cssHref: "styles/stylesheet.css",
			bodyType: "frontmatter",
			bodyClass: nil,
			body: body,
			language: metadata.language
		)
	}

	/// A nested `<ol>` of sub-heading entries, each linking into `chapterID`'s file.
	private static func navList(_ entries: [EpubTocEntry], chapterID: String, indent: String) -> String {
		"\(indent)<ol>\n" + navItems(entries, chapterID: chapterID, indent: indent + "  ") + "\(indent)</ol>\n"
	}

	/// The `<li>` lines of `navList`, without the list around them.
	private static func navItems(_ entries: [EpubTocEntry], chapterID: String, indent: String) -> String {
		var items = ""
		for entry in entries {
			let link = "<a href=\"\(href(chapterID: chapterID, fragment: entry.fragment))\">\(XML.escapeText(entry.title))</a>"
			if entry.children.isEmpty {
				items += "\(indent)<li>\(link)</li>\n"
			} else {
				items += "\(indent)<li>\(link)\n" + navList(entry.children, chapterID: chapterID, indent: indent + "  ") + "\(indent)</li>\n"
			}
		}
		return items
	}

	private static func href(chapterID: String, fragment: String?) -> String {
		guard let fragment, !fragment.isEmpty else { return "text/\(chapterID).xhtml" }
		return "text/\(chapterID).xhtml#\(XML.escapeAttribute(fragment))"
	}

	private static func ncx(metadata: EpubMetadata, chapters: [EpubChapter]) -> String {
		var navPoints = ""
		var order = 0
		var depth = 1

		// Emits one navPoint (and its children, nested inside it) in reading order.
		// A part's chapters follow its own sub-headings, one level down.
		func appendNavPoint(title: String, src: String, children: [EpubTocEntry], chapterID: String, level: Int, chapters: [EpubChapter] = []) {
			order += 1
			depth = max(depth, level)
			let indent = String(repeating: "  ", count: level + 1)
			navPoints += """
			\(indent)<navPoint id="navPoint-\(order)" playOrder="\(order)">
			\(indent)  <navLabel><text>\(XML.escapeText(title))</text></navLabel>
			\(indent)  <content src="\(src)"/>

			"""
			for child in children {
				appendNavPoint(title: child.title, src: href(chapterID: chapterID, fragment: child.fragment),
				               children: child.children, chapterID: chapterID, level: level + 1)
			}
			for chapter in chapters {
				appendNavPoint(title: chapter.title, src: href(chapterID: chapter.id, fragment: nil),
				               children: chapter.subentries, chapterID: chapter.id, level: level + 1)
			}
			navPoints += "\(indent)</navPoint>\n"
		}

		for item in tocItems(chapters) {
			appendNavPoint(title: item.chapter.title, src: href(chapterID: item.chapter.id, fragment: nil),
			               children: item.chapter.subentries, chapterID: item.chapter.id, level: 1, chapters: item.chapters)
		}
		return """
		<?xml version="1.0" encoding="UTF-8"?>
		<ncx version="2005-1" xmlns="http://www.daisy.org/z3986/2005/ncx/">
		  <head>
		    <meta name="dtb:uid" content="\(XML.escapeAttribute(metadata.identifier))"/>
		    <meta name="dtb:depth" content="\(depth)"/>
		    <meta name="dtb:totalPageCount" content="0"/>
		    <meta name="dtb:maxPageNumber" content="0"/>
		  </head>
		  <docTitle><text>\(XML.escapeText(metadata.title))</text></docTitle>
		  <navMap>
		\(navPoints)  </navMap>
		</ncx>
		"""
	}

	// MARK: - Package document (OPF)

	/// A non-blank metadata string, with surrounding whitespace removed.
	private static func filled(_ value: String?) -> String? {
		guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
		return trimmed
	}

	/// The manifest properties a content document needs for what raw HTML put in
	/// its body: `mathml`, `scripted` (scripts and forms) and `svg`. Text is
	/// escaped, so only real start tags match.
	private static func contentProperties(of body: String) -> [String] {
		func has(_ element: String) -> Bool {
			body.range(of: "<\(element)[\\s/>]", options: .regularExpression) != nil
		}
		var properties: [String] = []
		if has("math") { properties.append("mathml") }
		if has("script") || has("form") { properties.append("scripted") }
		if has("svg") { properties.append("svg") }
		return properties
	}

	/// The accessibility properties, each on its own line, or empty when none are set.
	private static func accessibilityMetadata(_ accessibility: EpubMetadata.Accessibility) -> String {
		var meta = ""
		func properties(_ name: String, _ values: [String]) {
			for value in values {
				guard let value = filled(value) else { continue }
				meta += "\n    <meta property=\"\(name)\">\(XML.escapeText(value))</meta>"
			}
		}
		properties("schema:accessMode", accessibility.accessModes)
		properties("schema:accessModeSufficient", accessibility.accessModesSufficient)
		properties("schema:accessibilityFeature", accessibility.features)
		properties("schema:accessibilityHazard", accessibility.hazards)
		if let summary = filled(accessibility.summary) {
			meta += "\n    <meta property=\"schema:accessibilitySummary\">\(XML.escapeText(summary))</meta>"
		}
		if let conforms = filled(accessibility.conformsTo) {
			meta += "\n    <meta property=\"dcterms:conformsTo\" id=\"conformance\">\(XML.escapeText(conforms))</meta>"
			if let certified = filled(accessibility.certifiedBy) {
				meta += "\n    <meta property=\"a11y:certifiedBy\" refines=\"#conformance\">\(XML.escapeText(certified))</meta>"
			}
		} else if let certified = filled(accessibility.certifiedBy) {
			meta += "\n    <meta property=\"a11y:certifiedBy\">\(XML.escapeText(certified))</meta>"
		}
		return meta
	}

	private static func opf(metadata: EpubMetadata, chapters: [EpubChapter], cover: CoverImage?, images: [EpubImage], tocPage: Bool) -> String {
		// Metadata. The unique identifier is first; everything after it is omitted
		// when the caller didn't set it, so an unchanged book keeps today's OPF.
		var meta = "    <dc:identifier id=\"pub-id\">\(XML.escapeText(metadata.identifier))</dc:identifier>\n"
		if let type = filled(metadata.identifierType) {
			meta += "    <meta refines=\"#pub-id\" property=\"identifier-type\" scheme=\"onix:codelist5\">\(XML.escapeText(type))</meta>\n"
		}
		if let isbn = filled(metadata.isbn) {
			meta += "    <dc:identifier id=\"isbn\">\(XML.escapeText(isbn))</dc:identifier>\n"
			meta += "    <meta refines=\"#isbn\" property=\"identifier-type\" scheme=\"onix:codelist5\">15</meta>\n"
		}
		if let subtitle = filled(metadata.subtitle) {
			meta += "    <dc:title id=\"title-main\">\(XML.escapeText(metadata.title))</dc:title>\n"
			meta += "    <meta refines=\"#title-main\" property=\"title-type\">main</meta>\n"
			meta += "    <dc:title id=\"title-sub\">\(XML.escapeText(subtitle))</dc:title>\n"
			meta += "    <meta refines=\"#title-sub\" property=\"title-type\">subtitle</meta>\n"
		} else {
			meta += "    <dc:title>\(XML.escapeText(metadata.title))</dc:title>\n"
		}
		meta += "    <dc:language>\(XML.escapeText(metadata.language))</dc:language>\n"
		for (index, author) in metadata.authors.enumerated() where !author.isEmpty {
			let id = "creator-\(index + 1)"
			meta += "    <dc:creator id=\"\(id)\">\(XML.escapeText(author))</dc:creator>\n"
			meta += "    <meta refines=\"#\(id)\" property=\"role\" scheme=\"marc:relators\">aut</meta>\n"
		}
		if let publisher = filled(metadata.publisher) {
			meta += "    <dc:publisher>\(XML.escapeText(publisher))</dc:publisher>\n"
		}
		if let rights = filled(metadata.rights) {
			meta += "    <dc:rights>\(XML.escapeText(rights))</dc:rights>\n"
		}
		if let summary = filled(metadata.description) {
			meta += "    <dc:description>\(XML.escapeText(summary))</dc:description>\n"
		}
		meta += "    <meta property=\"dcterms:modified\">\(metadata.modifiedUTCString)</meta>"
		if let series = filled(metadata.series) {
			meta += "\n    <meta property=\"belongs-to-collection\" id=\"collection\">\(XML.escapeText(series))</meta>"
			meta += "\n    <meta refines=\"#collection\" property=\"collection-type\">series</meta>"
			if let position = filled(metadata.seriesPosition) {
				meta += "\n    <meta refines=\"#collection\" property=\"group-position\">\(XML.escapeText(position))</meta>"
			}
		}
		meta += accessibilityMetadata(metadata.accessibility)
		if cover != nil {
			meta += "\n    <meta name=\"cover\" content=\"cover-image\"/>"
		}

		// Manifest
		var manifest = "    <item id=\"nav\" href=\"nav.xhtml\" media-type=\"application/xhtml+xml\" properties=\"nav\"/>\n"
		manifest += "    <item id=\"ncx\" href=\"toc.ncx\" media-type=\"application/x-dtbncx+xml\"/>\n"
		manifest += "    <item id=\"css\" href=\"styles/stylesheet.css\" media-type=\"text/css\"/>\n"
		if let cover {
			manifest += "    <item id=\"cover-image\" href=\"\(cover.path)\" media-type=\"\(cover.mediaType)\" properties=\"cover-image\"/>\n"
			let svgProperty = (cover.width != nil && cover.height != nil) ? " properties=\"svg\"" : ""
			manifest += "    <item id=\"cover\" href=\"text/cover.xhtml\" media-type=\"application/xhtml+xml\"\(svgProperty)/>\n"
		}
		for image in images {
			manifest += "    <item id=\"\(image.id)\" href=\"\(image.path)\" media-type=\"\(image.mediaType)\"/>\n"
		}
		manifest += "    <item id=\"titlepage\" href=\"text/titlepage.xhtml\" media-type=\"application/xhtml+xml\"/>\n"
		for chapter in chapters {
			let properties = contentProperties(of: chapter.bodyXHTML)
			let attribute = properties.isEmpty ? "" : " properties=\"\(properties.joined(separator: " "))\""
			manifest += "    <item id=\"\(chapter.id)\" href=\"text/\(chapter.id).xhtml\" media-type=\"application/xhtml+xml\"\(attribute)/>\n"
		}

		// Spine: cover, title page, nav (unless the contents page is left to the
		// reading system's own list), then chapters in document order.
		var spine = ""
		if cover != nil {
			spine += "    <itemref idref=\"cover\" linear=\"no\"/>\n"
		}
		spine += "    <itemref idref=\"titlepage\"/>\n"
		if tocPage {
			spine += "    <itemref idref=\"nav\"/>\n"
		}
		for chapter in chapters {
			spine += "    <itemref idref=\"\(chapter.id)\"/>\n"
		}

		// schema: and dcterms: are reserved prefixes. a11y: is not, so it is
		// declared only when a property from that vocabulary is written.
		let prefix = metadata.accessibility.declaresA11yPrefix
			? " prefix=\"a11y: http://www.idpf.org/epub/vocab/package/a11y/#\"" : ""
		return """
		<?xml version="1.0" encoding="UTF-8"?>
		<package xmlns="http://www.idpf.org/2007/opf" version="3.0" xml:lang="\(XML.escapeAttribute(metadata.language))" unique-identifier="pub-id"\(prefix)>
		  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
		\(meta)
		  </metadata>
		  <manifest>
		\(manifest)  </manifest>
		  <spine toc="ncx">
		\(spine)  </spine>
		</package>
		"""
	}
}
