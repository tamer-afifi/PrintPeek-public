//
//  Archive.swift
//  ZIPFoundation
//
//  Copyright © 2017-2026 Thomas Zoechling, https://www.peakstep.com and the ZIP Foundation project authors.
//  Released under the MIT License.
//
//  See https://github.com/weichsel/ZIPFoundation/blob/main/LICENSE for license information.
//

import Foundation
#if canImport(Android)
import Android
#endif

/// The default chunk size when reading entry data from an archive.
public let defaultReadChunkSize = Int(16*1024)
/// The default chunk size when writing entry data to an archive.
public let defaultWriteChunkSize = defaultReadChunkSize
/// The default permissions for newly added entries.
public let defaultFilePermissions = UInt16(0o644)
/// The default permissions for newly added directories.
public let defaultDirectoryPermissions = UInt16(0o755)
let defaultPOSIXBufferSize = defaultReadChunkSize
let defaultDirectoryUnitCount = Int64(1)
let minEndOfCentralDirectoryOffset = Int64(22)
let maxDirectoryEndOffset = Int64(66000)
/// The maximum size of a symlink destination. Longer destinations are not usable as a path on any platform.
let maxSymbolicLinkDestinationSize = 4096
let endOfCentralDirectoryStructSignature = 0x06054b50
let localFileHeaderStructSignature = 0x04034b50
let dataDescriptorStructSignature = 0x08074b50
let centralDirectoryStructSignature = 0x02014b50
let memoryURLScheme = "memory"

/// A sequence of uncompressed or compressed ZIP entries.
///
/// You use an `Archive` to create, read or update ZIP files.
/// To read an existing ZIP file, you have to pass in an existing file `URL` and `AccessMode.read`:
///
///     var archiveURL = URL(fileURLWithPath: "/path/file.zip")
///     var archive = Archive(url: archiveURL, accessMode: .read)
///
/// An `Archive` is a sequence of entries. You can
/// iterate over an archive using a `for`-`in` loop to get access to individual `Entry` objects:
///
///     for entry in archive {
///         print(entry.path)
///     }
///
/// Each `Entry` in an `Archive` is represented by its `path`. You can
/// use `path` to retrieve the corresponding `Entry` from an `Archive` via subscripting:
///
///     let entry = archive['/path/file.txt']
///
/// To create a new `Archive`, pass in a non-existing file URL and `AccessMode.create`. To modify an
/// existing `Archive` use `AccessMode.update`:
///
///     var archiveURL = URL(fileURLWithPath: "/path/file.zip")
///     var archive = Archive(url: archiveURL, accessMode: .update)
///     try archive?.addEntry("test.txt", relativeTo: baseURL, compressionMethod: .deflate)
public final class Archive: Sequence {

    typealias LocalFileHeader = Entry.LocalFileHeader
    typealias DataDescriptor = Entry.DefaultDataDescriptor
    typealias ZIP64DataDescriptor = Entry.ZIP64DataDescriptor
    typealias CentralDirectoryStructure = Entry.CentralDirectoryStructure

    /// An error that occurs during reading, creating or updating a ZIP file.
    public enum ArchiveError: Error {
        /// Thrown when an archive file is either damaged or inaccessible.
        case unreadableArchive
        /// Thrown when an archive is either opened with AccessMode.read or the destination file is unwritable.
        case unwritableArchive
        /// Thrown when the path of an `Entry` cannot be stored in an archive.
        case invalidEntryPath
        /// Thrown when an `Entry` can't be stored in the archive with the proposed compression method.
        case invalidCompressionMethod
        /// Thrown when the stored checksum of an `Entry` doesn't match the checksum during reading.
        case invalidCRC32
        /// Thrown when an extract, add or remove operation was canceled.
        case cancelledOperation
        /// Thrown when an extract operation was called with zero or negative `bufferSize` parameter.
        case invalidBufferSize
        /// Thrown when uncompressedSize/compressedSize exceeds `Int64.max` (Imposed by file API).
        case invalidEntrySize
        /// Thrown when the offset of local header data exceeds `Int64.max` (Imposed by file API).
        case invalidLocalHeaderDataOffset
        /// Thrown when the size of local header exceeds `Int64.max` (Imposed by file API).
        case invalidLocalHeaderSize
        /// Thrown when the offset of central directory exceeds `Int64.max` (Imposed by file API).
        case invalidCentralDirectoryOffset
        /// Thrown when the size of central directory exceeds `UInt64.max` (Imposed by ZIP specification).
        case invalidCentralDirectorySize
        /// Thrown when number of entries in central directory exceeds `UInt64.max` (Imposed by ZIP specification).
        case invalidCentralDirectoryEntryCount
        /// Thrown when an archive does not contain the required End of Central Directory Record.
        case missingEndOfCentralDirectoryRecord
        /// Thrown when an entry contains a symlink pointing to a path outside the destination directory.
        case uncontainedSymlink
    }

