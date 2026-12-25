// swift-tools-version:6.3
import PackageDescription
import Foundation

// When SWIFTTEXT_PORTABLE_ONLY=1, the manifest is trimmed to the pure-Swift,
// Foundation-only targets and their tests — the surface with no libxml2
// (SwiftTextHTML / SwiftTextRender) and no libarchive (SwiftTextDOCX /
// SwiftTextPages) dependency. This lets CI *run* the portable unit tests on
// platforms where those native dependencies aren't readily available — Windows
// and the Android cross-compile SDK — instead of only build-checking the
// Markdown core. A plain `swift build` / `swift test` is completely unchanged.
let portableOnly = ProcessInfo.processInfo.environment["SWIFTTEXT_PORTABLE_ONLY"] == "1"

// Targets (and their test targets) that depend only on Foundation + swift-markdown.
let portableTargetNames: Set<String> = [
	"SwiftTextCore",
	"SwiftTextMarkdown",
	"SwiftTextAttributedString",
	"SwiftTextPDFWriter",
	"SwiftTextOpenType",
	"SwiftTextCSS",
	"SwiftTextCoreTests",
	"SwiftTextMarkdownTests",
	"SwiftTextAttributedStringTests",
	"SwiftTextPDFWriterTests",
	"SwiftTextOpenTypeTests",
	"SwiftTextCSSTests"
]

// A platform may need to drop a portable target it can't yet link. The Windows
// toolchain provides the AttributedString *API* (it compiles) but doesn't export
// the `_FoundationCollections.BigString` symbols that back its storage, so
// SwiftTextAttributedString fails at link there (swiftlang/swift#88132 — a
// compiler-side fix). Linux and Android link it fine. SWIFTTEXT_PORTABLE_EXCLUDE
// is a comma-separated list of target/test/product names to drop from the subset.
let portableExclude = Set(
	(ProcessInfo.processInfo.environment["SWIFTTEXT_PORTABLE_EXCLUDE"] ?? "")
		.split(separator: ",")
		.map { $0.trimmingCharacters(in: .whitespaces) }
		.filter { !$0.isEmpty }
)
let effectivePortableNames = portableTargetNames.subtracting(portableExclude)

// Vision/PDFKit/AppKit/WebKit are Apple-only. The OCR and PDF-extraction targets
// (and their `swifttext` subcommands) exist only on macOS; the `swifttext`
// executable itself is now cross-platform (see cliTargets/cliProducts below).
//
// NOTE: `#if os(macOS)` here is evaluated on the *host* running SwiftPM, not the
// build target. Cross-compiling to iOS/Linux/Windows *from a Mac* still takes the
// macOS branch, so the CLI sources gate Apple frameworks internally with their own
// `#if os(macOS)`. A native Linux/Windows SwiftPM host takes the `!os(macOS)`
// branch and simply drops the OCR/PDF targets.
#if !os(macOS)
let macOSProducts: [Product] = []
let macOSTargets: [Target] = []
let swiftTextExtraDeps: [Target.Dependency] = []
let ocrTestDeps: [Target.Dependency] = []
// The CLI links the Vision/PDFKit-backed OCR + PDF-extraction targets only on macOS.
let cliMacOSDeps: [Target.Dependency] = []
#else
let macOSProducts: [Product] = [
	.library(name: "SwiftTextOCR", targets: ["SwiftTextOCR"]),
	.library(name: "SwiftTextPDF", targets: ["SwiftTextPDF"])
]
let macOSTargets: [Target] = [
	.target(
		name: "SwiftTextOCR",
		dependencies: ["SwiftTextMarkdown"],
		path: "Sources/SwiftTextOCR"
	),
	.target(
		name: "SwiftTextPDF",
		dependencies: ["SwiftTextOCR"],
		path: "Sources/SwiftTextPDF"
	),
	.testTarget(
		name: "SwiftTextOCRTests",
		dependencies: [
			"SwiftTextOCR",
			"SwiftTextPDF",
			.product(name: "Markdown", package: "swift-markdown")
		],
		path: "Tests/SwiftTextOCRTests"
	)
]
let swiftTextExtraDeps: [Target.Dependency] = [
	.target(name: "SwiftTextOCR", condition: .when(traits: ["OCR"])),
	.target(name: "SwiftTextPDF", condition: .when(traits: ["PDF"]))
]
let ocrTestDeps: [Target.Dependency] = []
let cliMacOSDeps: [Target.Dependency] = ["SwiftTextOCR", "SwiftTextPDF"]
#endif

