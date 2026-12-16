//  EpubSectionSemantics.swift
//  SwiftTextEPUB
//
//  The structural semantics of each chapter document: the section's
//  `epub:type`, its DPUB-ARIA `role` and the `epub:type` of its `<body>`.
//  A known heading class (`{.part}`, `{.dedication}`, …) picks them; any other
//  chapter is a `chapter` in the body matter.

/// Where a content document sits in the book — its `<body epub:type>`.
enum EpubMatter: String {
	case frontmatter, bodymatter, backmatter
}

struct EpubSectionSemantics: Equatable {
	/// The section's `epub:type`, or `nil` for none.
	let sectionType: String?
	/// The section's DPUB-ARIA role, or `nil` for none.
	let role: String?
	let matter: EpubMatter

	/// What a chapter's classes make of it before its position is known.
	private enum Kind {
		/// The headingless content before the first chapter.
		case leading
		case chapter, part, introduction, backmatter
		/// Front matter before the first chapter or part, back matter after it.
		case floating(sectionType: String, role: String?)
	}

	/// The semantics of every chapter, in order.
	static func resolve(_ chapters: [EpubChapter]) -> [EpubSectionSemantics] {
		let kinds = chapters.map(kind(of:))
		let firstBody = kinds.firstIndex {
			switch $0 {
			case .chapter, .part: return true
			default: return false
			}
		} ?? kinds.endIndex
		return kinds.enumerated().map { index, kind in
			switch kind {
			case .leading:
				return EpubSectionSemantics(sectionType: "frontmatter", role: nil, matter: .frontmatter)
			case .chapter:
				return EpubSectionSemantics(sectionType: "chapter", role: "doc-chapter", matter: .bodymatter)
			case .part:
				return EpubSectionSemantics(sectionType: "part", role: "doc-part", matter: .bodymatter)
			case .introduction:
				return EpubSectionSemantics(sectionType: "introduction", role: "doc-introduction", matter: .frontmatter)
			case .backmatter:
				return EpubSectionSemantics(sectionType: nil, role: nil, matter: .backmatter)
			case let .floating(sectionType, role):
				return EpubSectionSemantics(sectionType: sectionType, role: role, matter: index < firstBody ? .frontmatter : .backmatter)
			}
		}
	}

	/// The first known class decides; a chapter without one is a plain chapter.
	private static func kind(of chapter: EpubChapter) -> Kind {
		if chapter.isFrontmatter { return .leading }
		for name in chapter.classes {
			switch name {
			case "part": return .part
			case "introduction": return .introduction
			case "backmatter": return .backmatter
			case "copyright": return .floating(sectionType: "copyright-page", role: nil)
			case "dedication": return .floating(sectionType: "dedication", role: "doc-dedication")
			case "acknowledgements", "acknowledgments": return .floating(sectionType: "acknowledgments", role: "doc-acknowledgments")
			default: continue
			}
		}
		return .chapter
	}
}
