//
//  TextRecognitionErrorTests.swift
//  SwiftTextOCRTests
//

import Foundation
import Testing

#if canImport(Vision) && canImport(PDFKit)
import CoreGraphics
import PDFKit
import Vision

@testable import SwiftTextOCR
@testable import SwiftTextPDF

struct TextRecognitionErrorTests {
	@Test("A recogniser that fails throws Vision's error")
	func failingRecogniserThrows() throws {
		let image = try blankImage()
		let recognizer = FailingTextRecognizer()

		do {
			_ = try image.textLinesThrowing(
				imageSize: CGSize(width: image.width, height: image.height),
				recognizer: recognizer)
			Issue.record("A failed recognition must throw, not return an empty page")
		} catch {
			let description = describeTextRecognitionError(error)
			#expect(description.contains("Vision request failed"))
			#expect(description.contains(FailingTextRecognizer.reason))
		}
	}

	@Test("The non-throwing API logs a failed recognition and returns no lines")
	func nonThrowingAPIReturnsEmptyOnFailure() throws {
		let image = try blankImage()
		let lines = image.textLines(
			imageSize: CGSize(width: image.width, height: image.height),
			recognizer: FailingTextRecognizer())
		#expect(lines.isEmpty)
	}

	@Test("A page on which nothing is recognised still gives an empty result")
	func emptyPageReturnsEmpty() throws {
		let image = try blankImage()
		let size = CGSize(width: image.width, height: image.height)

		#expect(try image.textLinesThrowing(imageSize: size, recognizer: EmptyTextRecognizer()).isEmpty)
		#expect(image.textLines(imageSize: size, recognizer: EmptyTextRecognizer()).isEmpty)
	}

	@Test("Vision finds nothing on a blank page, or the caller hears that it failed")
	func blankPageWithVision() throws {
		let image = try blankImage()
		let size = CGSize(width: image.width, height: image.height)

		do {
			#expect(try image.textLinesThrowing(imageSize: size).isEmpty)
			#expect(try image.extractTextThrowing(imageSize: size).isEmpty)
		} catch {
			// Text recognition doesn't work on every host: on GitHub's virtual Macs it fails
			// at times. What must never come back then is an empty page.
			#expect(describeTextRecognitionError(error).contains("Vision request failed"))
		}
	}

	@Test("A failed page of a longer document names the page")
	func documentFailureNamesThePage() throws {
		let document = try twoBlankPages()
		let recognizer = FailOnCallTextRecognizer(failOnCall: 2)

		do {
			_ = try document.textLinesThrowing(forceOCR: true, recognizer: recognizer)
			Issue.record("A failed page must throw, not return the rest of the document")
		} catch {
			let description = describeTextRecognitionError(error)
			#expect(description.contains("page 2"))
			#expect(description.contains(FailingTextRecognizer.reason))
		}
	}
}

private struct RecognizerFailure: Error, LocalizedError {
	var errorDescription: String? { FailingTextRecognizer.reason }
}

private struct FailingTextRecognizer: TextRecognizing {
	static let reason = "recognizer refused the image"

	func recognizeText(in image: CGImage, languages: [String]) throws -> [VNRecognizedTextObservation] {
		throw OCRError.visionRequestFailed(RecognizerFailure())
	}
}

private struct EmptyTextRecognizer: TextRecognizing {
	func recognizeText(in image: CGImage, languages: [String]) throws -> [VNRecognizedTextObservation] {
		[]
	}
}

/// Fails on the Nth recognition so a two-page document can succeed on page 1
/// and fail on page 2.
private final class FailOnCallTextRecognizer: TextRecognizing {
	private let failOnCall: Int
	private var calls = 0

	init(failOnCall: Int) {
		self.failOnCall = failOnCall
	}

	func recognizeText(in image: CGImage, languages: [String]) throws -> [VNRecognizedTextObservation] {
		calls += 1
		if calls == failOnCall {
			throw OCRError.visionRequestFailed(RecognizerFailure())
		}
		return []
	}
}

private func blankImage(width: Int = 200, height: Int = 200) throws -> CGImage {
	let colorSpace = CGColorSpaceCreateDeviceRGB()
	let context = try #require(CGContext(
		data: nil,
		width: width,
		height: height,
		bitsPerComponent: 8,
		bytesPerRow: 0,
		space: colorSpace,
		bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
	context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
	context.fill(CGRect(x: 0, y: 0, width: width, height: height))
	return try #require(context.makeImage())
}

private func twoBlankPages() throws -> PDFDocument {
	let data = NSMutableData()
	var box = CGRect(x: 0, y: 0, width: 200, height: 200)
	let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
	let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
	for _ in 0..<2 {
		context.beginPDFPage(nil)
		context.setFillColor(gray: 1, alpha: 1)
		context.fill(box)
		context.endPDFPage()
	}
	context.closePDF()
	return try #require(PDFDocument(data: data as Data))
}
#endif