// The cross-platform `swifttext` CLI. It builds on macOS, Linux, and Windows:
// the OCR/Overlay subcommands and the WebKit PDF engine are gated inside the
// sources to macOS, and the OCR/PDF target dependencies are added only there
// (cliMacOSDeps). Off macOS the `pdf`/`render` commands default to the pure-Swift
// SwiftTextRender engine (no WebKit). SwiftTextHTML/SwiftTextRender need libxml2
// (Linux: libxml2-dev; Windows: vcpkg), which the CLI trait pulls in transitively.
let cliProducts: [Product] = [
	.executable(name: "swifttext", targets: ["SwiftTextCLI"])
]
let cliTargets: [Target] = [
	.executableTarget(
		name: "SwiftTextCLI",
		dependencies: [
			"SwiftTextHTML",
			"SwiftTextDOCX",
			"SwiftTextEPUB",
			"SwiftTextMarkdown",
			"SwiftTextPages",
			"SwiftTextNumbers",
			"SwiftTextKeynote",
			"SwiftTextRender",
			.product(name: "ArgumentParser", package: "swift-argument-parser", condition: .when(traits: ["CLI"]))
		] + cliMacOSDeps,
		path: "Sources/SwiftTextCLI",
		plugins: [
			.plugin(name: "VersionGeneratorPlugin")
		]
	),
	.plugin(
		name: "VersionGeneratorPlugin",
		capability: .buildTool()
	),
	.testTarget(
		name: "SwiftTextCLITests",
		dependencies: [
			"SwiftTextCLI",
			.product(name: "ArgumentParser", package: "swift-argument-parser", condition: .when(traits: ["CLI"]))
		] + cliMacOSDeps,
		path: "Tests/SwiftTextCLITests"
	)
]

// HTML parsing comes from XMLKit's HTMLParser module (libxml2-backed,
// cross-platform — Linux needs libxml2-dev/pkg-config, vcpkg on Windows).
// SwiftTextMarkdown is platform-agnostic (built on swift-cmark), so it ships
// alongside SwiftTextHTML rather than being gated by it.
// SwiftTextAttributedString (Markdown → portable AttributedText) is likewise
// platform-agnostic and always available — its NSAttributedString bridge is
// gated internally by `#if canImport(UIKit)/AppKit`.
let htmlProducts: [Product] = [
	.library(name: "SwiftTextHTML", targets: ["SwiftTextHTML"]),
	.library(name: "SwiftTextMarkdown", targets: ["SwiftTextMarkdown"]),
	.library(name: "SwiftTextAttributedString", targets: ["SwiftTextAttributedString"])
]
let htmlTargets: [Target] = [
	.target(
		name: "SwiftTextHTML",
		dependencies: [
			// HTML must be active wherever SwiftTextHTML compiles; the CLI default
			// trait transitively enables it for plain `swift build`.
			.product(name: "HTMLParser", package: "XMLKit", condition: .when(traits: ["HTML"])),
			"SwiftTextMarkdown",
			// The HTML→Markdown path builds a swift-markdown AST from the DOM and
			// renders it with MarkupFormatter, so it needs the Markdown module
			// directly (not just transitively via SwiftTextMarkdown). swift-markdown
			// is platform-agnostic and always resolved, so this isn't trait-gated.
			.product(name: "Markdown", package: "swift-markdown")
		],
		path: "Sources/SwiftTextHTML"
	),
	.target(
		name: "SwiftTextMarkdown",
		dependencies: [
			.product(name: "Markdown", package: "swift-markdown")
		],
		path: "Sources/SwiftTextMarkdown"
	),
	.target(
		name: "SwiftTextAttributedString",
		dependencies: [
			"SwiftTextMarkdown",
			.product(name: "Markdown", package: "swift-markdown")
		],
		path: "Sources/SwiftTextAttributedString"
	),
	.testTarget(
		name: "SwiftTextHTMLTests",
		dependencies: ["SwiftTextHTML", "SwiftTextMarkdown", "SwiftTextCore"],
		path: "Tests/SwiftTextHTMLTests",
		resources: [
			.process("Resources")
		]
	),
	.testTarget(
		name: "SwiftTextMarkdownTests",
		dependencies: ["SwiftTextMarkdown"],
		path: "Tests/SwiftTextMarkdownTests"
	),
	.testTarget(
		name: "SwiftTextAttributedStringTests",
		dependencies: ["SwiftTextAttributedString"],
		path: "Tests/SwiftTextAttributedStringTests"
	)
]

let swiftTextHTMLDeps: [Target.Dependency] = [
	.target(name: "SwiftTextHTML", condition: .when(traits: ["HTML"]))
]

