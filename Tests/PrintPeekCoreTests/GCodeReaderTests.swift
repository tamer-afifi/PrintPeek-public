import XCTest
import Foundation
import ZIPFoundation
@testable import PrintPeekCore

final class GCodeReaderTests: XCTestCase {
    private func parse(_ source:String) throws -> Toolpath { try GCodeReader.parse(Data(source.utf8)) }
    private let first = """
    G90
    M83
    G1 X0 Y0 Z0.2
    G1 X10 Y0 E1
    G0 X10 Y10
    G1 X0 Y10 E1
    """
    func testExtrusionOnlyAndLayers() throws {
        let path=try parse(first+"\nG1 Z0.4\nG1 X0 Y0 E1")
        XCTAssertEqual(path.layers.count,2)
        XCTAssertEqual(path.layers[0].height,0.2,accuracy:0.00001)
        XCTAssertEqual(path.layers[0].segments.count,2)
        XCTAssertEqual(path.layers[1].segments.count,1)
        XCTAssertEqual(path.segmentCount,3)
    }
    func testAbsoluteExtrusionAndReset() throws {
        let path=try parse("G90\nM82\nG92 E0\nG1 X0 Y0 Z0.2\nG1 X10 E1\nG1 X20 E1\nG92 E0\nG1 X30 E1")
        XCTAssertEqual(path.segmentCount,2)
        XCTAssertEqual(path.maximum.x,30)
    }
    func testRetractionAndPrimeNotDrawn() throws {
        let path=try parse("G90\nM83\nG1 X0 Y0 Z0.3\nG1 X10 E1\nG1 E-1\nG1 X20 E1\nG1 X30 E1")
        XCTAssertEqual(path.segmentCount,2)
    }
    func testRelativeXYZAndInches() throws {
        let path=try parse("G20\nG90\nG1 X0 Y0 Z0.01\nG91\nM83\nG1 X1 E0.1")
        XCTAssertEqual(path.maximum.x,25.4,accuracy:0.00001)
    }
    func testCompactWordsAndXYArc() throws {
        let path=try parse("G90\nM83\nG1X0Y0Z0.2\nG3X10Y0I5J0E2")
        XCTAssertGreaterThan(path.segmentCount,2)
        XCTAssertEqual(path.maximum.x,10,accuracy:0.00001)
        XCTAssertEqual(path.layers.first?.segments.last?.end.y,0)
    }
    func testUnsupportedArcIsNotInvented() throws {
        let path=try parse(first+"\nG2 X0 Y0 R5 E2\nG1 X1 Y0 E1")
        XCTAssertEqual(path.segmentCount,3)
        XCTAssertGreaterThan(path.omittedMoves,0)
    }
    func testUnknownLocationNoFabricatedStart() throws {
        let path=try parse("G90\nM83\nG1 X3 E1\nG1 Y0 Z0.2 E1\nG1 X10 E1")
        XCTAssertEqual(path.segmentCount,1)
        XCTAssertEqual(path.minimum.x,3)
    }
    func testNoDepositionRejected() {
        XCTAssertThrowsError(try parse("G90\nG1 X0 Y0 Z0.2\nG0 X5 Y5\nM104 S200"))
    }
    func testBoundsAndLineLimit() {
        XCTAssertThrowsError(try parse("G90\nM83\nG1 X0 Y0 Z0.2\nG1 X100001 E1"))
        XCTAssertThrowsError(try parse(";"+String(repeating:"x",count:65537)))
    }
    func testStrictPlatePath() {
        XCTAssertEqual(GCodeReader.plateID("Metadata/plate_10.gcode"),10)
        XCTAssertNil(GCodeReader.plateID("Metadata/plate_01.gcode"))
        XCTAssertNil(GCodeReader.plateID("../Metadata/plate_1.gcode"))
    }
    func testArchivePlateSelection() throws {
        let archive=try Archive(accessMode:.create)
        for (name,source) in [("Metadata/plate_2.gcode",first),("Metadata/plate_4.gcode",first+"\nG1 X0 Y0 E1")] {
            let bytes=Data(source.utf8)
            try archive.addEntry(with:name,type:.file,uncompressedSize:Int64(bytes.count),compressionMethod:.deflate) { offset,count in
                let start=Int(offset)
                return bytes.subdata(in:start..<min(start+count,bytes.count))
            }
        }
        let data=try XCTUnwrap(archive.data)
        XCTAssertEqual(try GCodeReader.readArchive(data,plate:2).segmentCount,2)
        XCTAssertEqual(try GCodeReader.readArchive(data,plate:4).segmentCount,3)
        XCTAssertThrowsError(try GCodeReader.readArchive(data,plate:1))
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".gcode.3mf")
        defer { try? FileManager.default.removeItem(at:url) }
        try data.write(to:url)
        XCTAssertEqual(try ProjectInspection.read(url).toolpathPlates,[2,4])
    }
    func testStandaloneAndSymlinkRejected() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:folder) }
        let file=folder.appendingPathComponent("model.gcode"),link=folder.appendingPathComponent("link.gcode")
        try Data(first.utf8).write(to:file)
        XCTAssertEqual(try GCodeReader.read(file).segmentCount,2)
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
        XCTAssertThrowsError(try GCodeReader.read(link))
    }

    func testToolpathPlateLimitAndOptionalStatus() throws {
        let archive = try Archive(accessMode: .create)
        let data = Data(first.utf8)
        for plate in 1...17 {
            try archive.addEntry(with: "Metadata/plate_\(plate).gcode", type: .file,
                                 uncompressedSize: Int64(data.count), compressionMethod: .deflate) { offset, count in
                let start = Int(offset)
                return data.subdata(in: start..<min(start + count, data.count))
            }
            if plate == 16 {
                let snapshot = try Archive(data: XCTUnwrap(archive.data), accessMode: .read)
                XCTAssertEqual(try GCodeReader.entries(snapshot).count, 16)
            }
        }
        let inspection = try ProjectInspection.inspect(XCTUnwrap(archive.data))
        XCTAssertTrue(inspection.toolpathsUnavailable)
        XCTAssertTrue(inspection.toolpathPlates.isEmpty)
        XCTAssertFalse(inspection.imagesUnavailable)
        XCTAssertFalse(inspection.metadataUnavailable)
    }

    func testToolpathLayerBudget() throws {
        let start = "G90\nM83\nG1 X0 Y0 Z0\n"
        func moves(_ layers: Int) -> String {
            (1...layers).map { "G1 X\($0 % 2) Z\($0) E1" }.joined(separator: "\n")
        }
        XCTAssertEqual(try parse(start + moves(4096)).layers.count, 4096)
        XCTAssertThrowsError(try parse(start + moves(4097))) {
            guard case ToolpathError.limit = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
    }
}
