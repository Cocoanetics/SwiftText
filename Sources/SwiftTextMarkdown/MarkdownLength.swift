import Foundation

/// A CSS length in the units the writers that don't lay out CSS (Pages) can resolve.
public enum MarkdownLength: Sendable, Equatable {
	/// An absolute length in points (`px`, `pt`, `pc`, `in`, `cm`, `mm`, `q`; 96px = 72pt).
	case points(Double)
	/// A multiple of the element's own font size.
	case em(Double)
	/// A multiple of the body font size.
	case rem(Double)
	/// A percentage of the text width.
	case percent(Double)

	/// Parses a CSS length or percentage; a number without a unit is only valid as 0.
	public init?(css value: String) {
		guard let (number, unit) = Self.split(value) else { return nil }
		switch unit {
		case "": guard number == 0 else { return nil }; self = .points(0)
		case "em": self = .em(number)
		case "rem": self = .rem(number)
		case "%": self = .percent(number)
		default:
			guard let factor = Self.pointsPerUnit[unit] else { return nil }
			self = .points(number * factor)
		}
	}

	/// Parses an image's `width` attribute: percent of the text width, or an absolute
	/// length, where a number without a unit is CSS pixels as in HTML. `nil` for zero,
	/// negative, font-relative or malformed values, which leave the image at its own size.
	public init?(imageDimension value: String) {
		guard let (number, unit) = Self.imageDimension(value) else { return nil }
		if unit == "%" { self = .percent(number); return }
		guard let factor = Self.pointsPerUnit[unit.isEmpty ? "px" : unit] else { return nil }
		self = .points(number * factor)
	}

	/// A validated image width for inline CSS, preserving the authored unit.
	static func imageWidthCSS(_ value: String) -> String? {
		guard let (_, unit) = imageDimension(value) else { return nil }
		let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
		return text + (unit.isEmpty ? "px" : "")
	}

	private static func imageDimension(_ value: String) -> (number: Double, unit: String)? {
		guard let (number, unit) = split(value), number > 0 else { return nil }
		if unit == "%" { return (number, unit) }
		guard let factor = pointsPerUnit[unit.isEmpty ? "px" : unit], (number * factor).isFinite else { return nil }
		return (number, unit)
	}

	/// The length in points.
	public func points(fontSize: Double, bodyFontSize: Double, textWidth: Double) -> Double {
		switch self {
		case .points(let value): return value
		case .em(let value): return value * fontSize
		case .rem(let value): return value * bodyFontSize
		case .percent(let value): return value / 100 * textWidth
		}
	}

	private static let pointsPerUnit: [String: Double] = [
		"px": 0.75, "pt": 1, "pc": 12, "in": 72, "cm": 72 / 2.54, "mm": 72 / 25.4, "q": 72 / 101.6
	]

	/// A finite number and its lowercased unit.
	private static func split(_ value: String) -> (number: Double, unit: String)? {
		let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
		let digits = text.prefix { $0.isASCII && ($0.isNumber || "+-.".contains($0)) }
		guard digits.last?.isNumber == true, let number = Double(digits), number.isFinite else { return nil }
		return (number, text.dropFirst(digits.count).lowercased())
	}
}

extension MarkdownAttributes {
	/// The `width` attribute as a length, if it is one an image can be drawn at.
	public var imageWidth: MarkdownLength? { width.flatMap(MarkdownLength.init(imageDimension:)) }
}