let packageProducts: [Product] = [
	.library(
		name: "SwiftText",
		targets: ["SwiftText"]
	),
	.library(
		name: "SwiftTextCore",
		targets: ["SwiftTextCore"]
	),
	.library(
		name: "SwiftTextDOCX",
		targets: ["SwiftTextDOCX"]
	),
	.library(
		name: "SwiftTextEPUB",
		targets: ["SwiftTextEPUB"]
	),
	.library(
		name: "SwiftTextPages",
		targets: ["SwiftTextPages"]
	),
	// Shared iWork (IWA) read core: Snappy, Protobuf, the .iwa container/object
	// store, and the TST table decoder — the foundation both SwiftTextPages and
	// SwiftTextNumbers build on.
	.library(
		name: "SwiftTextIWA",
		targets: ["SwiftTextIWA"]
	),
	.library(
		name: "SwiftTextNumbers",
		targets: ["SwiftTextNumbers"]
	),
	.library(
		name: "SwiftTextKeynote",
		targets: ["SwiftTextKeynote"]
	),
	// Cross-platform HTML/CSS → PDF rendering engine (a port of WeasyPrint).
	// SwiftTextPDFWriter is the Foundation-only PDF output substrate (a port of
	// pydyf); it is always available because it has no external dependencies.
	.library(
		name: "SwiftTextPDFWriter",
		targets: ["SwiftTextPDFWriter"]
	),
	// Pure-Swift OpenType/TrueType reader (font metrics + embeddable bytes),
	// the replacement for fontconfig/HarfBuzz. Foundation-only, always available.
	.library(
		name: "SwiftTextOpenType",
		targets: ["SwiftTextOpenType"]
	),
	// CSS Syntax Level 3 tokenizer + parser (a port of tinycss2).
	// Foundation-only, always available.
	.library(
		name: "SwiftTextCSS",
		targets: ["SwiftTextCSS"]
	),
	// The cross-platform HTML/CSS → PDF rendering engine itself: box tree,
	// layout, and drawing over the CSS/OpenType/PDF-writer foundations.
	.library(
		name: "SwiftTextRender",
		targets: ["SwiftTextRender"]
	)
] + htmlProducts + macOSProducts + cliProducts

let swiftTextDependencies: [Target.Dependency] = [
	.target(name: "SwiftTextDOCX", condition: .when(traits: ["DOCX"])),
	.target(name: "SwiftTextPages", condition: .when(traits: ["PAGES"])),
	// Platform-agnostic and dependency-light, so always linked (not trait-gated).
	"SwiftTextAttributedString"
] + swiftTextHTMLDeps + swiftTextExtraDeps

