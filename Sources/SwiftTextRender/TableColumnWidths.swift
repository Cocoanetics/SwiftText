//  TableColumnWidths.swift
//  SwiftTextRender

import Foundation

/// Fits intrinsic table column widths into the table's available width.
enum TableColumnWidths {
	/// Squeezes columns whose preferred (max-content) widths do not fit.
	///
	/// Automatic table layout shares the shortfall in proportion to each
	/// column's slack, so a long prose column keeps almost all the width and a
	/// short column next to it drops to its longest word: "100 %" breaks
	/// after "100" and a three-word header stacks one word per line. Two
	/// rules keep short content whole, and the long columns absorb the squeeze:
	///
	/// - A cell whose text fits on one line within an equal share of the table
	///   keeps that line: its width becomes its column's minimum (`cells` gives
	///   every cell's max-content width, per column).
	/// - A column whose preferred width fits within an equal share of the width
	///   still unassigned gets it in full, narrowest first.
	///
	/// The remaining columns share what is left in proportion to their slack,
	/// as before. Either rule is dropped when it would not leave the other
	/// columns their minimum.
	static func fit(preferred: [Double], minimum: [Double], cells: [[Double]] = [],
	                to availableWidth: Double) -> [Double] {
		let preferredWidth = preferred.reduce(0, +)
		guard preferredWidth > 0 else {
			return [Double](repeating: availableWidth / Double(preferred.count), count: preferred.count)
		}
		guard preferredWidth > availableWidth else { return preferred }

		let minimumWidth = minimum.reduce(0, +)
		guard minimumWidth < availableWidth else {
			guard minimumWidth > 0 else { return preferred }
			return capWidest(minimum, to: availableWidth)
		}

		let floors = wholeCellMinimums(preferred: preferred, minimum: minimum, cells: cells, to: availableWidth)
		var widths = floors
		var open = Array(preferred.indices)
		var remainingWidth = availableWidth
		for column in preferred.indices.sorted(by: { preferred[$0] < preferred[$1] }) {
			let otherFloors = open.reduce(0.0) { $1 == column ? $0 : $0 + floors[$1] }
			guard open.count > 1, preferred[column] <= remainingWidth / Double(open.count),
			      remainingWidth - preferred[column] >= otherFloors else { break }
			widths[column] = preferred[column]
			remainingWidth -= preferred[column]
			open.removeAll { $0 == column }
		}

		let shared = proportional(preferred: open.map { preferred[$0] }, minimum: open.map { floors[$0] },
		                          to: remainingWidth)
		for (index, column) in open.enumerated() { widths[column] = shared[index] }
		return widths
	}

	/// Each column's minimum raised to its widest cell that fits on one line
	/// within an equal share of the table, or the plain minimums when the
	/// raised ones would not fit.
	private static func wholeCellMinimums(preferred: [Double], minimum: [Double], cells: [[Double]],
	                                      to availableWidth: Double) -> [Double] {
		guard cells.count == minimum.count else { return minimum }
		let share = availableWidth / Double(minimum.count)
		let raised = minimum.indices.map { column in
			let whole = cells[column].filter { $0 <= share }.max() ?? 0
			return max(minimum[column], min(whole, preferred[column]))
		}
		return raised.reduce(0, +) < availableWidth ? raised : minimum
	}

	/// Shrinks preferred widths to `availableWidth` in proportion to each
	/// column's slack above its minimum.
	private static func proportional(preferred: [Double], minimum: [Double], to availableWidth: Double) -> [Double] {
		let minimumWidth = minimum.reduce(0, +)
		let flexibility = preferred.indices.map { max(0, preferred[$0] - minimum[$0]) }
		let flexibleWidth = flexibility.reduce(0, +)
		guard flexibleWidth > 0 else { return minimum }
		let scale = min(1, max(0, (availableWidth - minimumWidth) / flexibleWidth))
		return preferred.indices.map { minimum[$0] + flexibility[$0] * scale }
	}

	/// Widens columns to fill a table that is wider than they would like, the way
	/// browsers do: the spare width goes to the `growable` columns in proportion
	/// to their preferred widths (equally when those are all zero), and to every
	/// column when none is growable.
	static func expand(_ preferred: [Double], growable: [Bool], to availableWidth: Double) -> [Double] {
		let spare = availableWidth - preferred.reduce(0, +)
		guard spare > 0, !preferred.isEmpty else { return preferred }
		var targets = preferred.indices.filter { growable[$0] }
		if targets.isEmpty { targets = Array(preferred.indices) }
		let weight = targets.reduce(0.0) { $0 + preferred[$1] }
		var result = preferred
		for column in targets {
			result[column] += weight > 0 ? spare * preferred[column] / weight : spare / Double(targets.count)
		}
		return result
	}

	/// Keeps narrower columns at min-content and shares unavoidable overflow only
	/// among the widest columns, progressively capping them to the same width.
	private static func capWidest(_ minimum: [Double], to availableWidth: Double) -> [Double] {
		var result = minimum
		let columns = minimum.indices.sorted { minimum[$0] < minimum[$1] }
		var remainingWidth = availableWidth
		for (offset, column) in columns.enumerated() {
			let remainingColumns = columns.count - offset
			let cap = remainingWidth / Double(remainingColumns)
			guard minimum[column] < cap else {
				for cappedColumn in columns[offset...] { result[cappedColumn] = cap }
				return result
			}
			remainingWidth -= minimum[column]
		}
		return result
	}
}