    /// The access mode for an `Archive`.
    public enum AccessMode: UInt {
        /// Indicates that a newly instantiated `Archive` should create its backing file.
        case create
        /// Indicates that a newly instantiated `Archive` should read from an existing backing file.
        case read
        /// Indicates that a newly instantiated `Archive` should update an existing backing file.
        case update

        /// Indicates that the archive can be written to.
        var isWritable: Bool { self != .read }
    }

    /// The version of an `Archive`
    enum Version: UInt16 {
        /// The minimum version for deflate compressed archives
        case v20 = 20
        /// The minimum version for archives making use of ZIP64 extensions
        case v45 = 45
    }

    enum ExtraFieldHeaderID: UInt16 {
        case zip64ExtendedInformation = 0x0001
    }

    struct EndOfCentralDirectoryRecord: DataSerializable {
        let endOfCentralDirectorySignature = UInt32(endOfCentralDirectoryStructSignature)
        let numberOfDisk: UInt16
        let numberOfDiskStart: UInt16
        let totalNumberOfEntriesOnDisk: UInt16
        let totalNumberOfEntriesInCentralDirectory: UInt16
        let sizeOfCentralDirectory: UInt32
        let offsetToStartOfCentralDirectory: UInt32
        let zipFileCommentLength: UInt16
        let zipFileCommentData: Data
        static let size = 22
    }

    /// URL of an Archive's backing file.
    public let url: URL
    /// Access mode for an archive file.
    public let accessMode: AccessMode
    var archiveFile: FILEPointer {
        willSet {
            fclose(self.archiveFile)
        }
    }
    var endOfCentralDirectoryRecord: EndOfCentralDirectoryRecord
    var zip64EndOfCentralDirectory: ZIP64EndOfCentralDirectory?
    var pathEncoding: String.Encoding?

    /// Declared central-directory record count; clients must reject incomplete iteration.
    public var declaredEntryCount: UInt64 { totalNumberOfEntriesInCentralDirectory }

    var totalNumberOfEntriesInCentralDirectory: UInt64 {
        zip64EndOfCentralDirectory?.record.totalNumberOfEntriesInCentralDirectory
        ?? UInt64(endOfCentralDirectoryRecord.totalNumberOfEntriesInCentralDirectory)
    }
    var sizeOfCentralDirectory: UInt64 {
        zip64EndOfCentralDirectory?.record.sizeOfCentralDirectory
        ?? UInt64(endOfCentralDirectoryRecord.sizeOfCentralDirectory)
    }
    var offsetToStartOfCentralDirectory: UInt64 {
        zip64EndOfCentralDirectory?.record.offsetToStartOfCentralDirectory
        ?? UInt64(endOfCentralDirectoryRecord.offsetToStartOfCentralDirectory)
    }

