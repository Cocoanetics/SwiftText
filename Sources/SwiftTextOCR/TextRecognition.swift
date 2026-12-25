//
//  TextRecognition.swift
//  SwiftTextOCR
//

import Foundation
#if canImport(Vision)
import Vision
#endif

/// Writes a recognition failure to stderr so a caller of the non-throwing
/// `textLines()` / `extractText()` API can still see why a page came back empty.
package func logTextRecognitionFailure(_ error: Error) {
	FileHandle.standardError.write(Data("Text recognition failed: \(describeTextRecognitionError(error))\n".utf8))
}

func describeTextRecognitionError(_ error: Error) -> String {
	if let ocrError = error as? OCRError {
		return ocrError.description
	}
	return error.localizedDescription
}

#if canImport(Vision)
/// Runs text recognition on one image. Production uses Vision; tests substitute
/// a recogniser that fails or that finds nothing.
@available(iOS 13.0, tvOS 13.0, macOS 10.15, visionOS 1.0, *)
package protocol TextRecognizing {
	func recognizeText(in image: CGImage, languages: [String]) throws -> [VNRecognizedTextObservation]
}

/// Vision's `VNRecognizeTextRequest`. A successful request with no observations
/// is an empty page, not a failure.
@available(iOS 13.0, tvOS 13.0, macOS 10.15, visionOS 1.0, *)
package struct VisionTextRecognizer: TextRecognizing {
	package init() {}

	package func recognizeText(in image: CGImage, languages: [String]) throws -> [VNRecognizedTextObservation] {
		let requestHandler = VNImageRequestHandler(cgImage: image, options: [:])
		let textRecognitionRequest = makeTextRecognitionRequest(languages: languages)

		do {
			try requestHandler.perform([textRecognitionRequest])
		} catch {
			throw OCRError.visionRequestFailed(error)
		}

		return textRecognitionRequest.results ?? []
	}
}
#endif
