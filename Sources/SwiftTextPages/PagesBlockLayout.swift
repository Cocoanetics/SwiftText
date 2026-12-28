import SwiftTextMarkdown

/// Lays out blocks inside fenced divs and headings with classes the way a stylesheet does
/// in the PDF and EPUB outputs: alignment, space above and, for the title-page styles, the
/// text colour and weight.
struct PagesBlockLayout {
	/// An element that is open around the block being written.
	struct OpenElement {
		var element: MarkdownBlockStyles.Element
		/// Whether no block has been written inside yet: the space above the element is
		/// then above the next block.
		var isAtStart = true
	}

	var styles: MarkdownBlockStyles = .none
	/// The body font size in points, CSS's `rem` and the `em` of divs.
	var bodyFontSize: Float = 11
	private(set) var open: [OpenElement] = []

	/// The title-page style of the innermost div that names one.
	var titlePageRole: PagesTitlePageRole? {
		open.lazy.reversed().compactMap { PagesTitlePageRole(classes: $0.element.classes) }.first
	}

	mutating func enter(_ tag: String, classes: [String] = []) {
		open.append(OpenElement(element: .init(tag: tag, classes: classes)))
	}

	mutating func leave() {
		open.removeLast()
	}

	/// Applies the open elements' styles, and those of the block's own element, to a
	/// paragraph about to be written.
	mutating func apply(to paragraph: inout BodyParagraph, as block: MarkdownBlockStyles.Element) {
		defer { for index in open.indices { open[index].isAtStart = false } }
		// Alert boxes and rules have a layout of their own.
		guard !styles.isEmpty, paragraph.callout == nil, !paragraph.isRule else { return }
		let path = open.map(\.element) + [block]
		let resolved = path.indices.map { styles.resolve(Array(path[...$0])) }

		// Alignment is inherited from the nearest element that declares it; the block's
		// own type selector takes precedence over alignment inherited from a div.
		if let align = resolved.last(where: { $0.textAlign != nil })?.textAlign,
		   paragraph.titlePageStyle?.appearance.alignment != align.value {
			paragraph.alignment = align.value.pagesValue
		}
		if paragraph.titlePageStyle != nil {
			paragraph.textColor = resolved.last { $0.color != nil }?.color?.value
			// Headings have their own default weight, which takes precedence over
			// inherited declarations. Paragraphs inherit from the nearest div.
			let isHeading = ["h1", "h2", "h3", "h4", "h5", "h6"].contains(block.tag)
			paragraph.fontWeight = (isHeading ? resolved.last?.fontWeight : resolved.last { $0.fontWeight != nil }?.fontWeight)?.value
		}

		// Space above: margins collapse with each other, padding separates them.
		var outerMargin: Float?
		var padded: Float = 0
		var margin: Float = 0
		var isDeclared = false
		for index in path.indices {
			let isBlock = index == path.count - 1
			guard isBlock || open[index].isAtStart else { continue }
			let fontSize = isBlock ? paragraph.styleFontSize ?? bodyFontSize : bodyFontSize
			func points(_ declared: MarkdownBlockStyles.Declared<MarkdownLength>?) -> Float? {
				guard let declared else { return nil }
				isDeclared = true
				return max(0, Float(declared.value.points(fontSize: Double(fontSize), bodyFontSize: Double(bodyFontSize),
				                                          textWidth: Double(PagesImageBuilder.columnWidth))))
			}
			let own = points(resolved[index].marginTop) ?? (isBlock ? PagesWriter.baseSpacing(of: paragraph).before : 0)
			margin = max(margin, own)
			if let padding = points(resolved[index].paddingTop), padding > 0 {
				if outerMargin == nil { outerMargin = margin } else { padded += margin }
				padded += padding
				margin = 0
			}
		}
		guard isDeclared else { return }
		paragraph.spaceBefore = outerMargin ?? margin
		if outerMargin != nil { paragraph.paddingBefore = padded + margin }
	}

	/// Turns the laid-out spacing into what Pages draws, once every other spacing is set
	/// (``PagesBoxLayout``). `pageBreakStyle` is the heading style that starts a new page.
	static func resolvingSpace(of input: [BodyParagraph], pageBreakStyle: UInt64?) -> [BodyParagraph] {
		var paragraphs = [BodyParagraph]()
		// Pages draws the larger of the space after a paragraph and the space before the
		// next one. Padding comes on top of that gap, so it has to contain the gap.
		//
		// At the top of a page it drops the space before. The space above the document's first
		// paragraph and above headings that start a page — a title moved down the page — goes
		// into the space after an empty hairline paragraph, which then starts the page itself.
		for var paragraph in input {
			let startsPage = paragraph.paragraphStyle == pageBreakStyle
			if let padding = paragraph.paddingBefore {
				var gap = paragraph.spaceBefore ?? 0
				if !startsPage, let previous = paragraphs.last {
					gap = max(gap, previous.callout?.spaceAfter ?? previous.spaceAfter ?? PagesWriter.baseSpacing(of: previous).after)
				}
				paragraph.spaceBefore = gap + padding
				paragraph.paddingBefore = nil
			}
			if startsPage || paragraphs.isEmpty, !paragraph.isRule, let space = paragraph.spaceBefore, space > 0 {
				var hairline = BodyParagraph(text: "", paragraphStyle: PagesStyleID.body, isSeparator: true, spaceAfter: space)
				// Nothing to break from at the top of the document.
				if startsPage, !paragraphs.isEmpty { hairline.pageBreakBefore = true }
				if startsPage { paragraph.pageBreakBefore = false }
				paragraphs.append(hairline)
			}
			paragraphs.append(paragraph)
		}
		return paragraphs
	}
}