    /// Initializes a new ZIP `Archive`.
    ///
    /// You can use this initalizer to create new archive files or to read and update existing ones.
    /// The `mode` parameter indicates the intended usage of the archive: `.read`, `.create` or `.update`.
    /// - Parameters:
    ///   - url: File URL to the receivers backing file.
    ///   - mode: Access mode of the receiver.
    ///   - pathEncoding: Encoding for entry paths. Overrides the encoding specified in the archive.
    ///                   This encoding is only used when _decoding_ paths from the receiver.
    ///                   Paths of entries added with `addEntry` are always UTF-8 encoded.
    /// - Returns: An archive initialized with a backing file at the passed in file URL and the given access mode.
    /// - Throws: An error if the following criteria are not met or if the backing file is not a valid archive.
    /// - Note:
    ///   - The file URL _must_ point to an existing file for `AccessMode.read`.
    ///   - The file URL _must_ point to a non-existing file for `AccessMode.create`.
    ///   - The file URL _must_ point to an existing file for `AccessMode.update`.
    public init(url: URL, accessMode mode: AccessMode, pathEncoding: String.Encoding? = nil) throws {
        self.url = url
        self.accessMode = mode
        self.pathEncoding = pathEncoding
        let config = try Archive.makeBackingConfiguration(for: url, mode: mode)
        self.archiveFile = config.file
        self.endOfCentralDirectoryRecord = config.endOfCentralDirectoryRecord
        self.zip64EndOfCentralDirectory = config.zip64EndOfCentralDirectory
        setvbuf(self.archiveFile, nil, _IOFBF, Int(defaultPOSIXBufferSize))
    }

    #if swift(>=5.0) && (os(macOS) || os(iOS) || os(tvOS) || os(visionOS) || os(watchOS) || os(Linux))
    var memoryFile: MemoryFile?

    /// Initializes a new in-memory ZIP `Archive`.
    ///
    /// You can use this initalizer to create new in-memory archive files or to read and update existing ones.
    ///
    /// - Parameters:
    ///   - data: `Data` object used as backing for in-memory archives.
    ///   - mode: Access mode of the receiver.
    ///   - pathEncoding: Encoding for entry paths. Overrides the encoding specified in the archive.
    ///                   This encoding is only used when _decoding_ paths from the receiver.
    ///                   Paths of entries added with `addEntry` are always UTF-8 encoded.
    /// - Returns: An in-memory archive initialized with passed in backing data.
    /// - Note:
    ///   - The backing `data` _must_ contain a valid ZIP archive for `AccessMode.read` and `AccessMode.update`.
    ///   - The backing `data` _must_ be empty (or omitted) for `AccessMode.create`.
    public init(data: Data = Data(), accessMode mode: AccessMode, pathEncoding: String.Encoding? = nil) throws {
        let url = URL(string: "\(memoryURLScheme)://")!
        self.url = url
        self.accessMode = mode
        self.pathEncoding = pathEncoding
        let config = try Archive.makeBackingConfiguration(for: data, mode: mode)
        self.archiveFile = config.file
        self.memoryFile = config.memoryFile
        self.endOfCentralDirectoryRecord = config.endOfCentralDirectoryRecord
        self.zip64EndOfCentralDirectory = config.zip64EndOfCentralDirectory
    }
    #endif

    deinit {
        fclose(self.archiveFile)
    }

