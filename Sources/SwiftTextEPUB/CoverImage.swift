//  CoverImage.swift
//  SwiftTextEPUB
//
//  Sniffs a cover image's format from its bytes so the OPF manifest can declare
//  the right media-type and the cover page can size its SVG wrapper to the
//  image's pixel dimensions (the technique Apple Books and other reading systems
//  want for a full-bleed cover).

import Foundation
import SwiftTextCore

/// A resolved cover image ready to embed: its bytes, in-package path, declared
/// media-type, and pixel dimensions when they can be read from the header.
struct CoverImage {
	let data: Data
	/// Path inside the container, e.g. `images/cover.jpg`.
	let path: String
	let mediaType: String
	let width: Int?
	let height: Int?

	/// Resolves a cover from raw bytes, sniffing the format (falling back to the
	/// original filename's extension, then JPEG). Returns `nil` for empty data.
	init?(data: Data, originalFilename: String?) {
		guard !data.isEmpty else { return nil }
		self.data = data

		let bytes = [UInt8](data.prefix(16))
		let (mediaType, ext) = Self.format(bytes: bytes, filename: originalFilename)
		self.mediaType = mediaType
		self.path = "images/cover.\(ext)"

		if let size = ImageDimensions.dimensions(of: [UInt8](data)) {
			self.width = size.width
			self.height = size.height
		} else {
			self.width = nil
			self.height = nil
		}
	}

	/// Maps magic bytes (then a filename extension) to an EPUB core media-type.
	private static func format(bytes: [UInt8], filename: String?) -> (mediaType: String, ext: String) {
		EpubImageFormat.sniff(bytes) ?? EpubImageFormat.fromExtension(of: filename) ?? ("image/jpeg", "jpg")
	}
}
