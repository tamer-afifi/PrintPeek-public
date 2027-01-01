import XCTest
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation
@testable import PrintPeekCore

final class ProjectPreviewTests: XCTestCase {
    private func png(width: Int = 8, height: Int = 8) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0, green: 0.5, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
    private func archive(_ entries: [(String, Data)]) throws -> Data {
        let archive = try Archive(accessMode: .create)
        for (path, data) in entries {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count),
                                 compressionMethod: .deflate) { offset, count in
                let start = Int(offset)
                return data.subdata(in: start..<min(start + count, data.count))
            }
        }
        return try XCTUnwrap(archive.data)
    }
    func testBambuPlatesSortedNumerically() throws {
        let image = try png()
        let data = try archive([("Metadata/plate_10.png", image), ("Metadata/plate_2.png", image),
                                ("Metadata/plate_2_small.png", image), ("Metadata/plate_1.gcode", Data("ignored".utf8))])
        XCTAssertEqual(try ProjectPreview.readArchive(data).compactMap(\.plate), [2, 10])
        XCTAssertEqual(try ProjectPreview.readArchive(data, firstOnly: true).compactMap(\.plate), [2])
    }
    func testStandardThumbnail() throws {
        let data = try archive([("Metadata/thumbnail.png", try png())])
        let result = try ProjectPreview.readArchive(data)
        XCTAssertEqual(result.count, 1)
        XCTAssertNil(result.first?.plate)
    }
    func testMissingPreviewAndInvalidArchive() throws {
        XCTAssertThrowsError(try ProjectPreview.readArchive(archive([("3D/3dmodel.model", Data("ignored".utf8))])))
        XCTAssertThrowsError(try ProjectPreview.readArchive(Data("invalid".utf8)))
    }
    func testPathMatchingIsStrict() {
        for path in ["Metadata/plate_0.png", "Metadata/plate_01.png", "../Metadata/plate_1.png",
                     "Metadata/plate_1_small.png", "Metadata/plate_1.PNG", "Metadata/plate_99999.png"] {
            XCTAssertNil(ProjectPreview.plateNumber(path))
        }
        XCTAssertEqual(ProjectPreview.plateNumber("Metadata/plate_12.png"), 12)
    }
    func testInvalidImageRejected() throws {
        XCTAssertThrowsError(try ProjectPreview.readArchive(archive([("Metadata/plate_1.png", Data("invalid".utf8))])))
    }
    func testPlateLimit() throws {
        let image = try png()
        XCTAssertThrowsError(try ProjectPreview.readArchive(archive((1...17).map { ("Metadata/plate_\($0).png", image) })))
    }
    func testDecodedPixelBudget() throws {
        let data = try png()
        var remaining = 64
        let image = try ProjectPreview.decodePNG(data, remainingPixels: &remaining, maxEdge: 8)
        XCTAssertEqual(image.width, 8)
        XCTAssertEqual(remaining, 0)
        XCTAssertThrowsError(try ProjectPreview.decodePNG(data, remainingPixels: &remaining, maxEdge: 8))
    }
    func testSlicedProjectFilename() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gcode.3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        try archive([("Metadata/plate_1.png", try png())]).write(to: url)
        XCTAssertEqual(try ProjectPreview.read(url).first?.plate, 1)
    }

    func testAggregateDecodedPixelBudgetAndOutputEdge() throws {
        let image = try png(width: 3000, height: 3000)
        let entries = (1...4).map { ("Metadata/plate_\($0).png", image) }
        let valid = try ProjectPreview.readArchive(archive(Array(entries.prefix(3))))
        XCTAssertEqual(valid.count, 3)
        XCTAssertTrue(valid.allSatisfy { $0.image.width <= 800 && $0.image.height <= 800 })
        XCTAssertThrowsError(try ProjectPreview.readArchive(archive(entries))) {
            XCTAssertEqual($0 as? PreviewError, .limit)
        }
        let first = try XCTUnwrap(ProjectPreview.readArchive(archive(entries), firstOnly: true).first)
        XCTAssertLessThanOrEqual(first.image.width, 512)
        XCTAssertLessThanOrEqual(first.image.height, 512)
    }

    func testSourceImageDimensionLimit() throws {
        var remaining = 32_000_000
        let oversized = try png(width: 4097, height: 1)
        XCTAssertThrowsError(try ProjectPreview.decodePNG(oversized, remainingPixels: &remaining, maxEdge: 800)) {
            XCTAssertEqual($0 as? PreviewError, .invalidImage)
        }
        XCTAssertEqual(remaining, 32_000_000)
    }
}
