import Foundation
import Markdown
import SwiftTextMarkdown

/// Markdown to HTML converter, backed by swift-markdown's CommonMark/GFM parser.
///
/// Supports the full GFM superset — paragraphs, headings (h1–h6), bold, italic,
/// strikethrough, inline code, angle-bracket autolinks and bare URL/www/e-mail
/// autolink literals (including mailto:/xmpp:), links, images, blockquotes, GitHub
/// alerts (`> [!NOTE]` etc.), DocC asides (`> Tip:`), unordered/ordered lists,
/// task lists, fenced/indented code blocks, pipe tables with alignment,
/// horizontal rules, hard/soft line breaks, link reference definitions, setext
/// headings, and escape sequences.
///
/// Usage:
/// ```swift
/// let html = MarkdownToHTML.convert("# Hello\n\nThis is **bold**.")
/// let text = MarkdownToHTML.stripToPlainText("**bold** and [link](https://example.com)")
/// ```
public enum MarkdownToHTML {

	// MARK: - Public API

	/// Rendering options, re-exported from ``SwiftMarkdownHTMLRenderer/Options``.
	///
	/// Pass ``SwiftMarkdownHTMLRenderer/Options/passThroughRawHTML`` to emit raw
	/// HTML embedded in the Markdown verbatim instead of escaping it.
	public typealias Options = SwiftMarkdownHTMLRenderer.Options

	/// Converts a Markdown string to an HTML fragment.
	///
	/// Inputs that don't use the `[^id]` / `[^id]: …` footnote syntax round-trip
	/// through swift-markdown's renderer unchanged — the footnote layer's fast
	/// path skips straight to ``SwiftMarkdownHTMLRenderer/convert(_:options:)``.
	/// Inputs that do use it get definitions extracted, references rewritten in
	/// the AST, and a `<div class="footnote-definition">` block appended.
	public static func convert(_ markdown: String, options: Options = []) -> String {
		MarkdownFootnoteRenderer.convert(markdown, options: options)
	}

	/// Returns the plain-text content of the first top-level heading.
	///
	/// Parsed with `.disableSmartOpts` like every other entry point, so an
	/// inferred document title keeps the literal source punctuation the
	/// rendered body keeps — `--` does not become an en dash here while
	/// staying `--` in the text under it.
	///
	/// - Parameter stripHeadingID: Drops a trailing `{#id}` attribute, for output
	///   rendered with ``SwiftMarkdownHTMLRenderer/Options/headingIDs`` (which hides it).
	public static func firstHeadingPlainText(_ markdown: String, stripHeadingID: Bool = false) -> String? {
		let document = Document(parsing: markdown, options: [.disableSmartOpts])
		for child in document.children {
			guard let heading = child as? Heading else { continue }
			var text = swiftMarkdownPlainText(of: heading).trimmingCharacters(in: .whitespacesAndNewlines)
			if stripHeadingID { text = SwiftMarkdownHTMLRenderer.splitHeadingID(text).text }
			if !text.isEmpty { return text }
		}
		return nil
	}

