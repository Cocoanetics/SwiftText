//  LinkHyphenationTests.swift
//  SwiftTextRenderTests

import Foundation
import Testing
@testable import SwiftTextRender
import SwiftTextCSS
import SwiftTextHTML

/// #278: a book stylesheet's `p { hyphens: auto; }` must not hyphenate links or code.
@Suite("Link hyphenation")
struct LinkHyphenationTests {
	private static let markdown = "See [the archive](https://example.com/archive), `someIdentifier` and <https://example.com/a/long/path>.\n\n"
		+ "```\nlet value = compute()\n```"

	@Test("Links, inline code and code blocks keep hyphens: manual under a hyphenating paragraph")
	func linksAndCodeAreNotHyphenated() async throws {
		let root = try await styledTree(css: [MarkdownToHTML.defaultStylesheet, "p { hyphens: auto; }"])
		let paragraph = try #require(first(in: root, tag: "p"))
		#expect(paragraph.computedStyle.hyphens == .auto)

		let links = all(in: root, tag: "a")
		try #require(links.count == 2)
		for link in links {
			#expect(link.computedStyle.hyphens == .manual)
			#expect(link.computedStyle.overflowWrap == .breakWord)
		}
		#expect(try #require(first(in: paragraph, tag: "code")).computedStyle.hyphens == .manual)
		#expect(try #require(first(in: root, tag: "pre")).computedStyle.hyphens == .manual)
	}

	@Test("A user rule on the link itself still turns hyphenation on")
	func userCSSCanOverride() async throws {
		let root = try await styledTree(css: [MarkdownToHTML.defaultStylesheet, "a { hyphens: auto; }"])
		#expect(try #require(first(in: root, tag: "a")).computedStyle.hyphens == .auto)
	}

	// MARK: - Helpers

	private func styledTree(css: [String]) async throws -> StyledElement {
		let html = "<html lang=\"en\"><body>\(MarkdownToHTML.convert(Self.markdown))</body></html>"
		let builder = try await DomBuilder(html: Data(html.utf8), baseURL: nil)
		return StyledElement.build(domElement: try #require(builder.root), resolver: StyleResolver(authorStyleSheets: css))
	}

	private func all(in element: StyledElement, tag: String) -> [StyledElement] {
		element.elementChildren.flatMap { ($0.localName == tag ? [$0] : []) + all(in: $0, tag: tag) }
	}

	private func first(in element: StyledElement, tag: String) -> StyledElement? {
		all(in: element, tag: tag).first
	}
}
