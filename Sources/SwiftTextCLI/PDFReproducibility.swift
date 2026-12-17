import ArgumentParser
import Foundation

/// Shared policy for both render engines. An explicit build epoch takes precedence
/// over the flag; ordinary renders retain the engine's existing metadata policy.
enum PDFReproducibility {
	static func date(deterministic: Bool, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Date? {
		if let epoch = environment["SOURCE_DATE_EPOCH"] {
			guard !epoch.isEmpty, epoch.utf8.allSatisfy({ (48 ... 57).contains($0) }),
			      let seconds = Int64(epoch), seconds <= 253_402_300_799 else {
				throw ValidationError("SOURCE_DATE_EPOCH must be a non-negative integer number of Unix seconds through year 9999.")
			}
			return Date(timeIntervalSince1970: TimeInterval(seconds))
		}
		return deterministic ? Date(timeIntervalSince1970: 0) : nil
	}
}
