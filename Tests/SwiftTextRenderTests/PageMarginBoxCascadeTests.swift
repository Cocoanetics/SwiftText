import Testing
import SwiftTextCSS
@testable import SwiftTextRender

@Suite("Page margin box cascade")
struct PageMarginBoxCascadeTests {
	private func resolve(_ css: String) -> [ResolvedMarginBox] {
		resolveMarginBoxes(parsePageRules([css]), pageIndex: 0, totalPages: 1,
		                   rootStyle: .initial, rootFontSize: ComputedStyle.initial.fontSize)
	}

	@Test("Importance outranks specificity for content and typography")
	func importance() throws {
		let boxes = resolve("""
		@page { @top-left { content: 'important' !important; font-size: 12pt !important; color: red !important; } }
		@page :first { @top-left { content: 'normal'; font-size: 20pt; color: blue; } }
		""")
		let box = try #require(boxes.first)
		#expect(box.text == "important")
		#expect(box.style.fontSize == 16)
		#expect(box.style.color == RGBA(1, 0, 0, 1))
	}

	@Test("Important content none suppresses a later, more specific box")
	func importantSuppression() {
		#expect(resolve("""
		@page { @top-left { content: none !important; } }
		@page :first { @top-left { content: 'normal'; } }
		""").isEmpty)
	}

	@Test("Equal importance retains specificity and source order", arguments: ["", " !important"])
	func equalImportance(priority: String) throws {
		let box = try #require(resolve("""
		@page :first { @top-left { content: 'first'\(priority); font-size: 10pt\(priority); } }
		@page :first { @top-left { content: 'last'\(priority); font-size: 12pt\(priority); } }
		@page { @top-left { content: 'base'\(priority); font-size: 20pt\(priority); } }
		""").first)
		#expect(box.text == "last")
		#expect(box.style.fontSize == 16)
	}

	@Test("Importance is applied before expanding font-variant shorthands", arguments: [false, true])
	func shorthand(importantShorthand: Bool) throws {
		let declarations = importantShorthand
			? "font-variant: small-caps !important; font-variant-caps: normal;"
			: "font-variant-caps: small-caps !important; font-variant: normal;"
		let box = try #require(resolve("@page { @top-left { content: 'text'; \(declarations) } }").first)
		#expect(box.style.fontVariantCaps == .smallCaps)
	}
}
