import XCTest
import Foundation
@testable import PrintPeekCore

final class STLReaderTests: XCTestCase {
    private let ascii = """
    solid test
    facet normal 0 0 1
      outer loop
        vertex 0 0 0
        vertex 10 0 0
        vertex 0 20 5
      endloop
    endfacet
    endsolid test
    """
    private func binary(_ values: [Float] = [0,0,0,10,0,0,0,20,5]) -> Data {
        var data = Data(repeating: 0, count: 80)
        data.replaceSubrange(0..<5,with:Data("solid".utf8))
        func append(_ value: UInt32) {
            for shift in [0,8,16,24] { data.append(UInt8(truncatingIfNeeded: value >> shift)) }
        }
        append(1)
        for _ in 0..<3 { append(0) }
        for value in values { append(value.bitPattern) }
        data.append(contentsOf:[0,0])
        return data
    }
    func testASCII() throws {
        let model = try STLReader.parse(Data(ascii.utf8))
        XCTAssertEqual(model.triangleCount,1)
        XCTAssertEqual(model.dimensions,SIMD3(10,20,5))
    }
    func testBinaryWithSolidHeader() throws {
        let model = try STLReader.parse(binary())
        XCTAssertEqual(model.dimensions,SIMD3(10,20,5))
    }
    func testTruncatedBinaryRejected() {
        XCTAssertThrowsError(try STLReader.parse(binary().dropLast()))
    }
    func testNonFiniteCoordinateRejected() {
        XCTAssertThrowsError(try STLReader.parse(binary([0,0,0,10,0,0,0,Float.nan,5])))
        XCTAssertThrowsError(try STLReader.parse(Data(ascii.replacingOccurrences(of:"10 0 0",with:"nan 0 0").utf8)))
    }
    func testIncompleteFacetAndExtraTextRejected() {
        for text in [ascii.replacingOccurrences(of:"endfacet",with:""),ascii+"\nother",ascii.replacingOccurrences(of:"vertex 0 20 5",with:"")] {
            XCTAssertThrowsError(try STLReader.parse(Data(text.utf8)))
        }
    }
    func testNonRegularSourceRejected() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".stl")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:folder) }
        XCTAssertThrowsError(try STLReader.read(folder))
    }
    func testReadSTLThroughGeometryReader() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".stl")
        defer { try? FileManager.default.removeItem(at:url) }
        try binary().write(to:url)
        XCTAssertEqual(try GeometryReader.read(url).triangleCount,1)
    }
}
