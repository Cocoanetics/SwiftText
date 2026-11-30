import Foundation
import Testing
@testable import SwiftTextCLI

@Suite("render print stylesheet hyphenation")
struct LinkHyphenationTests {
	/// #278: links and code opt out of hyphenation before the user stylesheet, so
	/// `p { hyphens: auto; }` leaves them alone and `a { hyphens: auto; }` still wins.
	@Test("links and code keep hyphens: manual ahead of the user stylesheet")
	func linksAndCodeOptOut() throws {
		let html = markdownToHTML("[link](https://example.com)", paper: .a4, landscape: false, extraCSS: "p { hyphens: auto; }")
		let rule = try #require(html.range(of: "a, code, pre { -webkit-hyphens: manual; hyphens: manual; }"))
		#expect(html.contains("a { color: #0366d6; overflow-wrap: break-word; }"))
		let user = try #require(html.range(of: "/* User stylesheet */"))
		#expect(rule.upperBound < user.lowerBound)
	}
}
