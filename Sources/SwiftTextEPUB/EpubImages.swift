//  EpubImages.swift
//  SwiftTextEPUB
//
//  Packages the local images a chapter body references. Every `<img src>` that
//  resolves to a readable SVG/PNG/JPEG/GIF/WebP file is copied into
//  `OEBPS/images/` once, listed in the manifest with its media type, and the
//  chapter's `src` is rewritten to point at the copy. Remote, `data:` and
//  unreadable sources are left as they are, and nothing is read from disk unless
//  the caller gives a base directory.

import Foundation

/// An EPUB core media type and the file extension that goes with it.
enum EpubImageFormat {

	/// The format read from the file's contents, or `nil` when they match none.
	static func sniff(_ data: Data) -> (mediaType: String, ext: String)? {
		let bytes = [UInt8](data.prefix(16))
		if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
			return ("image/jpeg", "jpg")
		}
		if bytes.count >= 8, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
			return ("image/png", "png")
		}
		if bytes.count >= 6, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 { // "GIF"
			return ("image/gif", "gif")
		}
		if bytes.count >= 12, bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46, // RIFF
		   bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {                  // WEBP
			return ("image/webp", "webp")
		}
		if hasSVGRoot(data) {
			return ("image/svg+xml", "svg")
		}
		return nil
	}

	/// Whether `data` is XML whose root element is `<svg>` (or `<prefix:svg>`):
	/// a BOM, the XML declaration, comments, processing instructions and a
	/// doctype may come first. Other markup, such as HTML or a plist, is not SVG.
	private static func hasSVGRoot(_ data: Data) -> Bool {
		var text = String(decoding: data.prefix(64 * 1024), as: UTF8.self)[...]
		if text.first == "\u{FEFF}" { text = text.dropFirst() }
		while true {
			text = text.drop(while: \.isWhitespace)
			let end: String
			if text.hasPrefix("<?") {
				end = "?>"
			} else if text.hasPrefix("<!--") {
				end = "-->"
			} else if text.hasPrefix("<!") {
				// A doctype; its internal subset (`[…]`) may hold `>` itself.
				guard let gt = text.firstIndex(of: ">") else { return false }
				let hasSubset = text[..<gt].contains("[")
				guard let close = hasSubset ? text.range(of: "]>") : gt..<text.index(after: gt) else { return false }
				text = text[close.upperBound...]
				continue
			} else {
				break
			}
			guard let close = text.range(of: end) else { return false }
			text = text[close.upperBound...]
		}
		guard text.hasPrefix("<") else { return false }
		let name = text.dropFirst().prefix { !$0.isWhitespace && $0 != ">" && $0 != "/" }
		return name == "svg" || name.hasSuffix(":svg")
	}

	/// The format a filename's extension names, or `nil` for anything else.
	static func fromExtension(of filename: String?) -> (mediaType: String, ext: String)? {
		switch (filename as NSString?)?.pathExtension.lowercased() {
		case "jpg", "jpeg": return ("image/jpeg", "jpg")
		case "png": return ("image/png", "png")
		case "gif": return ("image/gif", "gif")
		case "webp": return ("image/webp", "webp")
		case "svg": return ("image/svg+xml", "svg")
		default: return nil
		}
	}
}

/// A body image copied into the package.
struct EpubImage {
	/// Manifest item id, e.g. `img-1`.
	let id: String
	/// Path inside the content directory, e.g. `images/photo.png`.
	let path: String
	let mediaType: String
	let data: Data
}

/// Collects the images the chapters reference and rewrites their `src`.
struct EpubImageCollector {
	/// The directory relative sources resolve against — the Markdown file's.
	/// Setting it allows reading local files at all: without one nothing is
	/// read from disk and every `src` is left as written.
	let baseURL: URL?
	/// In-package paths already taken (the cover), so no image overwrites them.
	private var takenPaths: Set<String>
	private(set) var images: [EpubImage] = []
	/// The in-package path of each source file already copied.
	private var pathsByFile: [String: String] = [:]

	init(baseURL: URL?, reservedPaths: Set<String> = []) {
		self.baseURL = baseURL
		self.takenPaths = Set(reservedPaths.map { $0.lowercased() })
	}

