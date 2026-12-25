//  PrintKeepSelectors.swift
//  SwiftTextHTML

/// Keeps structural CSS selectors tied to the authored tree during print preparation.
enum PrintKeepSelectors {
	static let script = """
	function protectKeepSelectors(anchors = []) {
		if (window.swiftTextRestoreKeepSelectors) window.swiftTextRestoreKeepSelectors();
		// A divided table retains its box between exports. Match against the authored
		// siblings, then put those boxes back before measuring the print layout.
		const retained = Array.from(document.querySelectorAll('swifttext-keep'));
		if (!retained.length && !anchors.length) return;
		const positions = retained.map(box => [box, box.parentNode, box.nextSibling]);
		for (const box of retained) box.remove();
		const saved = [], marked = new Map(), originals = new Map(), changes = [], probes = [];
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
						return { selector, base, suffix, matches: Array.from(matches) };
					});
					changes.push([rule, replacements]);
				}
				if (rule.styleSheet) { try { visit(rule.styleSheet.cssRules); } catch (_) { /* cross-origin stylesheet */ } }
				if (rule.cssRules) visit(rule.cssRules);
			}
		}
		try {
			for (const sheet of document.styleSheets) {
				try { visit(sheet.cssRules); } catch (_) { /* cross-origin stylesheet */ }
			}
			for (const [box, parent, next] of positions.slice().reverse()) parent.insertBefore(box, next);
			// Only selectors affected by these sibling insertions need protection.
			// In particular, table row selectors must still match each new fragment.
			for (const anchor of anchors) {
				const probe = document.createElement('swifttext-keep');
				probe.style.setProperty('display', 'none', 'important');
				anchor.parentNode.insertBefore(probe, anchor);
				probes.push(probe);
			}
			for (const [rule, replacements] of changes) {
				let changed = false;
				const selectors = replacements.map(entry => {
					if (typeof entry === 'string') return entry;
					const { selector, base, suffix, matches } = entry;
					const current = Array.from(document.querySelectorAll(base));
					if (current.length === matches.length && current.every((element, index) => element === matches[index])) return selector;
					changed = true;
					const token = 's' + sequence++;
					for (const element of matches) {
						if (!marked.has(element)) marked.set(element, { original: element.getAttribute(attribute), tokens: [] });
						marked.get(element).tokens.push(token);
					}
					const marker = '[' + attribute + '~="' + token + '"]';
					// :where adds no specificity. Each selector keeps its own place
					// in the cascade, including rules with !important declarations.
					return ':is(' + base + ', :where(' + marker + ')):where(' + marker + ')' + suffix;
				});
				if (changed) saved.push([rule, rule.selectorText, selectors.join(',')]);
			}
			for (const [element, state] of marked) {
				// Cloned fragments copy this identity too, so cleanup can recover the
				// authored attribute even after the original table has been removed.
				const marker = 'n' + originals.size + ' ' + state.tokens.join(' ');
				originals.set(marker, state.original);
				element.setAttribute(attribute, marker);
			}
			for (const [rule, , selector] of saved) rule.selectorText = selector;
		} finally {
			for (const probe of probes) probe.remove();
			for (const [box, parent, next] of positions.reverse()) if (!box.parentNode) parent.insertBefore(box, next);
		}
		function restore() {
			for (const [rule, selector] of saved) rule.selectorText = selector;
			const elements = new Set([...marked.keys(), ...document.querySelectorAll('[' + attribute + ']')]);
			for (const element of elements) {
				const marker = element.getAttribute(attribute);
				if (!originals.has(marker)) continue;
				const original = originals.get(marker);
				if (original === null) element.removeAttribute(attribute);
				else element.setAttribute(attribute, original);
			}
			window.removeEventListener('afterprint', restore);
			delete window.swiftTextRestoreKeepSelectors;
		}
		window.swiftTextRestoreKeepSelectors = restore;
		window.addEventListener('afterprint', restore, { once: true });
	}
	"""
}