	/// The document's first block when it is a heading: its level, the source lines it spans
	/// (1-based, a setext heading's underline included; `\r\n` and a lone `\r` each end a line)
	/// and its plain text as ``firstHeadingPlainText(_:stripHeadingID:)`` reads it.
	/// Nil when another block comes first.
	public static func openingHeading(_ markdown: String, stripHeadingID: Bool = false) -> (level: Int, lines: ClosedRange<Int>, text: String)? {
		let document = Document(parsing: markdown, options: [.disableSmartOpts])
		guard let heading = document.child(at: 0) as? Heading, let start = heading.range?.lowerBound.line else { return nil }
		var text = swiftMarkdownPlainText(of: heading).trimmingCharacters(in: .whitespacesAndNewlines)
		if stripHeadingID { text = SwiftMarkdownHTMLRenderer.splitHeadingID(text).text }
		// cmark's end position of a setext heading can reach into the next block, so the
		// lines are read from the source: an ATX heading is one line, a setext one ends at
		// its underline, the first line of only `=` or `-` (a paragraph line can't be one).
		let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
			.split(separator: "\n", omittingEmptySubsequences: false)
		guard start <= lines.count else { return nil }
		if lines[start - 1].range(of: #"^ {0,3}#{1,6}([ \t]|$)"#, options: .regularExpression) != nil {
			return (heading.level, start...start, text)
		}
		guard let end = lines[start...].firstIndex(where: { $0.range(of: #"^ {0,3}(=+|-+)[ \t]*$"#, options: .regularExpression) != nil }) else { return nil }
		return (heading.level, start...(end + 1), text)
	}

	/// Default stylesheet for Markdown HTML output.
	///
	/// Provides sensible styling for all supported elements: body, headings, paragraphs,
	/// lists, blockquotes, code blocks, tables, images, and horizontal rules.
	public static let defaultStylesheet = """
	body {
	    font-family: -apple-system, "Helvetica Neue", Arial, sans-serif;
	    font-size: 11pt;
	    line-height: 1.6;
	    color: #222;
	    max-width: 960px;
	    margin: 0 auto;
	    padding: 2em;
	}
	h1, h2, h3, h4, h5, h6 { font-weight: 600; margin: 1.2em 0 0.4em; line-height: 1.3; }
	h1 { font-size: 2em; border-bottom: 2px solid #ddd; padding-bottom: 0.2em; }
	h2 { font-size: 1.5em; border-bottom: 1px solid #eee; padding-bottom: 0.1em; }
	h3 { font-size: 1.25em; }
	p { margin: 0.6em 0; }
	ul, ol { margin: 0.6em 0; padding-left: 1.8em; }
	li { margin: 0.2em 0; }
	blockquote { border-left: 4px solid #ccc; padding: 0.3em 1em; margin: 0.6em 0; color: #555; }
	\(MarkdownAlertLayout.css)
	code {
	    font-family: "SFMono-Regular", Consolas, "Liberation Mono", Menlo, monospace;
	    font-size: 0.88em; background: #f5f5f5; border: 1px solid #e0e0e0;
	    border-radius: 3px; padding: 0.1em 0.4em;
	}
	pre {
	    background: #f5f5f5; border: 1px solid #e0e0e0; border-radius: 4px;
	    padding: 0.8em; margin: 0.8em 0; overflow: auto; line-height: 1.2;
	    font-size: 10pt; white-space: pre-wrap; word-break: break-all;
	}
	pre code { background: none; border: none; padding: 0; font-size: inherit; }
	table { border-collapse: collapse; margin: 0.8em 0; font-size: 0.95em; max-width: calc(100% - 2px); }
	th, td {
	    border: 1px solid #999;
	    padding: 0.4em 0.7em;
	    text-align: left;
	    overflow-wrap: break-word;
	    word-break: normal;
	    min-width: 4em;
	}
	/* An empty cell keeps a line's height, so fill-in rows have room to write in. */
	th:empty::after, td:empty::after { content: "\\00a0"; }
	/* Fixed per-cell minimums must not push wide tables outside the viewport. Columns still
	   size by content, so a word only breaks if it alone is wider than that. */
	table.wide-table {
	    width: calc(100% - 2px);
	}
	table.wide-table th,
	table.wide-table td {
	    min-width: 0;
	    padding: 0.3em;
	}
	table:has(tr > :nth-child(8)) {
	    width: calc(100% - 2px);
	}
	table:has(tr > :nth-child(8)) th,
	table:has(tr > :nth-child(8)) td {
	    min-width: 0;
	    padding: 0.3em;
	}
	/* On screen a wide table scrolls rather than widening the page; print fits
	   it to the page instead (see the WebKit print preparation). */
	@media screen {
	    table.wide-table,
	    table:has(tr > :nth-child(8)) {
	        display: block;
	        overflow-x: auto;
	    }
	}
	th { background: #dcdcdc; font-weight: 600; }
	tr:nth-child(even) td { background: #f9f9f9; }
	img { max-width: 100%; height: auto; }
	hr { border: none; border-top: 1px solid #ddd; margin: 1.2em 0; }
	a { color: #0366d6; overflow-wrap: break-word; }
	/* A stylesheet that turns on hyphens: auto must not add hyphens to URLs or code. */
	a, code, pre { -webkit-hyphens: manual; hyphens: manual; }
	del { color: #777; }
	li.task-list-item { list-style: none; margin-left: -1.2em; }
	li.task-list-item input[type="checkbox"] { margin-right: 0.4em; vertical-align: middle; }
	sup a { text-decoration: none; }
	.footnote-definition {
	    margin: 0.8em 0;
	    font-size: 0.95em;
	}
	.footnote-definition p { margin: 0.4em 0; }
	"""

	/// Converts a Markdown string to a complete HTML document.
	///
	/// Wraps the converted fragment in `<!DOCTYPE html><html>…</html>` with a
	/// `<style>` block. Uses ``defaultStylesheet`` when no custom stylesheet is provided.
	///
	/// - Parameters:
	///   - markdown: The Markdown source text.
	///   - stylesheet: CSS to include in a `<style>` tag. Defaults to ``defaultStylesheet``.
	///   - options: Rendering options forwarded to ``convert(_:options:)``.
	/// - Returns: A complete HTML document string.
	public static func document(
		_ markdown: String, stylesheet: String? = nil, options: Options = [], title: String = "Untitled"
	) -> String {
		let body = convert(markdown, options: options)
		let css = stylesheet ?? defaultStylesheet
		return """
		<!DOCTYPE html>
		<html>
		<head>
		<meta charset="utf-8">
		<title>\(escapeHTMLText(title))</title>
		<style>
		\(css)
		</style>
		</head>
		<body>
		\(body)
		</body>
		</html>
		"""
	}

	private static func escapeHTMLText(_ value: String) -> String {
		value
			.replacingOccurrences(of: "&", with: "&amp;")
			.replacingOccurrences(of: "<", with: "&lt;")
			.replacingOccurrences(of: ">", with: "&gt;")
	}

	/// Strips Markdown formatting to produce plain text.
	public static func stripToPlainText(_ markdown: String) -> String {
		var text = markdown

		// Remove images ![alt](url) → alt
		text = text.replacingOccurrences(
			of: #"!\[([^\]]*)\]\([^\)]+\)"#,
			with: "$1",
			options: .regularExpression
		)

		// Convert links [text](url) → text
		text = text.replacingOccurrences(
			of: #"\[([^\]]+)\]\([^\)]+\)"#,
			with: "$1",
			options: .regularExpression
		)

		// Remove bold/italic markers
		text = text.replacingOccurrences(
			of: #"\*\*(.+?)\*\*"#,
			with: "$1",
			options: .regularExpression
		)
		text = text.replacingOccurrences(
			of: #"__(.+?)__"#,
			with: "$1",
			options: .regularExpression
		)
		text = text.replacingOccurrences(
			of: #"\*(.+?)\*"#,
			with: "$1",
			options: .regularExpression
		)
		text = text.replacingOccurrences(
			of: #"_(.+?)_"#,
			with: "$1",
			options: .regularExpression
		)

		// Remove inline code backticks
		text = text.replacingOccurrences(
			of: #"`(.+?)`"#,
			with: "$1",
			options: .regularExpression
		)

		// Strip heading markers
		text = text.replacingOccurrences(
			of: #"(?m)^#{1,6}\s+"#,
			with: "",
			options: .regularExpression
		)

		// Strip blockquote markers
		text = text.replacingOccurrences(
			of: #"(?m)^>\s?"#,
			with: "",
			options: .regularExpression
		)

		// Strip horizontal rules
		text = text.replacingOccurrences(
			of: #"(?m)^[-*_]{3,}\s*$"#,
			with: "---",
			options: .regularExpression
		)

		return text
	}
}