let packageTargets: [Target] = [
	.target(
		name: "SwiftTextCore",
		path: "Sources/SwiftTextCore"
	),
	.target(
		name: "SwiftText",
		dependencies: swiftTextDependencies,
		path: "Sources/SwiftText"
	),
	.target(
		name: "SwiftTextDOCX",
		dependencies: [
			"SwiftTextMarkdown",
			// Markdown → DOCX walks a swift-markdown AST (MarkdownDocxBuilder).
			.product(name: "Markdown", package: "swift-markdown"),
			// DOCX must be active wherever SwiftTextDOCX compiles; the CLI trait
			// transitively enables it, so listing CLI here would be redundant.
			.product(name: "Archive", package: "swift-archive", condition: .when(traits: ["DOCX"])),
			// The libarchive-backed container writer, shared with SwiftTextEPUB.
			"SwiftTextZip",
			// Shared dependency-free utilities (ImageDimensions). No external product,
			// so no trait condition is needed.
			"SwiftTextCore"
		],
		path: "Sources/SwiftTextDOCX"
	),
	.target(
		name: "SwiftTextEPUB",
		dependencies: [
			"SwiftTextMarkdown",
			.product(name: "Markdown", package: "swift-markdown"),
			// The libarchive-backed container writer, shared with SwiftTextDOCX.
			"SwiftTextZip",
			// Shared dependency-free utilities (ImageDimensions); see SwiftTextDOCX.
			"SwiftTextCore"
		],
		path: "Sources/SwiftTextEPUB"
	),
	// ZIP container *writing* for `.docx` (OPC) and `.epub` (OCF), over libarchive.
	// Shared by SwiftTextDOCX and SwiftTextEPUB, so the condition lists both traits
	// — `.when(traits:)` is any-of as of the 6.3 tools version, so either one alone
	// pulls libarchive in. (iWork writing does not use this: `.pages` needs
	// byte-exact stored entries, which libarchive's always-streaming ZIP writer
	// cannot emit — see SwiftTextPages/StoredZipWriter.)
	.target(
		name: "SwiftTextZip",
		dependencies: [
			.product(name: "Archive", package: "swift-archive", condition: .when(traits: ["DOCX", "EPUB"]))
		],
		path: "Sources/SwiftTextZip"
	),
	// Shared iWork (IWA) read core. Snappy and Protocol Buffers decoding are
	// implemented in-target; libarchive (the .iwa container is a Zip archive)
	// is the only external dependency, gated by PAGES on the same reasoning as
	// SwiftTextDOCX — the CLI default trait enables PAGES transitively.
	.target(
		name: "SwiftTextIWA",
		dependencies: [
			.product(name: "Archive", package: "swift-archive", condition: .when(traits: ["PAGES"]))
		],
		path: "Sources/SwiftTextIWA"
	),
	.target(
		name: "SwiftTextPages",
		dependencies: [
			// The shared IWA read core (Snappy/Protobuf/container/object store/TST
			// table decoder), which also carries the libarchive dependency.
			"SwiftTextIWA",
			// Markdown → Pages writing parses with swift-markdown and reuses the
			// shared plain-text helper. Both are platform-agnostic and always
			// resolved (as in SwiftTextDOCX), so they are not trait-gated.
			"SwiftTextMarkdown",
			.product(name: "Markdown", package: "swift-markdown"),
			// Shared dependency-free utilities (ImageDimensions); see SwiftTextDOCX.
			"SwiftTextCore"
		],
		path: "Sources/SwiftTextPages"
	),
	// Apple Numbers reader: sheets of tables to Markdown/HTML/JSON/TSV. Reuses the
	// IWA core and the shared TST table decoder; no Pages dependency.
	.target(
		name: "SwiftTextNumbers",
		dependencies: ["SwiftTextIWA"],
		path: "Sources/SwiftTextNumbers"
	),
	// Apple Keynote reader: deck slide text (title/body/notes) to Markdown/JSON/text.
	// Navigates the slide graph structurally via the IWA core; no Pages dependency.
	.target(
		name: "SwiftTextKeynote",
		dependencies: ["SwiftTextIWA"],
		path: "Sources/SwiftTextKeynote"
	),
	.testTarget(
		name: "SwiftTextDOCXTests",
		// The tests read written `.docx` files back through libarchive to assert on
		// their parts, so they link the Archive product directly (same DOCX gating).
		dependencies: [
			"SwiftTextDOCX",
			"SwiftTextZip",
			.product(name: "Archive", package: "swift-archive", condition: .when(traits: ["DOCX"]))
		],
		path: "Tests/SwiftTextDOCXTests",
		resources: [
			.process("Resources")
		]
	),
	.testTarget(
		name: "SwiftTextEPUBTests",
		dependencies: ["SwiftTextEPUB", "SwiftTextMarkdown"],
		path: "Tests/SwiftTextEPUBTests"
	),
	.testTarget(
		name: "SwiftTextPagesTests",
		dependencies: ["SwiftTextPages", "SwiftTextIWA"],
		path: "Tests/SwiftTextPagesTests",
		resources: [
			.process("Resources")
		]
	),
	.testTarget(
		name: "SwiftTextNumbersTests",
		dependencies: ["SwiftTextNumbers", "SwiftTextIWA"],
		path: "Tests/SwiftTextNumbersTests",
		resources: [
			.process("Resources")
		]
	),
	.testTarget(
		name: "SwiftTextKeynoteTests",
		dependencies: ["SwiftTextKeynote", "SwiftTextIWA"],
		path: "Tests/SwiftTextKeynoteTests",
		resources: [
			.process("Resources")
		]
	),
	.testTarget(
		name: "SwiftTextCoreTests",
		dependencies: ["SwiftTextCore"],
		path: "Tests/SwiftTextCoreTests"
	),
	// Cross-platform HTML/CSS → PDF rendering engine (a port of WeasyPrint).
	.target(
		name: "SwiftTextPDFWriter",
		path: "Sources/SwiftTextPDFWriter"
	),
	.testTarget(
		name: "SwiftTextPDFWriterTests",
		dependencies: ["SwiftTextPDFWriter"],
		path: "Tests/SwiftTextPDFWriterTests"
	),
	.target(
		name: "SwiftTextOpenType",
		path: "Sources/SwiftTextOpenType"
	),
	.testTarget(
		name: "SwiftTextOpenTypeTests",
		dependencies: ["SwiftTextOpenType"],
		path: "Tests/SwiftTextOpenTypeTests"
	),
	.target(
		name: "SwiftTextCSS",
		path: "Sources/SwiftTextCSS"
	),
	.testTarget(
		name: "SwiftTextCSSTests",
		dependencies: ["SwiftTextCSS"],
		path: "Tests/SwiftTextCSSTests"
	),
	// The rendering engine. Depends on SwiftTextHTML (the libxml2-backed DOM,
	// like SwiftTextCLI) plus the cross-platform CSS/OpenType/PDF foundations.
	.target(
		name: "SwiftTextRender",
		dependencies: [
			"SwiftTextHTML",
			// The book-part nesting the PDF outline shares with the EPUB and --toc.
			"SwiftTextMarkdown",
			"SwiftTextCSS",
			"SwiftTextOpenType",
			"SwiftTextPDFWriter"
		],
		path: "Sources/SwiftTextRender"
	),
	.testTarget(
		name: "SwiftTextRenderTests",
		dependencies: ["SwiftTextRender", "SwiftTextHTML", "SwiftTextCSS", "SwiftTextPDFWriter"],
		path: "Tests/SwiftTextRenderTests"
	)
] + htmlTargets + macOSTargets + cliTargets