    /// Strict consistency check for in-memory packages. Unlike Sequence iteration, it
    /// requires the declared count, byte extent, and actual directory terminator to agree.
    /// Extra directory records, split archives and trailing bytes are not supported.
    public func validateMemoryDirectory(maximumEntries: UInt64, maximumCentralMetadata: UInt64 = 8 * 1024 * 1024,
                                        maximumLocalMetadata: UInt64 = 8 * 1024 * 1024,
                                        checkpoint: () throws -> Void) throws {
        guard let bytes = self.data,
              totalNumberOfEntriesInCentralDirectory <= maximumEntries,
              endOfCentralDirectoryRecord.numberOfDisk == 0,
              endOfCentralDirectoryRecord.numberOfDiskStart == 0,
              endOfCentralDirectoryRecord.totalNumberOfEntriesOnDisk == endOfCentralDirectoryRecord.totalNumberOfEntriesInCentralDirectory,
              bytes.suffix(endOfCentralDirectoryRecord.data.count) == endOfCentralDirectoryRecord.data
        else { throw ArchiveError.unreadableArchive }
        let eocdStart = UInt64(bytes.count - endOfCentralDirectoryRecord.data.count)
        var boundary = eocdStart
        if let zip = zip64EndOfCentralDirectory {
            let record = zip.record
            let locator = zip.locator
            let trailer = UInt64(ZIP64EndOfCentralDirectoryRecord.size + ZIP64EndOfCentralDirectoryLocator.size)
            guard eocdStart >= trailer, record.sizeOfZIP64EndOfCentralDirectoryRecord == 44,
                  record.numberOfDisk == 0, record.numberOfDiskStart == 0,
                  record.totalNumberOfEntriesOnDisk == record.totalNumberOfEntriesInCentralDirectory,
                  locator.totalNumberOfDisk == 1, locator.numberOfDiskWithZIP64EOCDRecordStart == 0,
                  locator.relativeOffsetOfZIP64EOCDRecord == eocdStart - trailer
            else { throw ArchiveError.unreadableArchive }
            boundary = eocdStart - trailer
        }
        let (end, overflow) = offsetToStartOfCentralDirectory.addingReportingOverflow(sizeOfCentralDirectory)
        guard !overflow, end == boundary else { throw ArchiveError.unreadableArchive }
        // Bound retained central and local metadata independently of compressed payload size.
        let metadataLimit: UInt64 = 8 * 1024 * 1024
        guard sizeOfCentralDirectory <= Swift.min(metadataLimit, maximumCentralMetadata) else { throw ArchiveError.unreadableArchive }
        var cursor = offsetToStartOfCentralDirectory
        var records: [CentralDirectoryStructure] = []
        var offsets = Set<UInt64>()
        for _ in 0..<totalNumberOfEntriesInCentralDirectory {
            try checkpoint()
            guard cursor <= end, end - cursor >= UInt64(CentralDirectoryStructure.size),
                  let record: CentralDirectoryStructure = Data.readStruct(from: archiveFile, at: cursor)
            else { throw ArchiveError.unreadableArchive }
            let length = UInt64(CentralDirectoryStructure.size) + UInt64(record.fileNameLength)
                + UInt64(record.extraFieldLength) + UInt64(record.fileCommentLength)
            let offset = record.effectiveRelativeOffsetOfLocalHeader
            guard length <= end - cursor, offset < offsetToStartOfCentralDirectory,
                  record.diskNumberStart == 0 ||
                    (record.diskNumberStart == .max && record.zip64ExtendedInformation?.diskNumberStart == 0),
                  record.validFields.isEmpty || record.zip64ExtendedInformation != nil,
                  offsets.insert(offset).inserted
            else { throw ArchiveError.unreadableArchive }
            records.append(record)
            cursor += length
        }
        guard cursor == end else { throw ArchiveError.unreadableArchive }

        // Validate in local-record order, independent of the central-directory ordering.
        // Each record must fit before the next local record (or the central directory).
        records.sort { $0.effectiveRelativeOffsetOfLocalHeader < $1.effectiveRelativeOffsetOfLocalHeader }
        var remainingMetadata = Swift.min(metadataLimit, maximumLocalMetadata)
        for index in records.indices {
            try checkpoint()
            let record = records[index]
            let offset = record.effectiveRelativeOffsetOfLocalHeader
            let next = index + 1 < records.count
                ? records[index + 1].effectiveRelativeOffsetOfLocalHeader : offsetToStartOfCentralDirectory
            guard offset < next, next - offset >= UInt64(LocalFileHeader.size),
                  let local: LocalFileHeader = Data.readStruct(from: archiveFile, at: offset)
            else { throw ArchiveError.unreadableArchive }
            let headerSize = UInt64(LocalFileHeader.size) + UInt64(local.fileNameLength) + UInt64(local.extraFieldLength)
            guard headerSize <= remainingMetadata, headerSize <= next - offset,
                  local.fileNameData == record.fileNameData,
                  local.compressionMethod == record.compressionMethod,
                  local.generalPurposeBitFlag == record.generalPurposeBitFlag,
                  record.effectiveCompressedSize <= next - offset - headerSize
            else { throw ArchiveError.unreadableArchive }
            remainingMetadata -= headerSize
            let dataEnd = offset + headerSize + record.effectiveCompressedSize
            if record.usesDataDescriptor {
                let available = next - dataEnd
                let normal: DataDescriptor? = Data.readStruct(from: archiveFile, at: dataEnd)
                let wide: ZIP64DataDescriptor? = record.isZIP64
                    ? Data.readStruct(from: archiveFile, at: dataEnd) : nil
                // Match the iterator's descriptor selection, including ZIP64 entries with ordinary-size descriptors.
                if let wide = wide, wide.matchesSizes(of: record) {
                    guard UInt64(wide.encodedSize) <= available,
                          record.crc32 == 0 || record.crc32 == wide.crc32
                    else { throw ArchiveError.unreadableArchive }
                } else if let normal = normal, normal.matchesSizes(of: record) {
                    guard UInt64(normal.encodedSize) <= available,
                          record.crc32 == 0 || record.crc32 == normal.crc32
                    else { throw ArchiveError.unreadableArchive }
                } else { throw ArchiveError.unreadableArchive }
            } else {
                let info = local.extraFields?.compactMap { $0 as? Entry.ZIP64ExtendedInformation }.first
                let compressed = local.compressedSize == .max ? info?.compressedSize : UInt64(local.compressedSize)
                let uncompressed = local.uncompressedSize == .max ? info?.uncompressedSize : UInt64(local.uncompressedSize)
                guard compressed == record.effectiveCompressedSize,
                      uncompressed == record.effectiveUncompressedSize, local.crc32 == record.crc32
                else { throw ArchiveError.unreadableArchive }
            }
        }
    }

