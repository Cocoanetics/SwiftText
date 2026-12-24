//  PrintKeepSelectors.swift
//  SwiftTextHTML

/// Keeps structural CSS selectors tied to the authored tree during print preparation.
enum PrintKeepSelectors {
	static let script = """
	function protectKeepSelectors() {
		if (window.swiftTextRestoreKeepSelectors) window.swiftTextRestoreKeepSelectors();
		// A divided table retains its box between exports. Match against the authored
		// siblings, then put those boxes back before measuring the print layout.
		const retained = Array.from(document.querySelectorAll('swifttext-keep'));
		const positions = retained.map(box => [box, box.parentNode, box.nextSibling]);
		for (const box of retained) box.remove();
		const saved = [], marked = new Map(), changes = [];
		const attribute = 'data-swift-text-keep-selectors';
		let sequence = 0;
		// CSSOM serializes selectors, but commas inside :is(), attributes and quoted
		// strings still belong to that selector, not to the selector list.
		function selectors(text) {
			const result = [];
			let depth = 0, quote = '', start = 0;
			for (let index = 0; index < text.length; index++) {
				const char = text[index];
				if (char === String.fromCharCode(92)) { index++; continue; }
				if (quote) { if (char === quote) quote = ''; continue; }
				if (char === '"' || char === "'") quote = char;
				else if (char === '(' || char === '[') depth++;
				else if (char === ')' || char === ']') depth--;
				else if (char === ',' && depth === 0) { result.push(text.slice(start, index)); start = index + 1; }
			}
			result.push(text.slice(start));
			return result;
		}
		function visit(rules) {
			for (const rule of Array.from(rules || [])) {
				if (rule.selectorText && /[+~]|:(nth-|first-|last-|only-|empty|has\\()/.test(rule.selectorText)) {
					const replacements = selectors(rule.selectorText).map(selector => {
						// Pseudo-elements cannot be queried. Match their originating element;
						// keep the pseudo-element outside :is() with its original specificity.
						const pseudo = selector.match(/(::[a-z-]+|:(?:before|after|first-letter|first-line))\\s*$/i);
						const suffix = pseudo ? pseudo[0] : '';
						const base = suffix ? selector.slice(0, -suffix.length) : selector;
						let matches;
						try { matches = document.querySelectorAll(base); } catch (_) { return selector; }
						const token = 's' + sequence++;
						for (const element of matches) {
							if (!marked.has(element)) marked.set(element, { original: element.getAttribute(attribute), tokens: [] });
							marked.get(element).tokens.push(token);
						}
						const marker = '[' + attribute + '~="' + token + '"]';
						// :where contributes no specificity. Each selector in a list keeps
						// its own specificity and its place in the cascade, including !important.
						return ':is(' + base + ', :where(' + marker + ')):where(' + marker + ')' + suffix;
					});
					changes.push([rule, replacements.join(',')]);
				}
				if (rule.styleSheet) { try { visit(rule.styleSheet.cssRules); } catch (_) { /* cross-origin stylesheet */ } }
				if (rule.cssRules) visit(rule.cssRules);
			}
		}
		try {
			for (const sheet of document.styleSheets) {
				try { visit(sheet.cssRules); } catch (_) { /* cross-origin stylesheet */ }
			}
			for (const [element, state] of marked) element.setAttribute(attribute, state.tokens.join(' '));
			for (const [rule, selector] of changes) {
				saved.push([rule, rule.selectorText]);
				rule.selectorText = selector;
			}
		} finally {
			for (const [box, parent, next] of positions.reverse()) parent.insertBefore(box, next);
		}
		function restore() {
			for (const [rule, selector] of saved) rule.selectorText = selector;
			for (const [element, state] of marked) {
				if (state.original === null) element.removeAttribute(attribute);
				else element.setAttribute(attribute, state.original);
			}
			window.removeEventListener('afterprint', restore);
			delete window.swiftTextRestoreKeepSelectors;
		}
		window.swiftTextRestoreKeepSelectors = restore;
		window.addEventListener('afterprint', restore, { once: true });
	}
	"""
}
