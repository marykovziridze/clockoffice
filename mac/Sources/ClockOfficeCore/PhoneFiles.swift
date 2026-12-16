import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Files the phone sends along with a message. They are saved on this Mac, as the Mac's own box saves a pasted
/// screenshot, and the session is told where they are. Only kinds a session reads are taken; a name from the phone
/// never decides where a file goes.
public final class PhoneFiles: @unchecked Sendable {
    public static let limit = 8 * 1_048_576, perMessage = 4
    static let papers: Set<String> = ["pdf", "txt", "md", "csv", "json", "rtf", "docx", "xlsx", "pptx"]
    private let folder: URL
    private let lock = NSLock()
    private var known: [String: String] = [:]

    public init(folder: URL) { self.folder = folder }

    /// Saves one, and gives the name the phone knows it by. Nil: a kind that is not taken, or it could not be saved.
    func save(_ data: Data, named: String) -> String? {
        guard !data.isEmpty, data.count <= Self.limit else { return nil }
        let ext = (named as NSString).pathExtension.lowercased()
        let id = UUID().uuidString.lowercased(), tail = String(id.prefix(6))
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"
        let name: String
        if Linker.pictureTypes.contains(ext) {
            // By what is in it, not by what it is called.
            guard let s = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(s) > 0, let kind = CGImageSourceGetType(s),
                  let real = UTType(kind as String)?.preferredFilenameExtension, Linker.pictureTypes.contains(real) else { return nil }
            name = "Phone-\(f.string(from: Date()))-\(tail).\(real)"
        } else if Self.papers.contains(ext) {
            let stem = (named as NSString).deletingPathExtension.folding(options: .diacriticInsensitive, locale: nil)
                .map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") ? $0 : "-" }
            let plain = String(stem).split(separator: "-").joined(separator: "-").prefix(40)
            name = "\(plain.isEmpty ? "File" : String(plain))-\(tail).\(ext)"
        } else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = folder.appendingPathComponent(name).path
        guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else { return nil }
        lock.withLock { known[id] = path }
        return id
    }

    /// Where the phone's files are; nil when one of them is not there any more.
    func paths(_ ids: [String]) -> [String]? {
        let found = ids.compactMap { id in lock.withLock { known[id] } }.filter { FileManager.default.fileExists(atPath: $0) }
        return found.count == ids.count ? found : nil
    }

    /// Clears files sent more than a month ago.
    public func tidy(now: Date = Date()) {
        for f in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, now.timeIntervalSince(d) > 30 * 86_400 { try? FileManager.default.removeItem(at: f) }
        }
    }

    /// A picture's width and height as it is seen, from the file's head only.
    static func shape(_ path: String) -> (Int, Int)? {
        guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, w > 0, h > 0 else { return nil }
        return ((p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) > 4 ? (h, w) : (w, h)
    }

    /// A picture of a conversation, made small for the phone. Always drawn anew: whatever else a file holds (a place,
    /// a camera) stays here, and a file that is no picture gives nothing.
    static func small(_ path: String, side: Int = 1400) -> Data? {
        guard Linker.pictureTypes.contains((path as NSString).pathExtension.lowercased()),
              let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size <= 40 * 1_048_576,
              let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let im = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                 kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, im, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(d) ? out as Data : nil
    }
}
