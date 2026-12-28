// Running a web view's print operation, and telling when that print has ended. AppKit-only; see
// `WebKitBrowser.paginatedPDFData(from:paperSize:endTimeout:)`.
#if os(macOS)
import AppKit
import WebKit

/// Bridges NSPrintOperation's delegate callback to async/await. AppKit-only:
/// the UIKit pipeline needs no such bridge — `UIPrintPageRenderer` paginates
/// synchronously and draws straight into a PDF context.
@available(macOS 10.15, *)
final class PrintOperationHelper: NSObject {
	private var continuation: CheckedContinuation<Data, Error>?
	private var outputURL: URL?

	@MainActor
	func run(_ operation: NSPrintOperation, outputURL: URL) async throws -> Data {
		self.outputURL = outputURL
		defer { Self.endPrint() }

		return try await withCheckedThrowingContinuation { continuation in
			self.continuation = continuation
			operation.runModal(
				for: NSWindow(),
				delegate: self,
				didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
				contextInfo: nil
			)
		}
	}

	/// Has WebKit end the print before the web view is used again.
	///
	/// WebKit does so from a timer in the main run loop's default mode, some time after the operation
	/// has finished: late on a busy machine, and not at all while a panel or a menu keeps the loop in
	/// another mode. A print that starts earlier is taken for a part of the one before. The page gets
	/// no `beforeprint` for it, on which `prepareTablesForPrinting(in:paperSize:)` relies.
	///
	/// Timers fire in the order of their dates, so WebKit's has fired when the one set here has.
	/// The page may still see the print end later than that; see ``PrintEndObserver``.
	@MainActor
	private static func endPrint() {
		let timer = Timer(timeInterval: 0, repeats: false) { _ in }
		RunLoop.main.add(timer, forMode: .default)
		while timer.isValid {
			RunLoop.main.run(mode: .default, before: .distantPast)
		}
	}

	@objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
		guard let outputURL else {
			continuation?.resume(throwing: WebKitBrowserError.printFailed)
			return
		}

		if success, FileManager.default.fileExists(atPath: outputURL.path) {
			do {
				let data = try Data(contentsOf: outputURL)
				try? FileManager.default.removeItem(at: outputURL)
				continuation?.resume(returning: data)
			} catch {
				try? FileManager.default.removeItem(at: outputURL)
				continuation?.resume(throwing: error)
			}
		} else {
			try? FileManager.default.removeItem(at: outputURL)
			continuation?.resume(throwing: WebKitBrowserError.printFailed)
		}
	}
}

/// Tells when the page has seen a print end.
///
/// WebKit ending the print is not enough: a script sent to the page right after it was seen to run
/// before the page's `afterprint` (#335), on which the print preparation takes its changes back.
/// The next use of the page would then find them still in place.
@available(macOS 11.0, *)
@MainActor
final class PrintEndObserver {
	/// Keeps the state out of the page's sight. Its events reach the listeners of every world.
	private static let world = WKContentWorld.world(name: "SwiftTextPrintEnd")

	private let webView: WKWebView
	private var continuation: CheckedContinuation<Void, Never>?

	init(webView: WKWebView) {
		self.webView = webView
	}

	func observeNextPrint() async {
		_ = try? await webView.evaluateJavaScript("""
		(function() {
			const state = { ended: null };
			window.swiftTextPrint = state;
			window.addEventListener('beforeprint', () => {
				state.ended = new Promise(resolve => {
					window.addEventListener('afterprint', () => resolve(true), { once: true, capture: true });
				});
			}, { once: true, capture: true });
			return true;
		})();
		""", in: nil, contentWorld: Self.world)
	}

	/// Returns at once if the page saw no print begin. WebKit fails the script if the web content
	/// process dies; the timeout is for a page that hangs or keeps the event from its listeners.
	func wait(timeout: TimeInterval) async {
		let deadline = Task {
			try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
			if !Task.isCancelled { finish() }
		}
		await withCheckedContinuation { continuation in
			self.continuation = continuation
			let script = "return window.swiftTextPrint ? await window.swiftTextPrint.ended : null;"
			webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: Self.world) { _ in self.finish() }
		}
		deadline.cancel()
	}

	private func finish() {
		continuation?.resume()
		continuation = nil
	}
}
#endif
