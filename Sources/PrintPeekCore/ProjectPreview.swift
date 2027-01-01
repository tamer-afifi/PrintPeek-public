import Foundation
import Darwin
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import ZIPFoundation

public enum PreviewError: Error, LocalizedError, Equatable {
    case unsupported, limit, invalidArchive, invalidImage, duplicate, busy, deadline
    public var errorDescription: String? {
        switch self {
        case .unsupported: return "No supported embedded preview was found."
        case .limit: return "This project exceeds PrintPeek’s preview limits."
        case .invalidArchive: return "The project archive is invalid."
        case .invalidImage: return "The project contains an invalid preview image."
        case .busy: return "PrintPeek is busy. Please retry in a moment."
        case .deadline: return "Preview processing timed out. You can retry."
        case .duplicate: return "The project contains ambiguous preview entries."
        }
    }
}

public struct PlatePreview {
    public let plate: Int?
    public let image: CGImage
    public var title: String { plate.map { "Plate \($0)" } ?? "Project preview" }
}

public enum ProjectPreview {
    static let maxArchive = 128 * 1024 * 1024
    static let maxImage = 8 * 1024 * 1024
    static let maxTotal = 32 * 1024 * 1024

    public static func read(_ url: URL, firstOnly: Bool = false) throws -> [PlatePreview] {
        return try readArchive(readSnapshot(url, limit: firstOnly ? 32 * 1024 * 1024 : maxArchive), firstOnly: firstOnly)
    }

    static func readSnapshot(_ url: URL, allowedExtension: String = "3mf", limit: Int = maxArchive) throws -> Data {
        try ResourceBudget.check()
        guard url.isFileURL, url.pathExtension.lowercased() == allowedExtension else { throw PreviewError.unsupported }
        // Open the object once, refusing symbolic links and avoiding blocking on special files.
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { throw PreviewError.unsupported }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard Darwin.fstat(fd, &before) == 0, before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw PreviewError.unsupported
        }
        guard before.st_size > 0, before.st_size <= Int64(limit) else { throw PreviewError.limit }
        let size = Int(before.st_size)
        var bytes = Data()
        while let chunk = try handle.read(upToCount: min(256 * 1024, limit + 1 - bytes.count)), !chunk.isEmpty {
            guard chunk.count <= limit - bytes.count else { throw PreviewError.limit }
            try ResourceBudget.check()
            bytes.append(chunk)
        }
        var after = stat()
        guard Darwin.fstat(fd, &after) == 0, bytes.count == size, after.st_size == before.st_size,
              after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
              after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec,
              after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec else { throw PreviewError.invalidArchive }
        try ResourceBudget.check()
        return bytes
    }

    static func plateNumber(_ path: String) -> Int? {
        let prefix = "Metadata/plate_"
        guard path.hasPrefix(prefix), path.hasSuffix(".png") else { return nil }
        let digits = path.dropFirst(prefix.count).dropLast(4)
        guard (1...4).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(digits), number > 0, String(number) == String(digits) else { return nil }
        return number
    }

    static func readArchive(_ bytes: Data, firstOnly: Bool = false) throws -> [PlatePreview] {
        try ResourceBudget.check()
        guard !bytes.isEmpty, bytes.count <= maxArchive else { throw PreviewError.limit }
        let archive = try Archive(data: bytes, accessMode: .read)
        var plates: [Int: Entry] = [:]
        var thumbnail: Entry?
        for entry in try CheckedArchive.entries(archive) {
            try ResourceBudget.check()
            let plate = plateNumber(entry.path)
            guard plate != nil || entry.path == "Metadata/thumbnail.png" else { continue }
            guard entry.type == .file else { throw PreviewError.invalidArchive }
            guard entry.uncompressedSize > 0, entry.uncompressedSize <= UInt64(maxImage),
                  entry.compressedSize <= UInt64(maxArchive) else { throw PreviewError.limit }
            if let plate {
                guard plates[plate] == nil else { throw PreviewError.duplicate }
                guard plates.count < 16 else { throw PreviewError.limit }
                plates[plate] = entry
            } else {
                guard thumbnail == nil else { throw PreviewError.duplicate }
                thumbnail = entry
            }
        }
        var selected: [(Int?, Entry)] = plates.keys.sorted().compactMap { id in
            plates[id].map { (Optional(id), $0) }
        }
        if selected.isEmpty, let thumbnail { selected = [(nil, thumbnail)] }
        guard !selected.isEmpty else { throw PreviewError.unsupported }
        if firstOnly { selected = Array(selected.prefix(1)) }
        var total = 0
        var remainingPixels = 32_000_000
        return try selected.map { plate, entry in
            try ResourceBudget.check()
            var data = Data()
            let checksum = try archive.extract(entry, bufferSize: 64 * 1024, skipCRC32: false) { chunk in
                try ResourceBudget.check()
                guard chunk.count <= maxImage - data.count, chunk.count <= maxTotal - total else {
                    throw PreviewError.limit
                }
                data.append(chunk)
                total += chunk.count
            }
            guard UInt64(data.count) == entry.uncompressedSize, checksum == entry.checksum else {
                throw PreviewError.invalidArchive
            }
            return PlatePreview(plate: plate, image: try decodePNG(data, remainingPixels: &remainingPixels, maxEdge: firstOnly ? 512 : 800))
        }
    }

    static func decodePNG(_ data: Data, remainingPixels: inout Int, maxEdge: Int) throws -> CGImage {
        guard data.count <= maxImage, data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source), type as String == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              (1...4096).contains(width), (1...4096).contains(height),
              width * height <= 16_000_000 else { throw PreviewError.invalidImage }
        let pixels = width * height
        guard pixels <= remainingPixels else { throw PreviewError.limit }
        remainingPixels -= pixels
        try ResourceBudget.check()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PreviewError.invalidImage
        }
        try ResourceBudget.check()
        return image
    }
}