    public func makeIterator() -> AnyIterator<Entry> {
        let totalNumberOfEntriesInCD = self.totalNumberOfEntriesInCentralDirectory
        var directoryIndex = self.offsetToStartOfCentralDirectory
        var index = 0
        return AnyIterator {
            guard index < totalNumberOfEntriesInCD else { return nil }
            guard let centralDirStruct: CentralDirectoryStructure = Data.readStruct(from: self.archiveFile,
                                                                                    at: directoryIndex) else {
                return nil
            }
            let offset = UInt64(centralDirStruct.effectiveRelativeOffsetOfLocalHeader)
            guard let localFileHeader: LocalFileHeader = Data.readStruct(from: self.archiveFile,
                                                                         at: offset) else { return nil }
            var dataDescriptor: DataDescriptor?
            var zip64DataDescriptor: ZIP64DataDescriptor?
            if centralDirStruct.usesDataDescriptor {
                let additionalSize = UInt64(localFileHeader.fileNameLength) + UInt64(localFileHeader.extraFieldLength)
                // The descriptor follows the file data, regardless of compression method.
                let dataSize = centralDirStruct.effectiveCompressedSize
                let dataPosition = offset + UInt64(LocalFileHeader.size) + additionalSize
                // `dataSize` can't be trusted. An overflowing position is unreadable and yields no descriptor.
                let (position, didOverflow) = dataPosition.addingReportingOverflow(dataSize)
                let descriptorPosition = didOverflow ? .max : position
                if centralDirStruct.isZIP64 {
                    zip64DataDescriptor = Data.readStruct(from: self.archiveFile, at: descriptorPosition)
                    // Neither the version nor ZIP64 extended information in the central directory say how
                    // the descriptor was written. An entry that only needs ZIP64 for its offset has a
                    // descriptor with 4 byte sizes. The sizes of the central directory tell them apart.
                    // If neither matches, the descriptor has 8 byte sizes only if the local file header
                    // has ZIP64 extended information.
                    if zip64DataDescriptor?.matchesSizes(of: centralDirStruct) != true,
                       let descriptor: DataDescriptor = Data.readStruct(from: self.archiveFile,
                                                                         at: descriptorPosition),
                       descriptor.matchesSizes(of: centralDirStruct)
                        || localFileHeader.hasZIP64ExtendedInformation == false {
                        (dataDescriptor, zip64DataDescriptor) = (descriptor, nil)
                    }
                } else {
                    dataDescriptor = Data.readStruct(from: self.archiveFile, at: descriptorPosition)
                }
            }
            defer {
                directoryIndex += UInt64(CentralDirectoryStructure.size)
                directoryIndex += UInt64(centralDirStruct.fileNameLength)
                directoryIndex += UInt64(centralDirStruct.extraFieldLength)
                directoryIndex += UInt64(centralDirStruct.fileCommentLength)
                index += 1
            }
            return Entry(centralDirectoryStructure: centralDirStruct, localFileHeader: localFileHeader,
                         dataDescriptor: dataDescriptor, zip64DataDescriptor: zip64DataDescriptor)
        }
    }

