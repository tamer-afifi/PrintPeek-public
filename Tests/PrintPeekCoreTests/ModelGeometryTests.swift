import XCTest
import Foundation
import ZIPFoundation
@testable import PrintPeekCore

final class ModelGeometryTests: XCTestCase {
    private let mesh = """
    <mesh><vertices><vertex x="0" y="0" z="0"/><vertex x="10" y="0" z="0"/><vertex x="0" y="20" z="5"/></vertices>
    <triangles><triangle v1="0" v2="1" v3="2"/></triangles></mesh>
    """
    private func model(_ resources: String, _ build: String, unit: String = "millimeter") -> String {
        "<model unit=\"\(unit)\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\" xmlns:p=\"http://schemas.microsoft.com/3dmanufacturing/production/2015/06\"><resources>\(resources)</resources><build>\(build)</build></model>"
    }
    private func archive(_ entries: [(String,String)]) throws -> Data {
        let archive = try Archive(accessMode: .create)
        for (path, text) in entries {
            let data = Data(text.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { offset,count in
                let start = Int(offset)
                return data.subdata(in: start..<min(start+count,data.count))
            }
        }
        return try XCTUnwrap(archive.data)
    }
    private func parse(_ root: String, extras: [(String,String)] = []) throws -> ModelGeometry {
        try GeometryReader.readArchive(archive([("3D/3dmodel.model",root)] + extras))
    }
    func testCoreMeshDimensionsAndTransform() throws {
        let root = model("<object id=\"1\">\(mesh)</object>", "<item objectid=\"1\" transform=\"1 0 0 0 1 0 0 0 1 5 6 7\"/>")
        let geometry = try parse(root)
        XCTAssertEqual(geometry.minimum, SIMD3(5,6,7))
        XCTAssertEqual(geometry.dimensions, SIMD3(10,20,5))
        XCTAssertEqual(geometry.triangleCount, 1)
    }
    func testBambuExternalPartAndColor() throws {
        let root = model("<object id=\"10\"><components><component objectid=\"2\" p:path=\"/3D/Objects/object_1.model\" transform=\"1 0 0 0 1 0 0 0 1 4 0 0\"/></components></object>", "<item objectid=\"10\" transform=\"1 0 0 0 1 0 0 0 1 0 8 0\"/>")
        let part = model("<object id=\"2\">\(mesh)</object>", "")
        let settings = "<config><object id=\"10\"><metadata key=\"extruder\" value=\"1\"/><part id=\"2\" subtype=\"normal_part\"><metadata key=\"extruder\" value=\"2\"/></part></object></config>"
        let geometry = try parse(root, extras: [("3D/Objects/object_1.model",part),
          ("Metadata/model_settings.config",settings), ("Metadata/project_settings.config","{\"filament_colour\":[\"#112233\",\"#FF0000\"]}")])
        XCTAssertEqual(geometry.meshes.first?.color, "#FF0000")
        XCTAssertEqual(geometry.minimum, SIMD3(4,8,0))
        XCTAssertEqual(geometry.dimensions, SIMD3(10,20,5))
    }
    func testUnitConversion() throws {
        let geometry = try parse(model("<object id=\"1\">\(mesh)</object>","<item objectid=\"1\"/>",unit:"centimeter"))
        XCTAssertEqual(geometry.dimensions, SIMD3(100,200,50))
    }
    func testInvalidIndexAndNonFiniteCoordinate() throws {
        for invalid in [mesh.replacingOccurrences(of: "v3=\"2\"", with: "v3=\"30\""),
                        mesh.replacingOccurrences(of: "x=\"10\"", with: "x=\"NaN\"")] {
            XCTAssertThrowsError(try parse(model("<object id=\"1\">\(invalid)</object>","<item objectid=\"1\"/>")))
        }
    }
    func testInternalReferencePolicy() throws {
        for path in ["../model.model","/3D/../model.model","https://example.com/b.model","/3D/%2e%2e/b.model"] {
            XCTAssertThrowsError(try GeometryReader.resolve(path,from:"3D/3dmodel.model"))
        }
        XCTAssertEqual(try GeometryReader.resolve("Objects/part.model",from:"3D/3dmodel.model"),"3D/Objects/part.model")
    }
    func testCycleRejected() throws {
        let root = model("<object id=\"1\"><components><component objectid=\"1\"/></components></object>","<item objectid=\"1\"/>")
        XCTAssertThrowsError(try parse(root))
    }
    func testUnsupportedNoBuildAndDuplicateObjects() throws {
        XCTAssertThrowsError(try parse(model("<object id=\"1\">\(mesh)</object>","")))
        XCTAssertThrowsError(try parse(model("<object id=\"1\">\(mesh)</object><object id=\"1\">\(mesh)</object>","<item objectid=\"1\"/>")))
    }
    func testUnprintableItemsOmitted() throws {
        let geometry = try parse(model("<object id=\"1\">\(mesh)</object>","<item objectid=\"1\" printable=\"false\"/><item objectid=\"1\"/>"))
        XCTAssertEqual(geometry.triangleCount,1)
    }
    func testUnsupportedDocumentTypeDeclaration() throws {
        let root = "<!DOCTYPE model>" + model("<object id=\"1\">\(mesh)</object>","<item objectid=\"1\"/>")
        XCTAssertThrowsError(try parse(root))
    }
    func testOversizedGeometryTransformRejected() throws {
        let root = model("<object id=\"1\">\(mesh)</object>","<item objectid=\"1\" transform=\"1 0 0 0 1 0 0 0 1 1e20 0 0\"/>")
        XCTAssertThrowsError(try parse(root))
    }
    func testJSONDepthBoundaryAndQuotedBrackets() throws {
        let root=model("<object id=\"1\">\(mesh)</object>","<item objectid=\"1\"/>")
        func settings(_ depth:Int)->String {
            "{\"note\":" + String(repeating:"[",count:depth) + "\"[[]]\"" + String(repeating:"]",count:depth) + "}"
        }
        XCTAssertEqual(try parse(root,extras:[("Metadata/project_settings.config",settings(31))]).triangleCount,1)
        XCTAssertThrowsError(try parse(root,extras:[("Metadata/project_settings.config",settings(32))]))
    }

    func testComponentDepthBudget() throws {
        func nested(_ count: Int) -> String {
            let references = (1..<count).map { "<object id=\"\($0)\"><components><component objectid=\"\($0+1)\"/></components></object>" }.joined()
            return model(references + "<object id=\"\(count)\">\(mesh)</object>", "<item objectid=\"1\"/>")
        }
        XCTAssertEqual(try parse(nested(8)).triangleCount, 1)
        XCTAssertThrowsError(try parse(nested(20))) {
            guard case GeometryError.limit = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
    }

    func testInternalObjectFilenameWithSpaces() throws {
        let root = model("<object id=\"10\"><components><component objectid=\"2\" p:path=\"/3D/Objects/object part.model\"/></components></object>", "<item objectid=\"10\"/>")
        let part = model("<object id=\"2\">\(mesh)</object>", "")
        XCTAssertEqual(try parse(root,extras:[("3D/Objects/object part.model",part)]).triangleCount,1)
        XCTAssertEqual(try GeometryReader.resolve("Objects/object part.model",from:"3D/3dmodel.model"),"3D/Objects/object part.model")
        for path in ["/3D/../object part.model","/3D/%2e%2e/object part.model","/3D/ /object.model","/3D/ object.model","/3D/object.model "] {
            XCTAssertThrowsError(try GeometryReader.resolve(path,from:"3D/3dmodel.model"))
        }
    }
}
