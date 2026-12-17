//  WebKitPageMargins.swift
//  SwiftTextHTML

#if os(macOS) || os(iOS)
import Foundation
import WebKit

/// Authored page margins in PDF points, shared by print preparation and furniture.
package struct PDFPageMargins: Decodable {
	package let top: Double
	package let right: Double
	package let bottom: Double
	package let left: Double
}

extension WebKitBrowser {
	/// Resolves lengths in WebKit, including calc(), variables, and percentages.
	/// Call with print media active. Named runs install their margins as a bare
	/// @page rule before this runs; other named rules must not affect the flow.
	static let pageMarginsScript = """
	function pageMargins(pageIndex) {
		if (!document.body) return {top: 0, right: 0, bottom: 0, left: 0};
		const entries = [];
		function visit(rules) {
			for (const rule of Array.from(rules || [])) {
				if (rule.type === CSSRule.PAGE_RULE) {
					const selector = (rule.selectorText ?? rule.cssText.slice(0, rule.cssText.indexOf('{')).replace(/^@page\\s*/i, '')).trim();
					const parts = selector.split(':');
					if (parts[0].trim()) continue;
					const pseudos = parts.slice(1).map(part => part.trim().toLowerCase());
					if (pseudos.some(part => !['first', 'left', 'right'].includes(part))) continue;
					if (pseudos.includes('first') && pageIndex !== 0) continue;
					if (pseudos.includes('left') && pageIndex % 2 === 0) continue;
					if (pseudos.includes('right') && pageIndex % 2 !== 0) continue;
					entries.push({style: rule.style, specificity: pseudos.reduce((sum, part) => sum + (part === 'first' ? 10 : 1), 0)});
				} else if (rule.cssRules && (!rule.media || matchMedia(rule.media.mediaText).matches)
					&& (rule.type !== CSSRule.SUPPORTS_RULE || CSS.supports(rule.conditionText))) visit(rule.cssRules);
			}
		}
		for (const sheet of Array.from(document.styleSheets)) {
			if (sheet.media.mediaText && !matchMedia(sheet.media.mediaText).matches) continue;
			try { visit(sheet.cssRules); } catch (_) { /* cross-origin stylesheet */ }
		}
		entries.sort((a, b) => a.specificity - b.specificity);
		const container = document.createElement('div');
		container.style.cssText = 'position:absolute;visibility:hidden;height:0;pointer-events:none;';
		const probe = document.createElement('div');
		probe.style.cssText = 'width:0;height:0;padding:0;border:0;margin:0;';
		container.appendChild(probe);
		document.body.appendChild(container);
		const result = {};
		for (const side of ['top', 'right', 'bottom', 'left']) {
			const property = 'margin-' + side;
			for (const entry of entries) {
				const value = entry.style.getPropertyValue(property);
				const priority = entry.style.getPropertyPriority(property);
				if (value && (priority || !probe.style.getPropertyPriority(property))) probe.style.setProperty(property, value, priority);
			}
			// @page vertical percentages refer to paper height, horizontal to width.
			container.style.width = (['top', 'bottom'].includes(side) ? paperHeight : paperWidth) / 0.75 + 'px';
			result[side] = parseFloat(getComputedStyle(probe).getPropertyValue(property)) * 0.75 || 0;
		}
		container.remove();
		return result;
	}
	"""

	@MainActor
	func resolvedPageMargins(in webView: WKWebView, paperSize: CGSize) async -> [PDFPageMargins] {
		let script = """
		(function() {
			const paperWidth = \(paperSize.width), paperHeight = \(paperSize.height);
			\(Self.pageMarginsScript)
			\(PrintTableFitting.script)
			let margins;
			withPrintStyles(() => { margins = [pageMargins(0), pageMargins(1), pageMargins(2)]; });
			return JSON.stringify(margins);
		})();
		"""
		// Margin metadata is auxiliary: SVG documents and pages with legacy JSON
		// overrides must still export. Zero bands safely omit optional furniture.
		guard let json = try? await webView.evaluateJavaScript(script) as? String,
		      let margins = try? JSONDecoder().decode([PDFPageMargins].self, from: Data(json.utf8)), margins.count == 3,
		      let layout = margins.first else {
			return Array(repeating: PDFPageMargins(top: 0, right: 0, bottom: 0, left: 0), count: 3)
		}
		// WebKit lays the entire run out with its first page's vertical bands.
		// Keep those bands when blank-page insertion later changes physical parity.
		return margins.map { PDFPageMargins(top: layout.top, right: $0.right, bottom: layout.bottom, left: $0.left) }
	}
}
#endif
