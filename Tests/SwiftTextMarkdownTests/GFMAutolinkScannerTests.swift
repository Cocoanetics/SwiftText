import Testing
@testable import SwiftTextMarkdown

@Suite("GFM autolink scanner")
struct GFMAutolinkScannerTests {

	@Test(arguments: [
		("https://example.com/path", "https://example.com/path"),
		("HTTP://example.com/path", "HTTP://example.com/path"),
		("www.example.com/path", "http://www.example.com/path"),
		("jane.doe+tag@example.com", "mailto:jane.doe+tag@example.com"),
		("a.b-c_d@sub_domain.example", "mailto:a.b-c_d@sub_domain.example"),
		("https://sub_domain.example.com/path", "https://sub_domain.example.com/path")
	])
	func literalKinds(source: String, href: String) {
		#expect(segments(in: Substring(source)) == [.link(source, href)])
	}

	@Test(arguments: [
		"plain text without a candidate",
		"https://localhost",
		"www.x_y.z_w",
		"https://example_com.org/path",
		"https://example.c_om/path",
		"https://example.com_/path",
		"https://.example.com/path",
		"https://example..com/path",
		"person@localhost",
		"person@example..com",
		"person@example.com-",
		"person@example.com_"
	])
	func invalidDomainsRemainText(source: String) {
		#expect(segments(in: Substring(source)) == [.text(source)])
	}

	@Test(arguments: ["https://example.com", "https://example.com/path"],
	      [".", ",", "?", "!", ":", "*", "_", "~", "?!.,:*_~"])
	func trailingPunctuation(url: String, suffix: String) {
		#expect(segments(in: Substring(url + suffix)) == [.link(url, url), .text(suffix)])
	}

	@Test(arguments: [
		("https://example.com_&name;)", "https://example.com", "_&name;)"),
		("https://example.com/path&name;", "https://example.com/path", "&name;"),
		("https://example.com/path&name1;", "https://example.com/path", "&name1;"),
		("https://example.com/path&one;&two;.,", "https://example.com/path", "&one;&two;.,"),
		("https://example.com/path&name;)", "https://example.com/path", "&name;)"),
		("https://example.com/path&#12;", "https://example.com/path&#12;", ""),
		("https://example.com/path&name_;", "https://example.com/path&name_;", ""),
		("https://example.com/path&;", "https://example.com/path&;", ""),
		("https://example.com/path;", "https://example.com/path;", "")
	])
	func entityLookingSuffix(source: String, link: String, suffix: String) {
		let expected: [Segment] = suffix.isEmpty ? [.link(link, link)] : [.link(link, link), .text(suffix)]
		#expect(segments(in: Substring(source)) == expected)
	}

	@Test(arguments: [
		("https://example.com/Foo_(bar)", "https://example.com/Foo_(bar)", ""),
		("https://example.com/Foo_(bar))).", "https://example.com/Foo_(bar)", "))."),
		("https://example.com/path))+ok", "https://example.com/path))+ok", ""),
		("https://example.com/path((a)", "https://example.com/path((a)", "")
	])
	func balancedParentheses(source: String, link: String, suffix: String) {
		let expected: [Segment] = suffix.isEmpty ? [.link(link, link)] : [.link(link, link), .text(suffix)]
		#expect(segments(in: Substring(source)) == expected)
	}

	@Test(arguments: [" ", "\t", "\n", "*", "_", "~", "("])
	func allowedStarts(prefix: String) {
		let url = "https://example.com"
		#expect(segments(in: Substring(prefix + url)) == [.text(prefix), .link(url, url)])
	}

	@Test(arguments: ["word", ":", "/", "[", "$", "é"])
	func excludedStarts(prefix: String) {
		let source = prefix + "https://example.com"
		#expect(segments(in: Substring(source)) == [.text(source)])
	}

	@Test func mixedLinksPreserveInterveningText() {
		let source = "👋 https://example.com/a<plain www.example.com, jane@example.com."
		#expect(segments(in: Substring(source)) == [
			.text("👋 "),
			.link("https://example.com/a", "https://example.com/a"),
			.text("<plain "),
			.link("www.example.com", "http://www.example.com"),
			.text(", "),
			.link("jane@example.com", "mailto:jane@example.com"),
			.text(".")
		])
	}

	@Test func nonzeroSubstringStartIsAValidBoundary() {
		let source = "prefixhttps://example.com/path suffix"
		let start = source.index(source.startIndex, offsetBy: 6)
		let end = source.index(source.endIndex, offsetBy: -7)
		#expect(segments(in: source[start..<end]) == [
			.link("https://example.com/path", "https://example.com/path")
		])
	}

	@Test func repeatedInvalidCandidatesRemainText() {
		let source = String(repeating: "(https://localhost", count: 1_000)
		#expect(segments(in: Substring(source)) == [.text(source)])
	}

	private enum Segment: Equatable {
		case text(String)
		case link(String, String)
	}

	private func segments(in source: Substring) -> [Segment] {
		GFMAutolinkScanner.segments(in: source).map { segment in
			switch segment {
			case .text(let text): .text(String(text))
			case .link(let text, let href): .link(String(text), href)
			}
		}
	}
}
