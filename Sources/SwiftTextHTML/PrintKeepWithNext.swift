//  PrintKeepWithNext.swift
//  SwiftTextHTML

/// Print-time JavaScript that makes WebKit honour `break-after: avoid`, for
/// WebKitBrowser's print preparation. It defines `keepWithNext(pageHeight)`, to
/// be called on `beforeprint` inside `withPrintStyles`, while the document is laid
/// out at its printed width. It needs `rectZoomFactor()` from ``PrintTableFitting``.
enum PrintKeepWithNext {
	/// Takes out the boxes `keepWithNext` laid: they belong to one print run. The one
	/// that went to a new page with a divided table stays, as the table's parts do.
	static let removeBoxes = "document.querySelectorAll('swifttext-keep:not([data-swift-text-paginated])').forEach(box => box.remove());"

	/// Backslashes are doubled for the Swift literal.
	static let script = """
	\(PrintKeepSelectors.script)
	// WebKit's print paginator parses `break-after: avoid` but never acts on it, so
	// a heading that just fits at the foot of a page is left there alone. It does
	// honour `break-inside: avoid`. Each run of blocks that must not end a page
	// therefore gets an empty box with that rule laid over it, reaching down to the
	// end of the first lines below the run. The box takes up no room, as its margins
	// put the run back where it was; where it does not fit on the page WebKit moves
	// it to the next one, and the run with it.
	//
	// Wrapping the blocks instead would break the stylesheet's sibling selectors
	// and take all of the next block along.
	//
	// Returns the tables that follow such a run, each with the run's box (null for
	// a run that opens a page anyway) and the height from its top to the table.
	function keepWithNext(pageHeight) {
		const body = document.body, tables = new Map();
		if (!body) return tables;
		protectKeepSelectors();
		const avoids = value => /^avoid(-page)?$/.test(value);
		const forces = value => /^(page|always|left|right|recto|verso)$/.test(value);
		// One range for all: WebKit updates every live one on every change to the document.
		const range = document.createRange();
		// A text node has no rectangle of its own.
		function rectOf(node) {
			if (node.nodeType !== Node.TEXT_NODE) return node.getBoundingClientRect();
			range.selectNodeContents(node);
			return range.getBoundingClientRect();
		}
		const top = node => rectOf(node).top;
		const bottom = node => rectOf(node).bottom;
		const isInline = node => node.nodeType === Node.TEXT_NODE || /^(inline|ruby|math)/.test(getComputedStyle(node).display);
		// An element without a box of its own: its children are laid out as those of its parent.
		const isContents = node => node.nodeType === Node.ELEMENT_NODE && getComputedStyle(node).display === 'contents';
		const replaced = /^(IMG|SVG|CANVAS|VIDEO|AUDIO|IFRAME|OBJECT|EMBED|INPUT|SELECT|TEXTAREA|BUTTON)$/i;

		function inFlow(element) {
			const style = getComputedStyle(element);
			if (style.display === 'contents') return true;
			return style.display !== 'none' && style.float === 'none' && !/^(absolute|fixed)$/.test(style.position);
		}

		// What a node adds to the flow: itself where it takes up room, null where it
		// adds nothing, and false where it forces a page break before it does.
		function flowBox(node) {
			if (node.nodeType === Node.TEXT_NODE) return node.data.trim() ? node : null;
			if (node.nodeType !== Node.ELEMENT_NODE || !inFlow(node)) return null;
			const style = getComputedStyle(node), rect = node.getBoundingClientRect();
			if (forces(style.breakBefore)) return false;
			if (style.display === 'contents') return firstBox(node.firstChild);
			if (rect.width > 0 && rect.height > 0) return node;
			return forces(style.breakAfter) ? false : null;
		}
		// The first of a node and its later siblings that adds anything.
		function firstBox(node) {
			let box = null;
			for (; node && box === null; node = node.nextSibling) box = flowBox(node);
			return box;
		}
		// The block a container ends with, null where it ends with lines.
		function lastBlock(container) {
			let box = null;
			for (let node = container.lastChild; node && box === null; node = node.previousSibling) box = flowBox(node);
			return box && !isInline(box) ? box : null;
		}
		// What comes after a block, out of the containers it ends.
		function following(block) {
			for (let node = block; node !== body; node = node.parentNode) {
				const style = getComputedStyle(node);
				if (forces(style.breakAfter)) return false;
				const next = firstBox(node.nextSibling);
				if (next !== null) return next;
				// A scroll container would scroll to a box that reaches out of it.
				if (getComputedStyle(node.parentNode).overflowY !== 'visible') return null;
			}
			return null;
		}
		// Whether a page must not end after a block: by its own rule, that of the
		// block it ends with, or that of a container it ends.
		function staysWithNext(block) {
			for (let node = block; node; node = lastBlock(node)) if (avoids(getComputedStyle(node).breakAfter)) return true;
			for (let node = block; node !== body && firstBox(node.nextSibling) === null; node = node.parentNode) {
				if (avoids(getComputedStyle(node.parentNode).breakAfter)) return true;
			}
			return false;
		}

		// The element whose box holds a node.
		function boxParent(node) {
			let parent = node.parentNode;
			while (isContents(parent)) parent = parent.parentNode;
			return parent;
		}
		// The next node in the same box, out of the elements without one that a node ends.
		function nextInBox(node) {
			while (!node.nextSibling && isContents(node.parentNode)) node = node.parentNode;
			return node.nextSibling;
		}
		// The lines of the inline content from a node on, and what is below them.
		function linesFrom(first) {
			const lines = [];
			// Measure only in-flow inline boxes: a float's rectangle is not a line.
			const rects = [];
			function collect(node) {
				if (node.nodeType === Node.TEXT_NODE) {
					range.selectNodeContents(node);
					rects.push(...range.getClientRects());
				} else if (node.nodeType === Node.ELEMENT_NODE && inFlow(node)) {
					if (replaced.test(node.tagName) || /^(inline-block|inline-flex|inline-grid|inline-table)$/.test(getComputedStyle(node).display)) {
						rects.push(node.getBoundingClientRect());
					} else {
						for (const child of node.childNodes) collect(child);
					}
				}
			}
			let node = first;
			while (node) {
				if (isContents(node) && node.firstChild) {
					node = node.firstChild;
					continue;
				}
				if (node.nodeType === Node.ELEMENT_NODE && inFlow(node) && !isInline(node) && !isContents(node)) break;
				collect(node);
				node = nextInBox(node);
			}
			let below = null;
			for (; node && below === null; node = nextInBox(node)) below = flowBox(node);
			for (const rect of rects) {
				if (rect.width <= 0 || rect.height <= 0) continue;
				// A raised or lowered box belongs to the line its middle is in.
				const line = lines.find(line => (rect.top + rect.bottom) / 2 < line.bottom);
				if (line) {
					line.top = Math.min(line.top, rect.top);
					line.bottom = Math.max(line.bottom, rect.bottom);
				} else {
					lines.push({ top: rect.top, bottom: rect.bottom });
				}
			}
			return { lines, below };
		}
		// Whether a block is not divided between pages. One taller than a page is.
		function isWhole(block) {
			const style = getComputedStyle(block);
			if (block.getBoundingClientRect().height > pageHeight) return false;
			if (avoids(style.breakInside) || /flex|grid/.test(style.display)) return true;
			if (/^(H[1-6]|HR)$/i.test(block.tagName) || replaced.test(block.tagName)) return true;
			const first = firstBox(block.firstChild);
			if (!first) return first === null;
			if (!isInline(first)) return false;
			// Neither are lines too few for `orphans` above a break and `widows` below it.
			const { lines, below } = linesFrom(first);
			return below === null && lines.length < (parseInt(style.orphans) || 1) + (parseInt(style.widows) || 1);
		}
		// How far down a box reaches before it can be divided.
		function leadingEdge(piece) {
			if (piece.tagName === 'TABLE') {
				const row = piece.tBodies.length ? piece.tBodies[0].rows[0] : null;
				return bottom(row || piece);
			}
			const first = isInline(piece) ? piece : firstBox(piece.firstChild);
			if (!first || !isInline(first)) return bottom(piece);
			const parent = boxParent(first);
			const { lines, below } = linesFrom(first), orphans = parseInt(getComputedStyle(parent).orphans) || 1;
			if (orphans < lines.length) return Math.max(lines[orphans - 1].bottom, lines[orphans].top);
			return below ? top(below) : bottom(parent);
		}

		// The blocks from `start` on that must not end a page, where the last of them
		// ends, what follows it and how much of that has to be on its page.
		function runFrom(start) {
			const blocks = [start];
			let end = bottom(start), next = following(start);
			while (next) {
				let piece = next, whole = !isInline(piece) && isWhole(piece);
				while (!whole && !isInline(piece) && piece.tagName !== 'TABLE') {
					const child = firstBox(piece.firstChild);
					if (child === false) return { blocks, end, reach: end, next: null };
					if (!child || isInline(child)) break;
					piece = child;
					whole = isWhole(piece);
				}
				if (!whole || !staysWithNext(piece)) {
					return { blocks, end, reach: Math.max(end, whole ? bottom(piece) : leadingEdge(piece)), next: piece };
				}
				blocks.push(piece);
				end = Math.max(end, bottom(piece));
				next = following(piece);
			}
			return { blocks, end, reach: end, next: null };
		}
		// The outermost container that a block opens, so that all of it moves with the
		// block; null where a page starts there in any case.
		function opening(block) {
			for (let node = block; ; node = node.parentNode) {
				if (forces(getComputedStyle(node).breakBefore)) return null;
				if (firstBox(node.parentNode.firstChild) !== node) return node;
				if (node.parentNode === body) return null;
			}
		}
		// How far the letters of an element's first line rise above it. WebKit cuts
		// the page at the top of the box it moves, so whatever sticks out there would
		// also be drawn at the foot of the page before.
		function rise(element) {
			let first = element;
			while (first && !isInline(first)) first = firstBox(first.firstChild);
			const line = first ? linesFrom(first).lines[0] : null;
			return line && line.top < top(element) ? Math.floor(top(element) - line.top) + 1 : 0;
		}
		// The box for a run from one of its blocks down to an edge, null when a page
		// cannot hold it.
		function boxOver(block, anchor, edge) {
			for (let node = block; node !== anchor;) {
				node = node.parentNode;
				if (isWhole(node)) edge = Math.max(edge, bottom(node));
			}
			const overhang = rise(anchor), start = top(anchor) - overhang;
			if (edge - start + 1 > pageHeight) return null;
			let before = anchor.previousElementSibling;
			while (before && !inFlow(before)) before = before.previousElementSibling;
			const above = () => before ? bottom(before) : top(anchor.parentNode);
			// One pixel more, so rounding does not leave the last line out.
			return { anchor, overhang, start, height: edge - start + 1, above, offset: start - above() };
		}

		// Between the blocks and the page there may only be ordinary block containers.
		const flows = new Map([[document.documentElement, true]]);
		function isPageFlow(container) {
			if (!flows.has(container)) {
				const style = getComputedStyle(container);
				flows.set(container, /^(block|flow-root|list-item)$/.test(style.display) && inFlow(container)
					&& style.columnCount === 'auto' && style.columnWidth === 'auto' && style.writingMode === 'horizontal-tb'
					&& isPageFlow(container.parentNode));
			}
			return flows.get(container);
		}
		const starts = [];
		for (const element of Array.from(body.querySelectorAll('*'))) {
			if (!avoids(getComputedStyle(element).breakAfter) || !inFlow(element) || isInline(element)) continue;
			// In a block that can be divided, only its end has to stay with the next one.
			let block = element;
			while (block && !isWhole(block)) block = lastBlock(block);
			if (block && block.getBoundingClientRect().height > 0 && isPageFlow(block.parentNode)) starts.push(block);
		}
		starts.sort((a, b) => a === b ? 0 : (a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));

		const boxes = [], kept = new Set(), anchors = new Set();
		for (const start of starts) {
			if (kept.has(start) || Array.from(kept).some(block => block.contains(start))) continue;
			const run = runFrom(start);
			for (const block of run.blocks) kept.add(block);
			const table = run.next && run.next.tagName === 'TABLE' ? run.next : null;
			const outermost = opening(start);
			if (outermost === null) {
				if (table) tables.set(table, { box: null, height: 0 });
				continue;
			}
			// An earlier print divided the table below and left the run its box.
			if (outermost.previousElementSibling && outermost.previousElementSibling.localName === 'swifttext-keep') continue;
			// Where a page cannot hold the run and what follows it, the last blocks
			// that it can hold stay with that; failing those, the run stays together.
			let box = null;
			for (const edge of [run.reach, run.end]) {
				for (const block of run.blocks) {
					const anchor = box ? null : opening(block);
					if (anchor && !anchors.has(anchor)) box = boxOver(block, anchor, edge);
				}
				if (!box) continue;
				if (table && edge === run.reach) tables.set(table, { box, height: top(table) - box.start });
				anchors.add(box.anchor);
				boxes.push(box);
				break;
			}
		}

		const zoom = rectZoomFactor();
		for (const box of boxes) {
			box.element = document.createElement('swifttext-keep');
			const height = box.height / zoom;
			box.element.style.cssText = 'all: initial !important; display: block !important; break-inside: avoid !important; clear: '
				+ getComputedStyle(box.anchor).clear + ' !important; height: ' + height + 'px !important; margin: 0 0 ' + -height + 'px !important;';
		}
		protectKeepSelectors(boxes.map(box => box.anchor));
		for (const box of boxes) box.anchor.parentNode.insertBefore(box.element, box.anchor);
		// Margins collapse, so the ones that leave everything in place are read off
		// the layout: the box has none above it yet, and below it only the run's own.
		for (const box of boxes) {
			box.margin = top(box.anchor) - top(box.element);
			box.shift = box.offset - (top(box.element) - box.above());
		}
		const setMargin = (box, side, length) => box.element.style.setProperty('margin-' + side, length / zoom + 'px', 'important');
		for (const box of boxes) {
			box.below = box.overhang - box.height - box.margin;
			setMargin(box, 'top', box.shift > 0 ? box.margin - box.overhang : box.shift);
			setMargin(box, 'bottom', box.below);
		}
		// Next to a cleared float or a negative margin that leaves a rest.
		for (const box of boxes) box.rest = top(box.anchor) - box.above() - box.offset - box.overhang;
		for (const box of boxes) if (Math.abs(box.rest) > 0.1) setMargin(box, 'bottom', box.below - box.rest);
		for (const [table, run] of tables) tables.set(table, { box: run.box && run.box.element, height: run.height });
		return tables;
	}
	"""
}