	/// `xhtml` with every packaged image's `src` pointing at its copy, relative
	/// to a chapter in `text/`.
	mutating func rewrite(_ xhtml: String) -> String {
		var result = ""
		var remainder = xhtml[...]
		// Text and code are escaped by the renderer, so only real tags match.
		while let tag = remainder.range(of: #"<img\s[^>]*>"#, options: .regularExpression) {
			result += remainder[..<tag.lowerBound]
			let tagText = remainder[tag]
			if let value = tagText.range(of: #"(?<=\ssrc=")[^"]*"#, options: .regularExpression),
			   let path = packagedPath(forSource: Self.unescape(String(tagText[value]))) {
				result += tagText[..<value.lowerBound] + XML.escapeAttribute("../" + path) + tagText[value.upperBound...]
			} else {
				result += tagText
			}
			remainder = remainder[tag.upperBound...]
		}
		return result + remainder
	}

	/// The in-package path of the image at `source`, copying it on first use;
	/// `nil` when it isn't a readable local image in a supported format. A
	/// fragment (`diagram.svg#detail`) is kept on the returned path.
	private mutating func packagedPath(forSource source: String) -> String? {
		guard let (url, fragment) = resolvedURL(source) else { return nil }
		let suffix = fragment.map { "#" + $0 } ?? ""
		let key = url.standardizedFileURL.path
		if let path = pathsByFile[key] { return path + suffix }
		guard let data = try? Data(contentsOf: url), !data.isEmpty,
		      let format = EpubImageFormat.sniff(data)
		else { return nil }

		let path = uniquePath(for: url, ext: format.ext)
		takenPaths.insert(path.lowercased())
		pathsByFile[key] = path
		images.append(EpubImage(id: "img-\(images.count + 1)", path: path, mediaType: format.mediaType, data: data))
		return path + suffix
	}

	/// A local file URL for `source` and its fragment, or `nil` for remote and
	/// `data:` sources and files that don't exist.
	private func resolvedURL(_ source: String) -> (url: URL, fragment: String?)? {
		let source = source.trimmingCharacters(in: .whitespaces)
		guard baseURL != nil, !source.isEmpty, !source.hasPrefix("#") else { return nil }
		if let url = URL(string: source), let scheme = url.scheme?.lowercased(), scheme.count > 1 {
			guard scheme == "file", FileManager.default.fileExists(atPath: url.path) else { return nil }
			return (url, url.fragment)
		}
		// A file name may itself contain `#`, so the whole source is tried before
		// the part ahead of a fragment.
		if let url = resolvedFileURL(source) { return (url, nil) }
		if let hash = source.firstIndex(of: "#"), let url = resolvedFileURL(String(source[..<hash])) {
			return (url, String(source[source.index(after: hash)...]))
		}
		return nil
	}

	/// The existing local file at `path`, absolute or relative to ``baseURL``.
	private func resolvedFileURL(_ path: String) -> URL? {
		// A Markdown path may be written raw (`my photo.png`) or percent-encoded
		// (`my%20photo.png`); try it as written first.
		var candidates = [path]
		if let decoded = path.removingPercentEncoding, decoded != path { candidates.append(decoded) }
		for candidate in candidates {
			let url: URL
			if Self.isAbsolutePath(candidate) {
				url = URL(fileURLWithPath: candidate)
			} else if let baseURL {
				url = baseURL.appendingPathComponent(candidate)
			} else {
				return nil
			}
			if FileManager.default.fileExists(atPath: url.path) { return url }
		}
		return nil
	}

	/// Whether `path` is absolute on this platform: `/…`, and on Windows also a
	/// drive-qualified (`C:/…`, `C:\…`) path or one starting with `\` (UNC
	/// `\\server\…` or the current drive's root).
	private static func isAbsolutePath(_ path: String) -> Bool {
		if path.hasPrefix("/") { return true }
		#if os(Windows)
		if path.hasPrefix("\\") { return true }
		let scalars = Array(path.unicodeScalars.prefix(3))
		return scalars.count == 3 && scalars[0].isASCII && CharacterSet.letters.contains(scalars[0])
			&& scalars[1] == ":" && (scalars[2] == "/" || scalars[2] == "\\")
		#else
		return false
		#endif
	}

	/// `images/<name>.<ext>` with the name reduced to characters that need no
	/// escaping in an href, numbered when another file already took it.
	private func uniquePath(for url: URL, ext: String) -> String {
		let stem = url.deletingPathExtension().lastPathComponent
		var name = String(stem.unicodeScalars.map { scalar -> Character in
			let isSafe = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" || scalar == ".")
			return isSafe ? Character(scalar) : "-"
		})
		if name.isEmpty || name.hasPrefix(".") { name = "image" + name }
		// Keep the file's own extension (`.jpeg` stays `.jpeg`) unless it names another format.
		let suffix = EpubImageFormat.fromExtension(of: url.lastPathComponent)?.ext == ext ? url.pathExtension.lowercased() : ext
		var path = "images/\(name).\(suffix)"
		var counter = 2
		while takenPaths.contains(path.lowercased()) {
			path = "images/\(name)-\(counter).\(suffix)"
			counter += 1
		}
		return path
	}

	/// Reverses the renderer's attribute escaping.
	private static func unescape(_ value: String) -> String {
		value
			.replacingOccurrences(of: "&quot;", with: "\"")
			.replacingOccurrences(of: "&lt;", with: "<")
			.replacingOccurrences(of: "&gt;", with: ">")
			.replacingOccurrences(of: "&#39;", with: "'")
			.replacingOccurrences(of: "&amp;", with: "&")
	}
}
