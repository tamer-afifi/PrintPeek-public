import XCTest
import Foundation
import ZIPFoundation
@testable import PrintPeekCore

final class PrintMetadataTests: XCTestCase {
    private func archive(_ entries: [(String,String)]) throws -> Data {
        let archive = try Archive(accessMode:.create)
        for (path,text) in entries {
            let data = Data(text.utf8)
            try archive.addEntry(with:path,type:.file,uncompressedSize:Int64(data.count),compressionMethod:.deflate) { offset,count in
                let start = Int(offset)
                return data.subdata(in:start..<min(start+count,data.count))
            }
        }
        return try XCTUnwrap(archive.data)
    }
    private let fixture = """
    <config><plate><metadata key="index" value="2"/><metadata key="prediction" value="3600"/>
    <metadata key="weight" value="18.46"/><metadata key="printer_model_id" value="Bambu Lab X1 Carbon"/>
    <filament id="1" type="PLA" used_m="4.823" used_g="14.21"/>
    <filament id="2" type="PETG" used_m="1.432" used_g="4.25"/></plate>
    <plate><metadata key="index" value="1"/><metadata key="prediction" value="900"/></plate></config>
    """
    func testSeparatePlateEstimates() throws {
        let result = try PrintMetadataReader.readArchive(archive([("Metadata/slice_info.config",fixture)]))
        XCTAssertEqual(result.map(\.plate),[1,2])
        XCTAssertEqual(result[0].durationSeconds,900)
        XCTAssertNil(result[0].weightGrams)
        XCTAssertEqual(result[1].durationSeconds,3600)
        XCTAssertEqual(result[1].weightGrams,18.46)
        XCTAssertEqual(result[1].filaments.count,2)
        XCTAssertEqual(result[1].filaments[0].meters,4.823)
    }
    func testUnslicedDoesNotInventEstimates() throws {
        XCTAssertTrue(try PrintMetadataReader.readArchive(archive([("3D/3dmodel.model","ignored")])).isEmpty)
    }
    func testInvalidValuesRejected() throws {
        for bad in ["NaN","-1","1e100"] {
            let xml = fixture.replacingOccurrences(of:"3600",with:bad)
            XCTAssertThrowsError(try PrintMetadataReader.readArchive(archive([("Metadata/slice_info.config",xml)])))
        }
    }
    func testDuplicatePlateRejected() throws {
        let xml = fixture.replacingOccurrences(of:"key=\"index\" value=\"2\"",with:"key=\"index\" value=\"1\"")
        XCTAssertThrowsError(try PrintMetadataReader.readArchive(archive([("Metadata/slice_info.config",xml)])))
    }
    func testDocumentTypeRejected() throws {
        XCTAssertThrowsError(try PrintMetadataReader.readArchive(archive([("Metadata/slice_info.config","<!DOCTYPE config>"+fixture)])))
    }
    func testUnsupportedMetadataRoot() throws {
        XCTAssertThrowsError(try PrintMetadataReader.readArchive(archive([("Metadata/slice_info.config","<unrelated/>")])))
    }
    func testMetadataSizeLimit() throws {
        let large = String(repeating:" ",count:512*1024+1)
        XCTAssertThrowsError(try PrintMetadataReader.readArchive(archive([("Metadata/slice_info.config",large)])))
    }
    func testMetadataWithoutImage() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".gcode.3mf")
        defer { try? FileManager.default.removeItem(at:url) }
        try archive([("Metadata/slice_info.config",fixture)]).write(to:url)
        let result = try ProjectInspection.read(url)
        XCTAssertTrue(result.plates.isEmpty)
        XCTAssertEqual(result.metadata.count,2)
        XCTAssertFalse(result.metadataUnavailable)
    }
    func testMalformedOptionalMetadataReported() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".3mf")
        defer { try? FileManager.default.removeItem(at:url) }
        try archive([("Metadata/slice_info.config","not xml")]).write(to:url)
        let result = try ProjectInspection.read(url)
        XCTAssertTrue(result.metadataUnavailable)
    }
}