    /// Retrieve the ZIP `Entry` with the given `path` from the receiver.
    ///
    /// - Note: The ZIP file format specification does not enforce unique paths for entries.
    ///   Therefore an archive can contain multiple entries with the same path. This method
    ///   always returns the first `Entry` with the given `path`.
    ///
    /// Lookup uses the archive's explicit path encoding when one was supplied.
    ///
    /// - Parameter path: A relative file path identifying the corresponding `Entry`.
    /// - Returns: An `Entry` with the given `path`. Otherwise, `nil`.
    public subscript(path: String) -> Entry? {
        if let encoding = self.pathEncoding {
            return self.first { $0.path(using: encoding) == path }
        }
        return self.first { $0.path == path }
    }
}

extension Archive.EndOfCentralDirectoryRecord {

    var data: Data {
        var endOfCDSignature = self.endOfCentralDirectorySignature
        var numberOfDisk = self.numberOfDisk
        var numberOfDiskStart = self.numberOfDiskStart
        var totalNumberOfEntriesOnDisk = self.totalNumberOfEntriesOnDisk
        var totalNumberOfEntriesInCD = self.totalNumberOfEntriesInCentralDirectory
        var sizeOfCentralDirectory = self.sizeOfCentralDirectory
        var offsetToStartOfCD = self.offsetToStartOfCentralDirectory
        var zipFileCommentLength = self.zipFileCommentLength
        var data = Data()
        withUnsafePointer(to: &endOfCDSignature, { data.append(UnsafeBufferPointer(start: $0, count: 1))})
        withUnsafePointer(to: &numberOfDisk, { data.append(UnsafeBufferPointer(start: $0, count: 1))})
        withUnsafePointer(to: &numberOfDiskStart, { data.append(UnsafeBufferPointer(start: $0, count: 1))})
        withUnsafePointer(to: &totalNumberOfEntriesOnDisk, { data.append(UnsafeBufferPointer(start: $0, count: 1))})
        withUnsafePointer(to: &totalNumberOfEntriesInCD, { data.append(UnsafeBufferPointer(start: $0, count: 1))})
        withUnsafePointer(to: &sizeOfCentralDirectory, { data.append(UnsafeBufferPointer(start: $0, count: 1))})
        withUnsafePointer(to: &offsetToStartOfCD, { data.append(UnsafeBufferPointer(start: $0, count: 1))})
        withUnsafePointer(to: &zipFileCommentLength, { data.append(UnsafeBufferPointer(start: $0, count: 1))})
        data.append(self.zipFileCommentData)
        return data
    }

    init?(data: Data, additionalDataProvider provider: (Int) throws -> Data) {
        guard data.count == Archive.EndOfCentralDirectoryRecord.size else { return nil }
        guard data.scanValue(start: 0) == endOfCentralDirectorySignature else { return nil }
        self.numberOfDisk = data.scanValue(start: 4)
        self.numberOfDiskStart = data.scanValue(start: 6)
        self.totalNumberOfEntriesOnDisk = data.scanValue(start: 8)
        self.totalNumberOfEntriesInCentralDirectory = data.scanValue(start: 10)
        self.sizeOfCentralDirectory = data.scanValue(start: 12)
        self.offsetToStartOfCentralDirectory = data.scanValue(start: 16)
        self.zipFileCommentLength = data.scanValue(start: 20)
        guard let commentData = try? provider(Int(self.zipFileCommentLength)) else { return nil }
        guard commentData.count == Int(self.zipFileCommentLength) else { return nil }
        self.zipFileCommentData = commentData
    }

    init(record: Archive.EndOfCentralDirectoryRecord,
         numberOfEntriesOnDisk: UInt16,
         numberOfEntriesInCentralDirectory: UInt16,
         updatedSizeOfCentralDirectory: UInt32,
         startOfCentralDirectory: UInt32) {
        self.numberOfDisk = record.numberOfDisk
        self.numberOfDiskStart = record.numberOfDiskStart
        self.totalNumberOfEntriesOnDisk = numberOfEntriesOnDisk
        self.totalNumberOfEntriesInCentralDirectory = numberOfEntriesInCentralDirectory
        self.sizeOfCentralDirectory = updatedSizeOfCentralDirectory
        self.offsetToStartOfCentralDirectory = startOfCentralDirectory
        self.zipFileCommentLength = record.zipFileCommentLength
        self.zipFileCommentData = record.zipFileCommentData
    }
}
