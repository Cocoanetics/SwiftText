#if os(macOS)
import Foundation
import SwiftTextOCR
import Testing

@testable import SwiftTextCLI

@Suite("Reading a page of a longer document")
struct PageRecognitionErrorTests {
	private struct DiskFull: LocalizedError {
		var errorDescription: String? { "No space left on device" }
	}

	@Test("A page that can't be read is named, with the reason")
	func failureNamesThePage() async {
		await #expect {
			try await readingPage(1) { throw DocumentScannerError.requestFailed(DiskFull()) }
		} throws: { error in
			"\(error)" == "Text recognition failed on page 2: Vision request failed: No space left on device"
		}
	}

	@Test("A page that can be read keeps its result")
	func resultPassesThrough() async throws {
		#expect(try await readingPage(0) { "text" } == "text")
		#expect(try await structureIfAny { "blocks" } == "blocks")
	}

	@Test("A page without a document is a page without structure, not a failure")
	func noDocumentIsNoStructure() async throws {
		let blocks = try await readingPage(4) {
			try await structureIfAny { () -> String in throw DocumentScannerError.unrecognizedDocument }
		}
		#expect(blocks == nil)
	}

	@Test("Any other failure to find the structure is still a failure")
	func otherFailuresAreKept() async {
		await #expect(throws: DocumentScannerError.self) {
			try await structureIfAny { throw DocumentScannerError.visionUnavailable }
		}
	}
}
#endif
