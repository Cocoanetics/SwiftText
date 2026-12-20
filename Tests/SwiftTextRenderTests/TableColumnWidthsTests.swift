//  TableColumnWidthsTests.swift
//  SwiftTextRenderTests

import Testing
@testable import SwiftTextRender

@Suite("Table column widths")
struct TableColumnWidthsTests {
	@Test("Shrinkage is distributed over max-content slack")
	func distributesShrinkageOverMaxContentSlack() {
		// No column fits in an equal share (150), so all of them wrap.
		let widths = TableColumnWidths.fit(
			preferred: [400, 300, 500],
			minimum: [100, 50, 200],
			to: 450)

		let expected = [100 + 100.0 / 850 * 300,
		                50 + 100.0 / 850 * 250,
		                200 + 100.0 / 850 * 300]
		#expect(widths.indices.allSatisfy { abs(widths[$0] - expected[$0]) < 0.001 })
	}

	@Test("A column that fits in an equal share keeps its preferred width")
	func narrowColumnKeepsPreferredWidth() {
		let widths = TableColumnWidths.fit(
			preferred: [200, 100, 60, 300],
			minimum: [100, 50, 50, 200],
			to: 450)

		// The 60 column fits in a quarter; the 100 column would leave the
		// others less than their minimums, so it shares the squeeze.
		#expect(widths[2] == 60)
		let expected = [100 + 40.0 / 250 * 100, 50 + 40.0 / 250 * 50, 60, 200 + 40.0 / 250 * 100]
		#expect(widths.indices.allSatisfy { abs(widths[$0] - expected[$0]) < 0.001 })
	}

	/// A prose column beside short columns whose header is longer than their
	/// values: the prose column absorbs the squeeze, the short columns keep
	/// their header on one line where they can and their values whole always.
	@Test("A long prose column absorbs the squeeze")
	func proseColumnAbsorbsSqueeze() {
		let preferred = [61.0, 1900, 171, 186]
		let minimum = [45.0, 140, 110, 60]
		let cells = [[61.0, 61, 61, 61, 61], [70, 900, 190, 950, 1900], [171, 50, 50, 50, 50], [186, 52, 47, 80, 47]]
		let widths = TableColumnWidths.fit(preferred: preferred, minimum: minimum, cells: cells, to: 600)

		#expect(abs(widths.reduce(0, +) - 600) < 0.001)
		#expect(widths[0] == 61, "the label column keeps its one-line width")
		#expect(widths[2] == 171, "the hours column keeps its header on one line")
		#expect(widths[3] >= 80, "\"rund 54 %\" stays on one line")
		#expect(widths[3] < 186)
		#expect(widths[1] == widths.max(), "the prose column is the widest")
		#expect(widths.indices.allSatisfy { widths[$0] >= minimum[$0] })
	}

	@Test("Whole cells give way when they would not leave the other columns their minimum")
	func wholeCellsGiveWayToMinimums() {
		let widths = TableColumnWidths.fit(
			preferred: [100, 1000],
			minimum: [30, 180],
			cells: [[100], [1000]],
			to: 250)

		#expect(abs(widths.reduce(0, +) - 250) < 0.001)
		#expect(widths[1] >= 180)
		#expect(widths[0] >= 20)
	}

	@Test("An oversized minimum is absorbed by the widest column")
	func oversizedMinimumShrinksWidestColumn() {
		let widths = TableColumnWidths.fit(
			preferred: [202.9, 111.6, 58.9, 570],
			minimum: [120, 64, 57, 252],
			to: 481)

		#expect(widths == [120, 64, 57, 240])
	}

	@Test("Oversized minimums cap the widest column group")
	func oversizedMinimumCapsWidestColumns() {
		let widths = TableColumnWidths.fit(
			preferred: [150, 140, 40],
			minimum: [120, 100, 30],
			to: 190)

		#expect(widths == [80, 80, 30])
	}
}
