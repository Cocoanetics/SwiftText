//  MarkdownToEpub.swift
//  SwiftTextEPUB
//
//  The public entry point: turn a Markdown manuscript (plus metadata and an
//  optional cover) into an EPUB 3 file. Chapters are split at a configurable
//  heading level and each becomes its own XHTML content document, wired into the
//  OPF manifest/spine and the nav/NCX tables of contents.

import Foundation
import Markdown
import SwiftTextMarkdown

/// Options controlling EPUB generation.
public struct EpubOptions: Sendable {
	/// Heading level (1–6) at which a new chapter file begins. Content before the
	/// first heading of this level becomes a front-matter section. Default: 1.
	public var chapterLevel: Int
	/// How many heading levels below `chapterLevel` are listed as nested entries
	/// in the table of contents (nav and NCX). `0` lists only the chapters.
	/// Default: 0.
	public var tocDepth: Int
	/// CSS appended after the bundled stylesheet (so its rules win), shared by
	/// every content document. `nil` uses only the default stylesheet.
	public var userCSS: String?
	/// Makes numeric citations clickable: a list item starting with `[n]` gets
	/// `id="citation-n"` and every other `[n]` links to it — across chapter files
	/// when the source list is in another one.
	public var linkCitations: Bool
	/// The directory relative image paths resolve against — usually the
	/// Markdown file's. Every local SVG/PNG/JPEG/GIF/WebP the chapters show
	/// (relative, absolute or `file:`) is copied into the package. Setting it
	/// lets the Markdown read local files, so leave it `nil` for untrusted
	/// input: then nothing is read from disk and image sources stay as written.
	public var baseURL: URL?
	/// Puts the contents page (`nav.xhtml`) in the reading order after the title
	/// page. `false` keeps it in the package as the nav document — the source of
	/// the reading system's own contents list — but out of the spine, so readers
	/// page from the title page straight into the first chapter. Default: `true`.
	public var tocPage: Bool
	/// The contents page's title, such as `"Contents"`: the heading of the nav
	/// document's table of contents, its `<title>` and the `toc` landmark.
	/// `nil` or blank keeps the book title as the heading and the `dc:language`
	/// label ("Table of Contents", "Inhalt", …) for the other two. Default: `nil`.
	public var tocTitle: String?

	public init(chapterLevel: Int = 1, tocDepth: Int = 0, userCSS: String? = nil, linkCitations: Bool = false, baseURL: URL? = nil,
	            tocPage: Bool = true, tocTitle: String? = nil) {
		self.chapterLevel = chapterLevel
		self.tocDepth = tocDepth
		self.userCSS = userCSS
		self.linkCitations = linkCitations
		self.baseURL = baseURL
		self.tocPage = tocPage
		self.tocTitle = tocTitle
	}
}

/// Converts Markdown text to an EPUB 3 publication.
///
/// Usage:
/// ```swift
/// let metadata = EpubMetadata(title: "The Shattered Skies", authors: ["Elise Kummer"])
/// try MarkdownToEpub.convert(markdown, to: outputURL, metadata: metadata,
///                            options: EpubOptions(chapterLevel: 2))
/// ```
public enum MarkdownToEpub {

	/// Writes an EPUB for `markdown` to `url`.
	public static func convert(_ markdown: String, to url: URL, metadata: EpubMetadata, options: EpubOptions = EpubOptions()) throws {
		let files = makeFiles(markdown, metadata: metadata, options: options)
		try EpubArchiveWriter.write(files, to: url)
	}

	/// Builds an EPUB for `markdown` and returns its bytes.
	public static func makeData(_ markdown: String, metadata: EpubMetadata, options: EpubOptions = EpubOptions()) throws -> Data {
		let files = makeFiles(markdown, metadata: metadata, options: options)
		return try EpubArchiveWriter.makeData(files)
	}

	/// Builds the ordered container file list (pre-zip). Exposed internally so
	/// tests can assert on individual documents without unzipping.
	static func makeFiles(_ markdown: String, metadata: EpubMetadata, options: EpubOptions) -> [EpubFile] {
		// Parse with smart typography disabled to match the HTML renderer: the
		// source already carries real typographic characters, so re-substituting
		// would double-transform them.
		let (cleaned, footnotes) = MarkdownFootnoteParser.extractDefinitions(from: markdown)
		let document = Document(parsing: cleaned, options: [.disableSmartOpts])
		var chapters = ChapterSplitter.split(document: document, chapterLevel: options.chapterLevel, tocDepth: options.tocDepth,
		                                     titleFallback: metadata.title, footnotes: footnotes, linkCitations: options.linkCitations, source: cleaned)

		// A table of contents needs at least one entry. If the manuscript has no
		// heading at the split level, present its whole content as a single
		// titled chapter (an empty document still yields a one-chapter shell).
		if !chapters.contains(where: { !$0.isFrontmatter }) {
			if chapters.isEmpty {
				chapters = [EpubChapter(id: "ch001", title: metadata.title, bodyXHTML: "", isFrontmatter: false)]
			} else {
				chapters = chapters.map {
					EpubChapter(id: $0.id, title: metadata.title, bodyXHTML: $0.bodyXHTML, isFrontmatter: false, subentries: $0.subentries)
				}
			}
		}
		// Both EPUB navigation formats require an entry. When every chapter
		// opts out, keep the first body chapter navigable without changing its
		// title, classes, content or the front matter's reading-order status.
		if !chapters.contains(where: { !$0.isFrontmatter && !$0.isUnlisted }),
		   let firstBody = chapters.firstIndex(where: { !$0.isFrontmatter }) {
			chapters[firstBody].isUnlisted = false
		}

		let cover = metadata.coverImage.flatMap { CoverImage(data: $0, originalFilename: metadata.coverImageFilename) }
		var collector = EpubImageCollector(baseURL: options.baseURL, reservedPaths: cover.map { [$0.path] } ?? [])
		for index in chapters.indices {
			chapters[index].bodyXHTML = collector.rewrite(chapters[index].bodyXHTML)
		}
		return EpubPackageBuilder.build(metadata: metadata, chapters: chapters, cover: cover, images: collector.images, userCSS: options.userCSS,
		                                 tocPage: options.tocPage, tocTitle: options.tocTitle)
	}
}
