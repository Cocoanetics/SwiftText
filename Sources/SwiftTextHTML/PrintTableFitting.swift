//  PrintTableFitting.swift
//  SwiftTextHTML

/// Print-time JavaScript shared by every script that lays a page out on
/// `beforeprint`: WebKitBrowser's table preparation and the CLI's page
/// footnotes. It defines `fitTable(table)`, which keeps an over-wide table on
/// the page, and `withPrintStyles(body)`, which runs `body` with the print
/// media rules in force. Plain text, so it is available on every platform.
package enum PrintTableFitting {
	/// Backslashes are doubled for the Swift literal.
	package static let script = """
	// Automatic table layout never makes a column narrower than its longest
	// word, so a table whose words alone are too wide runs off the page and
	// WebKit then scales the whole document down. Like the swift engine,
	// keep the narrower columns at that width and cap only the widest ones
	// to an equal share of what is left; words break only in those.
	//
	// A table that fits but has to wrap is squeezed the way the swift engine
	// does it too (TableColumnWidths.fit): automatic layout shares the
	// shortfall in proportion to each column's slack, so a long prose column
	// keeps nearly all the width and a short column beside it drops to its
	// longest word ("100 %" breaks after "100", a header stacks a word per
	// line). Instead a cell that fits on one line in an equal share of the
	// table keeps that line, a column whose content fits in an equal share
	// of the width still free gets it in full, and only the rest share the
	// squeeze in proportion to their slack.
	// Bounding rects are in zoomed px; lengths and clientWidth are not.
	function rectZoomFactor() { return parseFloat(getComputedStyle(document.documentElement).zoom) || 1; }

	// A cell's border box with nothing in it wrapped, from the text and
	// replaced content it holds while its column is at max-content.
	function wholeCellWidth(cell, zoom) {
		const range = document.createRange();
		let left = Infinity, right = -Infinity;
		function include(rects) {
			for (const rect of Array.from(rects)) {
				if (rect.width <= 0) continue;
				left = Math.min(left, rect.left);
				right = Math.max(right, rect.right);
			}
		}
		const walker = document.createTreeWalker(cell, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
		for (let node = walker.nextNode(); node; node = walker.nextNode()) {
			if (node.nodeType === Node.TEXT_NODE) {
				if (!node.data.trim()) continue;
				range.selectNodeContents(node);
				include(range.getClientRects());
			} else if (/^(IMG|SVG|svg|CANVAS|VIDEO|INPUT|SELECT|TEXTAREA|BUTTON|IFRAME|OBJECT|EMBED|math)$/.test(node.tagName)) {
				include(node.getClientRects());
			}
		}
		const style = getComputedStyle(cell);
		const borders = (parseFloat(style.borderLeftWidth) || 0) + (parseFloat(style.borderRightWidth) || 0);
		const table = cell.closest('table');
		const collapsed = table && getComputedStyle(table).borderCollapse === 'collapse';
		const inset = (parseFloat(style.paddingLeft) || 0) + (parseFloat(style.paddingRight) || 0)
			+ (collapsed ? borders / 2 : borders);
		// One pixel of slack for rounding, so a fitting line is not wrapped.
		return (right > left ? (right - left) / zoom : 0) + inset + 1;
	}

	// The columns' min-content and max-content widths, measured from the cells
	// of a row with one cell per column, and every single-column cell's width
	// with nothing wrapped. Null when the table could not be measured.
	function measureColumns(table, rows, plainRow, columnCount, zoom) {
		const saved = table.getAttribute('style');
		function layOut(width) {
			table.style.setProperty('table-layout', 'auto', 'important');
			table.style.setProperty('width', width, 'important');
			table.style.setProperty('min-width', '0', 'important');
			table.style.setProperty('max-width', 'none', 'important');
			return Array.from(plainRow.cells).map(cell => cell.getBoundingClientRect().width / zoom);
		}
		try {
			// Automatic layout never makes a column narrower than its min-content width.
			const minimum = layOut('1px');
			const maximum = layOut('max-content');
			const cells = maximum.map(() => []);
			for (const row of rows) {
				let column = 0;
				for (const cell of Array.from(row.cells)) {
					if (cell.colSpan === 1 && column < columnCount) cells[column].push(wholeCellWidth(cell, zoom));
					column += cell.colSpan;
				}
			}
			// A column that comes out narrower than its content at max-content
			// was given a width, which it keeps rather than growing to a cell.
			for (let column = 0; column < columnCount; column++) {
				if (cells[column].some(width => width > maximum[column] + 2)) cells[column] = [];
			}
			if (maximum.some(width => !(width > 0))) return null;
			return { minimum, maximum, cells };
		} finally {
			if (saved === null) table.removeAttribute('style');
			else table.setAttribute('style', saved);
		}
	}

	// Mirrors TableColumnWidths.fit for a table whose max-content columns do
	// not fit but whose min-content columns do.
	function squeezeColumns(preferred, minimum, cells, available) {
		const sum = values => values.reduce((total, value) => total + value, 0);
		const share = available / preferred.length;
		let floors = minimum.map((width, column) => {
			const whole = Math.max(0, ...cells[column].filter(cellWidth => cellWidth <= share));
			return Math.max(width, Math.min(whole, preferred[column]));
		});
		if (sum(floors) >= available) floors = minimum.slice();

		const widths = floors.slice();
		let open = preferred.map((_, column) => column);
		let remaining = available;
		for (const column of open.slice().sort((a, b) => preferred[a] - preferred[b])) {
			const otherFloors = sum(open.filter(other => other !== column).map(other => floors[other]));
			if (open.length < 2 || preferred[column] > remaining / open.length
				|| remaining - preferred[column] < otherFloors) break;
			widths[column] = preferred[column];
			remaining -= preferred[column];
			open = open.filter(other => other !== column);
		}

		const flexibility = open.map(column => Math.max(0, preferred[column] - floors[column]));
		const flexible = sum(flexibility);
		const scale = flexible > 0
			? Math.min(1, Math.max(0, (remaining - sum(open.map(column => floors[column]))) / flexible)) : 0;
		open.forEach((column, index) => { widths[column] = floors[column] + flexibility[index] * scale; });
		return widths;
	}

	// The table width its columns do not get: with separate borders, the
	// spacing around and between the cells and the table's own borders and
	// padding. Measured from a row with a cell in every column where there is
	// one; collapsed outer borders overhang instead and are left to the slack.
	function tableDecorations(table, plainRow, columnCount, tableWidth, zoom) {
		const style = getComputedStyle(table);
		if (plainRow) {
			const cells = Array.from(plainRow.cells).reduce((total, cell) => total + cell.getBoundingClientRect().width / zoom, 0);
			return Math.max(0, tableWidth - cells);
		}
		if (style.borderCollapse === 'collapse') return 0;
		const spacing = parseFloat(style.borderSpacing) || 0; // the horizontal value comes first
		return spacing * (columnCount + 1)
			+ (parseFloat(style.borderLeftWidth) || 0) + (parseFloat(style.borderRightWidth) || 0)
			+ (parseFloat(style.paddingLeft) || 0) + (parseFloat(style.paddingRight) || 0);
	}

	function fitTable(table) {
		const parent = table.parentElement;
		if (!parent) return;
		const parentStyle = getComputedStyle(parent);
		const contentWidth = parent.clientWidth - parseFloat(parentStyle.paddingLeft)
			- parseFloat(parentStyle.paddingRight);
		if (contentWidth <= 2) return;
		const zoom = rectZoomFactor();
		const tableWidth = table.getBoundingClientRect().width / zoom;
		// Collapsed outer borders overhang by half their width, hence the slack.
		const overflowing = tableWidth > contentWidth + 1;

		const rows = Array.from(table.rows);
		const columnCount = rows.reduce((count, row) =>
			Math.max(count, Array.from(row.cells).reduce((sum, cell) => sum + cell.colSpan, 0)), 0);
		if (columnCount === 0) return;
		// A row with a cell of its own in every column measures the columns'
		// whole-word widths. Without one (spans throughout) fall back to equal
		// columns that may break anywhere, which still keeps the page unscaled.
		const plainRow = rows.find(row => row.cells.length === columnCount
			&& Array.from(row.cells).every(cell => cell.colSpan === 1));
		// Author column widths are left alone unless the table runs off the page.
		const authoredColumns = Array.from(table.querySelectorAll('col')).length > 0;
		if (!overflowing && (!plainRow || authoredColumns || columnCount < 2)) return;
		const measured = plainRow ? measureColumns(table, rows, plainRow, columnCount, zoom) : null;
		const decorations = tableDecorations(table, plainRow, columnCount, tableWidth, zoom);

		let available;
		let widths;
		const capped = new Set();
		if (!overflowing) {
			if (!measured) return;
			const sum = values => values.reduce((total, value) => total + value, 0);
			const columnsWidth = tableWidth - decorations;
			if (sum(measured.maximum) <= columnsWidth + 1 || sum(measured.minimum) >= columnsWidth - 1) return;
			available = Math.min(tableWidth, contentWidth - 2);
			widths = squeezeColumns(measured.maximum, measured.minimum, measured.cells, available - decorations);
		} else if (measured) {
			available = contentWidth - 2;
			const minimum = measured.minimum;
			widths = minimum.slice();
			const columns = minimum.map((_, index) => index).sort((a, b) => minimum[a] - minimum[b]);
			let remaining = available - decorations;
			for (const [offset, column] of columns.entries()) {
				const cap = remaining / (columns.length - offset);
				if (minimum[column] >= cap) {
					for (const column of columns.slice(offset)) {
						widths[column] = cap;
						capped.add(column);
					}
					break;
				}
				remaining -= minimum[column];
			}
		} else {
			available = contentWidth - 2;
			widths = new Array(columnCount).fill(Math.max(0, available - decorations) / columnCount);
			for (let column = 0; column < columnCount; column++) capped.add(column);
		}

		for (const child of Array.from(table.children)) {
			if (child.tagName === 'COLGROUP') child.remove();
		}
		const colgroup = document.createElement('colgroup');
		for (const width of widths) {
			const col = document.createElement('col');
			col.style.width = width + 'px';
			colgroup.appendChild(col);
		}
		table.insertBefore(colgroup, table.tHead || table.tBodies[0] || table.firstChild);
		table.style.setProperty('table-layout', 'fixed', 'important');
		table.style.setProperty('width', available + 'px', 'important');
		// Columns are counted by colspan only; a rowspan from an earlier row
		// shifts the cells after it, which at worst misplaces hyphenation.
		for (const row of rows) {
			let column = 0;
			for (const cell of Array.from(row.cells)) {
				const first = column;
				column += cell.colSpan;
				cell.style.setProperty('min-width', '0', 'important');
				let breaks = false;
				for (let spanned = first; spanned < column; spanned++) breaks = breaks || capped.has(spanned);
				if (!breaks) continue;
				cell.style.setProperty('overflow-wrap', 'anywhere', 'important');
				cell.style.setProperty('-webkit-hyphens', 'auto', 'important');
				cell.style.setProperty('hyphens', 'auto', 'important');
			}
		}
	}

	// A media query list as it would match while printing: a print (or all)
	// query keeps its features, queries for other media never match.
	function printMediaText(text) {
		if (!text.trim()) return text;
		return text.split(',').map(query => {
			const match = query.trim().match(/^(only\\s+|not\\s+)?([a-z-]+)(.*)$/i);
			if (!match) return query; // a feature-only query, e.g. "(min-width: 40em)"
			const matchesPrint = ['print', 'all'].includes(match[2].toLowerCase());
			if (/^not/i.test(match[1] || '')) return matchesPrint ? 'not all' : 'all';
			return matchesPrint ? 'all' + match[3] : 'not all';
		}).join(', ');
	}

	// `beforeprint` fires while screen styles still apply. Table widths are
	// decided against the print layout, so every media list is switched to its
	// print reading in place, keeping each rule's position in the cascade, and
	// restored afterwards.
	function withPrintStyles(body) {
		const saved = [];
		function emulate(media) {
			if (!media || !media.mediaText) return;
			saved.push([media, media.mediaText]);
			media.mediaText = printMediaText(media.mediaText);
		}
		function visit(rules) {
			for (const rule of Array.from(rules || [])) {
				emulate(rule.media);
				if (rule.styleSheet) {
					try { visit(rule.styleSheet.cssRules); } catch (_) { /* cross-origin stylesheet */ }
				}
				if (rule.cssRules) visit(rule.cssRules);
			}
		}
		for (const sheet of Array.from(document.styleSheets)) {
			emulate(sheet.media);
			try { visit(sheet.cssRules); } catch (_) { /* cross-origin stylesheet */ }
		}
		try {
			body();
		} finally {
			for (const [media, text] of saved.reverse()) media.mediaText = text;
		}
	}
	"""
}