let allTraits: Set<Trait> = [
	.trait(name: "OCR", description: "Image OCR support"),
	.trait(name: "HTML", description: "HTML parsing"),
	.trait(name: "PDF", description: "PDF text extraction", enabledTraits: ["OCR"]),
	.trait(name: "DOCX", description: "DOCX extraction"),
	.trait(name: "EPUB", description: "EPUB generation"),
	.trait(name: "PAGES", description: "Pages (iWork) extraction"),
	// CLI enables DOCX, PAGES, and HTML because SwiftTextCLI links
	// SwiftTextDOCX, SwiftTextPages, and SwiftTextHTML, whose external products
	// (libarchive's Archive, XMLKit's HTMLParser) are guarded by those traits.
	.trait(name: "CLI", description: "swifttext command-line tool dependencies", enabledTraits: ["DOCX", "EPUB", "PAGES", "HTML"]),
	// "CLI" must be a default trait: the SwiftTextCLI and SwiftTextDOCX targets are
	// always part of the manifest, so a plain `swift build` needs their external
	// products (ArgumentParser, Archive) active to compile. Consumers that
	// specify explicit traits (e.g. ["HTML"]) drop the defaults, which lets SwiftPM
	// prune both packages from their dependency resolution.
	.default(enabledTraits: ["OCR", "CLI"])
]

let allDependencies: [Package.Dependency] = [
	.package(url: "https://github.com/apple/swift-argument-parser", from: "1.3.0"),
	// libarchive (vendored as C sources, not a system library) behind a thin Swift
	// wrapper — the Zip *reader* for the DOCX/EPUB/iWork containers. Replaces
	// ZIPFoundation, which had to be pinned to an untagged `development` HEAD to
	// build on Windows (weichsel/ZIPFoundation#380). `GzipSupport` is off by
	// default upstream but is required here: without zlib, libarchive can't
	// inflate DEFLATE entries, and every real `.docx`/`.epub` is deflated.
	.package(url: "https://github.com/marcprux/swift-archive.git", from: "3.8.9", traits: ["GzipSupport"]),
	.package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.8.0"),
	.package(url: "https://github.com/Cocoanetics/XMLKit.git", from: "1.0.0")
]

// The portable subset needs only swift-markdown; dropping the others keeps the
// dependency graph clean on platforms without libxml2 / zlib toolchains.
let portableDependencies: [Package.Dependency] = [
	.package(url: "https://github.com/swiftlang/swift-markdown.git", from: "0.8.0")
]

let package = Package(
	name: "SwiftText",
	// Raised from macOS 12 / iOS 13 / tvOS 13 / watchOS 6 by the swift-archive
	// (libarchive) dependency, whose own floor is macOS 13 / iOS 15 / tvOS 15 /
	// watchOS 10. SwiftPM requires a package to be at least as new as any product
	// it links, and `platforms:` is package-wide, so the pure-Swift targets inherit
	// the same floor even though they don't link libarchive themselves.
	platforms: [
		.macOS(.v13),
		.iOS(.v15),
		.tvOS(.v15),
		.watchOS(.v10)
	],
	products: portableOnly ? packageProducts.filter { effectivePortableNames.contains($0.name) } : packageProducts,
	traits: portableOnly ? [] : allTraits,
	dependencies: portableOnly ? portableDependencies : allDependencies,
	targets: portableOnly ? packageTargets.filter { effectivePortableNames.contains($0.name) } : packageTargets
)
