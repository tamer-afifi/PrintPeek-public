import XCTest
import Foundation
import CoreGraphics
import ZIPFoundation
@testable import PrintPeekCore

final class AcceptancePreviewTests: XCTestCase {
    private func archive(_ xml: String, additional: [String:String] = [:], compress: Bool = false) throws -> Data {
        let archive = try Archive(accessMode: .create, pathEncoding: nil)
        let data = Data(xml.utf8)
        try archive.addEntry(with: "3D/3dmodel.model", type: .file, uncompressedSize: Int64(data.count), compressionMethod: compress ? .deflate : .none) { offset, count in
            let start = Int(offset)
            return data.subdata(in: start..<min(start+count,data.count))
        }
        for (path, value) in additional {
            let bytes = Data(value.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: compress ? .deflate : .none) { offset, count in
                let start = Int(offset)
                return bytes.subdata(in: start..<min(start+count,bytes.count))
            }
        }
        return try XCTUnwrap(archive.data)
    }

    func testGeometryWithoutEmbeddedPreview() throws {
        let xml = """
        <model unit="millimeter" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02"><resources><object id="1" type="model"><mesh><vertices><vertex x="0" y="0" z="0"/><vertex x="10" y="0" z="0"/><vertex x="0" y="10" z="2"/></vertices><triangles><triangle v1="0" v2="1" v3="2"/></triangles></mesh></object></resources><build><item objectid="1"/></build></model>
        """
        let bytes = try archive(xml)
        XCTAssertThrowsError(try ProjectPreview.readArchive(bytes, firstOnly: true)) { XCTAssertEqual($0 as? PreviewError, .unsupported) }
        let geometry = try GeometryReader.readArchive(bytes, thumbnail: true)
        let image = try MeshThumbnail.render(geometry, edge: 128)
        XCTAssertEqual(image.width, 128)
        XCTAssertEqual(image.height, 128)
        XCTAssertEqual(geometry.triangleCount, 1)
        XCTAssertThrowsError(try MeshThumbnail.render(geometry, edge: 513))
        XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds: 0) { try MeshThumbnail.render(geometry, edge: 128) })
    }

    func testAutomaticGeometryPayloadLimit() throws {
        let limit = 4 * 1024 * 1024
        let prefix = String(repeating: " ", count: limit - instances.utf8.count)
        XCTAssertEqual(try GeometryReader.readArchive(archive(prefix + instances), thumbnail: true).triangleCount, 2)
        XCTAssertThrowsError(try GeometryReader.readArchive(archive(" " + prefix + instances), thumbnail: true)) { XCTAssertEqual($0 as? GeometryError, .limit) }
    }

    private let instances = """
    <model unit="millimeter"><resources><object id="1" type="model"><mesh><vertices><vertex x="0" y="0" z="0"/><vertex x="10" y="0" z="0"/><vertex x="0" y="10" z="2"/></vertices><triangles><triangle v1="0" v2="1" v3="2"/></triangles></mesh></object></resources><build><item objectid="1"/><item objectid="1" transform="1 0 0 0 1 0 0 0 1 100 0 0"/></build></model>
    """
    private func plate(_ id: Int, _ instance: Int) -> String {
        """
        <plate><metadata key="plater_id" value="\(id)"/><model_instance><metadata key="object_id" value="1"/><metadata key="instance_id" value="\(instance)"/></model_instance></plate>
        """
    }

    func testSelectedPlateUsesInstanceOrdinalAndPreservesWholeProject() throws {
        let bytes = try archive(instances, additional: ["Metadata/model_settings.config":"<config>"+plate(1,0)+plate(2,1)+"</config>"])
        let all = try GeometryReader.readArchive(bytes)
        let first = try GeometryReader.readArchive(bytes, plate: 1)
        let second = try GeometryReader.readArchive(bytes, plate: 2)
        XCTAssertEqual(all.triangleCount, 2)
        XCTAssertEqual(first.triangleCount, 1)
        XCTAssertEqual(second.triangleCount, 1)
        XCTAssertEqual(first.minimum.x, 0, accuracy: 0.001)
        XCTAssertEqual(second.minimum.x, 100, accuracy: 0.001)
        XCTAssertEqual(second.dimensions.x, 10, accuracy: 0.001)
        XCTAssertThrowsError(try GeometryReader.readArchive(bytes, plate: 3))
    }

    func testAmbiguousAndUnknownPlateMappingsDoNotGuess() throws {
        for config in ["<config>"+plate(1,0)+plate(2,0)+"</config>",
                       "<config>"+plate(1,0)+plate(1,1)+"</config>"] {
            let bytes = try archive(instances, additional: ["Metadata/model_settings.config":config])
            XCTAssertThrowsError(try GeometryReader.readArchive(bytes, plate: 1))
            XCTAssertEqual(try GeometryReader.readArchive(bytes).triangleCount, 2)
        }
        XCTAssertThrowsError(try GeometryReader.readArchive(archive(instances), plate: 1))
        let stale = try archive(instances, additional:["Metadata/model_settings.config":"<config>"+plate(1,0)+plate(2,2)+"</config>"])
        XCTAssertEqual(try GeometryReader.readArchive(stale, plate:1).triangleCount,1)
        XCTAssertThrowsError(try GeometryReader.readArchive(stale, plate:2))
        let mixed = try archive(instances, additional:["Metadata/model_settings.config":"<config>" + plate(1,0).replacingOccurrences(of:"</plate>",with:"<model_instance><metadata key=\"object_id\" value=\"1\"/><metadata key=\"instance_id\" value=\"9\"/></model_instance></plate>") + plate(2,1) + "</config>"])
        XCTAssertThrowsError(try GeometryReader.readArchive(mixed, plate:1))
        XCTAssertEqual(try GeometryReader.readArchive(mixed, plate:2).triangleCount,1)
    }

    func testFilamentColorsAreValidatedAndPlateScoped() throws {
        let info = """
        <config><plate><metadata key="index" value="1"/><filament id="1" color="#ff0000" type="PLA"/><filament id="2" color="invalid"/></plate><plate><metadata key="index" value="2"/><filament id="1" color="#00FF00"/></plate></config>
        """
        let bytes = try archive(instances, additional:["Metadata/slice_info.config":info])
        let result = try PrintMetadataReader.readArchive(bytes)
        XCTAssertEqual(result[0].toolColors, [0:"#FF0000"])
        XCTAssertEqual(result[1].toolColors, [0:"#00FF00"])
        XCTAssertNil(FilamentColor.validated("#12345G"))
        XCTAssertNil(FilamentColor.validated("#12345678"))
    }

    func testToolpathColorChangesRasterAndInvalidColorUsesFallback() throws {
        let path = try GCodeReader.parse(Data("G90\nM83\nG1 X0 Y0 Z0.2\nG1 X10 Y10 E1\n".utf8))
        func pixels(_ colors: [Int:String]) throws -> Data {
            let image = try ToolpathRasterizer.render(path,layer:0,cumulative:false,width:64,height:64,toolColors:colors)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        XCTAssertNotEqual(try pixels([0:"#FF0000"]), try pixels([0:"#00FF00"]))
        XCTAssertEqual(try pixels([0:"invalid"]), try pixels([:]))
        XCTAssertEqual(try pixels([1:"#FF0000"]), try pixels([:]))
        let alternate = try GCodeReader.parse(Data("G90\nM83\nT1\nG1 X0 Y0 Z0.2\nG1 X10 Y10 E1\n".utf8))
        let other = try ToolpathRasterizer.render(alternate,layer:0,cumulative:false,width:64,height:64)
        XCTAssertNotEqual(try pixels([:]),try XCTUnwrap(other.dataProvider?.data) as Data)
        var palette = Set<Data>()
        for tool in 0..<8 {
            let p = try GCodeReader.parse(Data("G90\nM83\nT\(tool)\nG1 X0 Y0 Z0.2\nG1 X10 Y10 E1\n".utf8))
            let image = try ToolpathRasterizer.render(p,layer:0,cumulative:false,width:64,height:64)
            palette.insert(try XCTUnwrap(image.dataProvider?.data) as Data)
        }
        XCTAssertEqual(palette.count,8)
    }

    func testThumbnailCropRetainsContentAndUniformImage() throws {
        let context = try XCTUnwrap(CGContext(data:nil,width:100,height:100,bitsPerComponent:8,bytesPerRow:400,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red:1,green:1,blue:1,alpha:1)
        context.fill(CGRect(x:0,y:0,width:100,height:100))
        let uniform = try XCTUnwrap(context.makeImage())
        XCTAssertEqual(try ThumbnailCrop.trim(uniform).width, 100)
        context.setFillColor(red:0.5,green:0,blue:0,alpha:1)
        context.fill(CGRect(x:10,y:20,width:20,height:30))
        let image = try XCTUnwrap(context.makeImage())
        let crop = try ThumbnailCrop.trim(image)
        XCTAssertEqual(crop.width, 32)
        XCTAssertEqual(crop.height, 36)
        XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds:0) { try ThumbnailCrop.trim(image) })
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        let w = image.width, h = image.height
        let ctx = try XCTUnwrap(CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        return Array(UnsafeBufferPointer(start:try XCTUnwrap(ctx.data).assumingMemoryBound(to:UInt8.self),count:w*h*4))
    }
    func testGeneratedThumbnailOrientationAndColor() throws {
        let red = ModelMesh(vertices:[SIMD3(8,0,0),SIMD3(10,0,0),SIMD3(8,2,0)],indices:[0,1,2],color:"#FF0000")
        let blue = ModelMesh(vertices:[SIMD3(0,8,0),SIMD3(2,8,0),SIMD3(0,10,0)],indices:[0,1,2],color:"#0000FF")
        let model = ModelGeometry(meshes:[red,blue],minimum:SIMD3(0,0,0),maximum:SIMD3(10,10,0))
        let image = try MeshThumbnail.render(model,edge:128)
        let bytes = try rgba(image)
        var reds = [Int](), blues = [Int]()
        for i in stride(from:0,to:bytes.count,by:4) {
            if bytes[i] > 80 && bytes[i+2] < 20 { reds.append((i/4)%128) }
            if bytes[i+2] > 80 && bytes[i] < 20 { blues.append((i/4)%128) }
        }
        XCTAssertGreaterThan(reds.count,20); XCTAssertGreaterThan(blues.count,20)
        XCTAssertLessThan(reds.max() ?? 128, blues.min() ?? 0)
    }
    func testGeneratedThumbnailDepthAndTriangleLimit() throws {
        let near = ModelMesh(vertices:[SIMD3(2,2,2),SIMD3(4,2,2),SIMD3(2,4,2)],indices:[0,1,2],color:"#FF0000")
        let far = ModelMesh(vertices:[SIMD3(0,0,0),SIMD3(2,0,0),SIMD3(0,2,0)],indices:[0,1,2],color:"#0000FF")
        let model = ModelGeometry(meshes:[near,far],minimum:SIMD3(0,0,0),maximum:SIMD3(4,4,2))
        let pixels = try rgba(MeshThumbnail.render(model,edge:128))
        XCTAssertTrue(stride(from:0,to:pixels.count,by:4).contains { pixels[$0]>80 && pixels[$0+2]<20 })
        XCTAssertFalse(stride(from:0,to:pixels.count,by:4).contains { pixels[$0+2]>80 && pixels[$0]<20 })
        let excess = ModelMesh(vertices:near.vertices,indices:Array(repeating:[Int32(0),1,2],count:25_001).flatMap{$0},color:nil)
        XCTAssertThrowsError(try MeshThumbnail.render(ModelGeometry(meshes:[excess],minimum:model.minimum,maximum:model.maximum),edge:32)) { XCTAssertEqual($0 as? GeometryError,.limit) }
    }
    func testCumulativeLayerOrderAndZoom() throws {
        let lower = ToolpathSegment(start:SIMD3(0,0,0.2),end:SIMD3(10,0,0.2),tool:1)
        let upper = ToolpathSegment(start:SIMD3(0,0,0.4),end:SIMD3(10,0,0.4),tool:0)
        let path = Toolpath(layers:[ToolpathLayer(height:0.2,segments:[lower]),ToolpathLayer(height:0.4,segments:[upper])],minimum:lower.start,maximum:upper.end,omittedMoves:0)
        let colors = [0:"#FFFFFF",1:"#FF0000"]
        let top = try rgba(ToolpathRasterizer.render(path,layer:1,cumulative:false,width:128,height:129,toolColors:colors))
        let cumulative = try rgba(ToolpathRasterizer.render(path,layer:1,cumulative:true,width:128,height:129,toolColors:colors))
        let midpoint = (64*128+64)*4
        XCTAssertEqual(Array(top[midpoint..<midpoint+4]),Array(cumulative[midpoint..<midpoint+4]))
        XCTAssertGreaterThan(cumulative[midpoint+1],160)
        XCTAssertTrue(stride(from:0,to:top.count,by:4).contains { top[$0]>160 && top[$0+1]>160 && top[$0+2]>160 })
        let zoomed = try rgba(ToolpathRasterizer.render(path,layer:1,cumulative:false,width:128,height:129,toolColors:colors,zoom:2))
        XCTAssertNotEqual(top,zoomed)
        let invalid = Toolpath(layers:[ToolpathLayer(height:0.2,segments:[ToolpathSegment(start:lower.start,end:lower.end,tool:64)])],minimum:lower.start,maximum:lower.end,omittedMoves:0)
        XCTAssertThrowsError(try ToolpathRasterizer.render(invalid,layer:0,cumulative:false,width:64,height:64)) { XCTAssertEqual($0 as? ToolpathError,.limit) }
    }
    func testThumbnailLanesAreIndependent() throws {
        let work = ThumbnailWork()
        let active = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0), done = DispatchSemaphore(value:0)
        DispatchQueue.global().async {
            defer { done.signal() }
            _ = try? work.fallback { active.signal(); _ = release.wait(timeout:.now()+2) }
        }
        XCTAssertEqual(active.wait(timeout:.now()+2),.success)
        defer { release.signal(); _ = done.wait(timeout:.now()+3) }
        XCTAssertEqual(try work.embedded { 42 },42)
        XCTAssertThrowsError(try work.fallback { 7 }) { XCTAssertEqual($0 as? PreviewError,.busy) }
    }
    func testViewportAndStatusCalculations() {
        XCTAssertEqual(PreviewInteraction.scrollFactor(0,precise:true),1)
        XCTAssertGreaterThan(PreviewInteraction.scrollFactor(1,precise:true),1)
        XCTAssertLessThan(PreviewInteraction.scrollFactor(-1,precise:true),1)
        XCTAssertLessThan(PreviewInteraction.scrollFactor(1,precise:true),PreviewInteraction.scrollFactor(10,precise:true))
        let (zoom, offset) = PreviewInteraction.zoom(2,factor:2,offset:CGPoint(x:10,y:-20))
        XCTAssertEqual(zoom,4); XCTAssertEqual(offset,CGPoint(x:20,y:-40))
        XCTAssertEqual(PreviewInteraction.fit(projectedWidth:2,projectedHeight:1,aspect:0.5),2.32,accuracy:0.001)
        XCTAssertEqual(PreviewInteraction.time(20),"< 1 min")
        XCTAssertTrue(PreviewInteraction.status("Generated",toolpathsUnavailable:true,failure:"3D unavailable").contains("Toolpaths unavailable"))
        XCTAssertTrue(PreviewInteraction.status("Generated",toolpathsUnavailable:true,failure:"3D unavailable").contains("3D unavailable"))
    }
    func testProcessingInstructionsRejectedBeforeNativeParser() throws {
        for data in ["<model><??></model>","<model><? ?></model>","<model><?1bad?></model>","<model><?name?></model>","<model><?name   ?></model>"] {
            XCTAssertThrowsError(try BoundedXML.preflight(Data(data.utf8))) { XCTAssertEqual($0 as? GeometryError,.invalid) }
            XCTAssertThrowsError(try BoundedXML().parse(Data(data.utf8))) { XCTAssertEqual($0 as? GeometryError,.invalid) }
        }
        try BoundedXML().parse(Data("<root><?other value?></root>".utf8))
        XCTAssertEqual(try GeometryReader.readArchive(archive("<?xml version=\"1.0\"?>" + instances)).triangleCount,2)
    }
    func testNonPrintableInstancesCountWithoutRendering() throws {
        let xml = instances.replacingOccurrences(of:"<item objectid=\"1\"/>",with:"<item objectid=\"1\" printable=\"false\"/>")
        let config = "<config>"+plate(1,0)+plate(2,1)+"</config>"
        let bytes = try archive(xml,additional:["Metadata/model_settings.config":config])
        XCTAssertEqual(try GeometryReader.readArchive(bytes).triangleCount,1)
        XCTAssertEqual(try GeometryReader.readArchive(bytes,plate:2).minimum.x,100)
        XCTAssertThrowsError(try GeometryReader.readArchive(bytes,plate:1))
    }
    func testPlateMapMoreThanSixteenAndBounded() throws {
        let extra = (3...20).map{plate($0,$0)}.joined()
        let bytes = try archive(instances,additional:["Metadata/model_settings.config":"<config>"+plate(1,0)+plate(2,1)+extra+"</config>"])
        XCTAssertEqual(try GeometryReader.readArchive(bytes,plate:2).minimum.x,100)
        XCTAssertThrowsError(try GeometryReader.readArchive(bytes,plate:20))
    }
    func testCropPreservesOffCenterPixelsAndCornerChecks() throws {
        let ctx = try XCTUnwrap(CGContext(data:nil,width:100,height:100,bitsPerComponent:8,bytesPerRow:400,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red:1,green:1,blue:1,alpha:1);ctx.fill(CGRect(x:0,y:0,width:100,height:100))
        ctx.setFillColor(red:1,green:0,blue:0,alpha:1);ctx.fill(CGRect(x:10,y:10,width:15,height:10))
        ctx.setFillColor(red:0.99,green:1,blue:1,alpha:1);ctx.fill(CGRect(x:80,y:50,width:1,height:1))
        let original = try rgba(XCTUnwrap(ctx.makeImage()))
        let cropped = try rgba(ThumbnailCrop.trim(XCTUnwrap(ctx.makeImage())))
        func nonWhite(_ b:[UInt8])->[[UInt8]] { stride(from:0,to:b.count,by:4).map { Array(b[$0..<$0+4]) }.filter { $0 != [255,255,255,255] } }
        XCTAssertEqual(nonWhite(cropped),nonWhite(original))
        ctx.setFillColor(red:0,green:0,blue:0,alpha:1);ctx.fill(CGRect(x:0,y:0,width:1,height:1))
        XCTAssertEqual(try ThumbnailCrop.trim(XCTUnwrap(ctx.makeImage())).width,100)
    }

    func testPartiallyTransparentCropRetainsOriginal() throws {
        let ctx = try XCTUnwrap(CGContext(data:nil,width:100,height:100,bitsPerComponent:8,bytesPerRow:400,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red:0.5,green:0.5,blue:0.5,alpha:0.5)
        ctx.fill(CGRect(x:0,y:0,width:100,height:100))
        ctx.setFillColor(red:1,green:0,blue:0,alpha:1)
        ctx.fill(CGRect(x:30,y:30,width:20,height:20))
        let original = try XCTUnwrap(ctx.makeImage())
        let result = try ThumbnailCrop.trim(original)
        XCTAssertEqual(result.width,100)
        XCTAssertEqual(result.height,100)
        XCTAssertEqual(try rgba(result),try rgba(original))
    }

    func testAutomaticVertexAndTriangleLimits() throws {
        func model(vertices:Int,triangles:Int) -> String {
            "<model><resources><object id=\"1\" type=\"model\"><mesh><vertices>" +
            "<vertex x=\"0\" y=\"0\" z=\"0\"/><vertex x=\"1\" y=\"0\" z=\"0\"/><vertex x=\"0\" y=\"1\" z=\"0\"/>" +
            String(repeating:"<vertex x=\"0\" y=\"0\" z=\"0\"/>",count:vertices-3) +
            "</vertices><triangles>" + String(repeating:"<triangle v1=\"0\" v2=\"1\" v3=\"2\"/>",count:triangles) +
            "</triangles></mesh></object></resources><build><item objectid=\"1\"/></build></model>"
        }
        XCTAssertEqual(try GeometryReader.readArchive(archive(model(vertices:50_000,triangles:1),compress:true),thumbnail:true).meshes[0].vertices.count,50_000)
        XCTAssertThrowsError(try GeometryReader.readArchive(archive(model(vertices:50_001,triangles:1),compress:true),thumbnail:true)) { XCTAssertEqual($0 as? GeometryError,.limit) }
        XCTAssertEqual(try GeometryReader.readArchive(archive(model(vertices:3,triangles:25_000),compress:true),thumbnail:true).triangleCount,25_000)
        XCTAssertThrowsError(try GeometryReader.readArchive(archive(model(vertices:3,triangles:25_001),compress:true),thumbnail:true)) { XCTAssertEqual($0 as? GeometryError,.limit) }
    }
    func testAutomaticAggregatePayloadAndFileLimits() throws {
        let child = instances.replacingOccurrences(of:"<item objectid=\"1\" transform=\"1 0 0 0 1 0 0 0 1 100 0 0\"/>",with:"")
        let root = "<model><resources><object id=\"1\" type=\"model\"><components><component objectid=\"1\" path=\"/3D/a.model\"/><component objectid=\"1\" path=\"/3D/b.model\"/></components></object></resources><build><item objectid=\"1\"/></build></model>"
        let half = (8*1024*1024-root.utf8.count)/2
        func padded(_ size:Int)->String { String(repeating:" ",count:size-child.utf8.count)+child }
        let bytes = try archive(root,additional:["3D/a.model":padded(half),"3D/b.model":padded(half)],compress:true)
        XCTAssertEqual(try GeometryReader.readArchive(bytes,thumbnail:true).triangleCount,2)
        // Use three children so the aggregate can exceed 8 MiB while every member stays below 4 MiB.
        let three = root.replacingOccurrences(of:"</components>",with:"<component objectid=\"1\" path=\"/3D/c.model\"/></components>")
        let third = (8*1024*1024-three.utf8.count)/3
        let oversized = try archive(three,additional:["3D/a.model":padded(third),"3D/b.model":padded(third),"3D/c.model":padded(third+3)],compress:true)
        XCTAssertThrowsError(try GeometryReader.readArchive(oversized,thumbnail:true)) { XCTAssertEqual($0 as? GeometryError,.limit) }
        let raw = try archive(instances,additional:["unrelated.txt":String(repeating:"x",count:8*1024*1024)])
        XCTAssertThrowsError(try GeometryReader.readArchive(raw,thumbnail:true)) { XCTAssertEqual($0 as? GeometryError,.limit) }
    }
    func testAutomaticGCodeFileSizeLimit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("model.gcode")
        let program = Data("G90\nM83\nG1 X0 Y0 Z0.2\nG1 X10 Y10 E1\n".utf8)
        let cap = 8*1024*1024
        var bytes = program
        while bytes.count < cap {
            let size = min(4096,cap-bytes.count)
            bytes.append(contentsOf: size == 1 ? [10] : [59] + Array(repeating:32,count:size-2) + [10])
        }
        try bytes.write(to:url)
        XCTAssertEqual(try GCodeReader.readThumbnail(url).segmentCount,1)
        bytes.append(10);try bytes.write(to:url)
        XCTAssertThrowsError(try GCodeReader.readThumbnail(url)) { XCTAssertEqual($0 as? PreviewError,.limit) }
    }

    private func makeSTLFixture(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("sample.stl")
        try Data("""
        solid sample
        facet normal 0 0 1
          outer loop
            vertex 0 0 0
            vertex 10 0 0
            vertex 0 10 0
          endloop
        endfacet
        endsolid sample
        """.utf8).write(to:url)
        return url
    }
    private final class BurstResults: @unchecked Sendable {
        private let lock = NSLock()
        private var successes = 0
        func recordSuccess() { lock.lock(); successes += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return successes }
    }

    // Dedicated threads rather than concurrentPerform: CI CPU count cannot limit the burst.
    private func runBurst(_ count: Int, request: @escaping @Sendable (Int) throws -> Bool) -> Int {
        let results = BurstResults()
        let ready = DispatchSemaphore(value:0), start = DispatchSemaphore(value:0)
        let completed = DispatchGroup()
        for index in 0..<count {
            completed.enter()
            Thread.detachNewThread {
                defer { completed.leave() }
                ready.signal()
                guard start.wait(timeout:.now()+5) == .success else { return }
                if (try? request(index)) == true { results.recordSuccess() }
            }
        }
        for _ in 0..<count { XCTAssertEqual(ready.wait(timeout:.now()+5), .success) }
        for _ in 0..<count { start.signal() }
        XCTAssertEqual(completed.wait(timeout:.now()+5), .success)
        return results.count
    }

    func testGeneratedThumbnailBursts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let url = try makeSTLFixture(in:directory)
        for count in [4,8,16] {
            let lanes = ThumbnailWork()
            let total = runBurst(count) { _ in
                let image = try lanes.fallback {
                    // Ensure concurrent arrivals actually encounter an occupied slot.
                    Thread.sleep(forTimeInterval:0.015)
                    return try MeshThumbnail.render(STLReader.read(url,thumbnail:true),edge:64)
                }
                return image.width == 64 && image.height == 64
            }
            XCTAssertEqual(total,count,"Generated thumbnail burst of \(count)")
        }
    }

    func testMixedToolpathAndMeshThumbnailAdmission() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let stl = try makeSTLFixture(in:directory)
        let gcode = directory.appendingPathComponent("sample.gcode")
        try Data("G90\nM83\nG1 X0 Y0 Z0.2\nG1 X10 Y10 E1\n".utf8).write(to:gcode)
        let lanes = ThumbnailWork()
        let occupied = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
        let done = DispatchSemaphore(value:0)
        let toolpathResults = BurstResults()
        Thread.detachNewThread {
            defer { done.signal() }
            do {
                try lanes.toolpath {
                    let path = try GCodeReader.readThumbnail(gcode)
                    let last = try XCTUnwrap(path.layers.indices.last)
                    let image = try ToolpathRasterizer.render(path,layer:last,cumulative:true,width:64,height:64)
                    guard image.width == 64 && image.height == 64 else { return }
                    toolpathResults.recordSuccess()
                    // Keep the G-code lane occupied until mesh and embedded work complete.
                    occupied.signal()
                    _ = release.wait(timeout:.now()+4)
                }
            } catch { }
        }
        defer { release.signal(); _ = done.wait(timeout:.now()+5) }
        XCTAssertEqual(occupied.wait(timeout:.now()+5), .success)
        XCTAssertEqual(try lanes.embedded { 42 }, 42)
        XCTAssertEqual(runBurst(8) { _ in
            let image = try lanes.fallback { try MeshThumbnail.render(STLReader.read(stl,thumbnail:true),edge:64) }
            return image.width == 64 && image.height == 64
        },8)
        XCTAssertEqual(toolpathResults.count,1)
    }


    func testMixedGeometryAndNearLimitToolpathParserIsolation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let stl = try makeSTLFixture(in:directory)
        let geometry = directory.appendingPathComponent("geometry.3mf")
        try archive(instances).write(to:geometry)
        let gcode = directory.appendingPathComponent("near-limit.gcode")
        var bytes = Data("G90\nM83\nG1 X0 Y0 Z0.2\nG1 X10 Y10 E1\n".utf8)
        let cap = 8*1024*1024-4096
        while bytes.count < cap {
            let size = min(4096,cap-bytes.count)
            bytes.append(contentsOf: size == 1 ? [10] : [59]+Array(repeating:32,count:size-2)+[10])
        }
        try bytes.write(to:gcode)
        let lanes = ThumbnailWork()
        // The real automatic G-code reader must not acquire the geometry gate.
        try PreviewWork.admission.withSlot {
            XCTAssertEqual(try GCodeReader.readThumbnail(gcode).segmentCount,1)
        }
        // Deterministically hold the actual G-code parser gate, even on a fast runner.
        try PreviewWork.thumbnailToolpathAdmission.withSlot {
            try lanes.toolpath {
                let image = try lanes.fallback {
                    try MeshThumbnail.render(GeometryReader.readThumbnail(geometry),edge:64)
                }
                XCTAssertEqual(image.width,64)
                XCTAssertEqual(try lanes.fallback { try STLReader.read(stl,thumbnail:true).triangleCount },1)
            }
        }
    }

    func testMeshAndToolpathDeadlines() throws {
        let lanes = ThumbnailWork()
        for toolpath in [false,true] {
            let slow: () throws -> Int = {
                Thread.sleep(forTimeInterval:1.07)
                try ResourceBudget.check()
                return 1
            }
            XCTAssertThrowsError(try (toolpath ? lanes.toolpath(slow) : lanes.fallback(slow))) {
                XCTAssertEqual($0 as? PreviewError,.deadline)
            }
            XCTAssertEqual(try (toolpath ? lanes.toolpath { 1 } : lanes.fallback { 1 }),1)
        }
    }

    func testMeshAndToolpathQueueCapacity() throws {
        for toolpath in [false,true] {
            let lanes = ThumbnailWork()
            let active = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
            let group = DispatchGroup(), accepted = BurstResults()
            let run: @Sendable (@escaping () throws -> Void) throws -> Void = { body in
                if toolpath { try lanes.toolpath(body) } else { try lanes.fallback(body) }
            }
            group.enter()
            Thread.detachNewThread {
                defer { group.leave() }
                try? run { active.signal(); _ = release.wait(timeout:.now()+4) }
            }
            XCTAssertEqual(active.wait(timeout:.now()+3),.success)
            for _ in 0..<15 {
                group.enter()
                Thread.detachNewThread {
                    defer { group.leave() }
                    try? run { accepted.recordSuccess() }
                }
            }
            let end = ProcessInfo.processInfo.systemUptime + 0.9
            while (toolpath ? lanes.queuedToolpaths : lanes.queuedMeshes) < 15 && ProcessInfo.processInfo.systemUptime < end {
                Thread.sleep(forTimeInterval:0.005)
            }
            let queued = toolpath ? lanes.queuedToolpaths : lanes.queuedMeshes
            XCTAssertEqual(queued,15)
            if queued == 15 {
                let start = ProcessInfo.processInfo.systemUptime
                XCTAssertThrowsError(try run { XCTFail("Queue admitted a sixteenth waiter") }) {
                    XCTAssertEqual($0 as? PreviewError,.busy)
                }
                XCTAssertLessThan(ProcessInfo.processInfo.systemUptime-start,0.2)
            }
            release.signal()
            XCTAssertEqual(group.wait(timeout:.now()+5),.success)
            XCTAssertEqual(accepted.count,15)
        }
    }

    func testMeshAndToolpathQueueWaitLimit() throws {
        for toolpath in [false,true] {
            let lanes = ThumbnailWork()
            let active = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0), done = DispatchSemaphore(value:0)
            Thread.detachNewThread {
                defer { done.signal() }
                let hold = { active.signal(); _ = release.wait(timeout:.now()+5) }
                if toolpath { try? lanes.toolpath(hold) } else { try? lanes.fallback(hold) }
            }
            XCTAssertEqual(active.wait(timeout:.now()+3),.success)
            let start = ProcessInfo.processInfo.systemUptime
            XCTAssertThrowsError(try (toolpath ? lanes.toolpath { 1 } : lanes.fallback { 1 })) {
                XCTAssertEqual($0 as? PreviewError,.busy)
            }
            let elapsed = ProcessInfo.processInfo.systemUptime-start
            release.signal()
            XCTAssertEqual(done.wait(timeout:.now()+3),.success)
            XCTAssertGreaterThanOrEqual(elapsed,1.4)
            XCTAssertLessThan(elapsed,2.3)
        }
    }

    func testGreyFilamentOutlinePixels() throws {
        let segment = ToolpathSegment(start:SIMD3(0,0,0.2),end:SIMD3(10,0,0.2),tool:0)
        let path = Toolpath(layers:[ToolpathLayer(height:0.2,segments:[segment])],minimum:segment.start,maximum:segment.end,omittedMoves:0)
        let background = Double(PreviewInteraction.toolpathBackground)*255
        var average = [Double]()
        for (hex, expected) in [("#545454",84),("#808080",128),("#A6A9AA",166),("#FFFFFF",255),("#000000",0)] {
            let pixels = try rgba(ToolpathRasterizer.render(path,layer:0,cumulative:false,width:128,height:129,toolColors:[0:hex],opaqueBackground:true))
            func value(_ y:Int) -> Double { Double(pixels[(y*128+64)*4]) }
            XCTAssertEqual(value(64),Double(expected),accuracy:15,hex)
            XCTAssertEqual(value(61),background,accuracy:3,hex)
            XCTAssertEqual(pixels[(61*128+64)*4+3],255)
            if expected == 0 {
                XCTAssertGreaterThan(value(63),background+5)
                XCTAssertEqual(value(62),background,accuracy:8)
            } else {
                XCTAssertLessThan(value(63),value(64),hex)
                XCTAssertGreaterThanOrEqual(value(63),background-3,hex)
                average.append((value(63)+value(64)+value(65))/3)
            }
        }
        XCTAssertLessThan(average[0],average[1])
        XCTAssertLessThan(average[1],average[2])
        XCTAssertLessThan(average[2],average[3])
    }

    func testViewportRetainsFrameAndRejectsStaleCompletion() {
        var state = RetainedFrame<String>()
        let initial = state.begin(clear:true)
        XCTAssertTrue(state.complete("initial", token:initial))
        let zoom = state.begin(clear:false)
        XCTAssertEqual(state.value,"initial")
        let drag = state.begin(clear:false)
        XCTAssertFalse(state.complete("outdated",token:zoom))
        XCTAssertEqual(state.value,"initial")
        XCTAssertTrue(state.complete("sharp",token:drag))
        XCTAssertEqual(state.value,"sharp")
        let layer = state.begin(clear:true)
        XCTAssertNil(state.value)
        XCTAssertFalse(state.complete("stale layer",token:drag))
        XCTAssertTrue(state.complete("new layer",token:layer))
    }

    func testCumulativeIncludesNonOverlappingLowerLayer() throws {
        let lower = ToolpathSegment(start:SIMD3(0,0,0.2),end:SIMD3(10,0,0.2),tool:1)
        let upper = ToolpathSegment(start:SIMD3(0,10,0.4),end:SIMD3(10,10,0.4),tool:0)
        let path = Toolpath(layers:[ToolpathLayer(height:0.2,segments:[lower]),ToolpathLayer(height:0.4,segments:[upper])],minimum:lower.start,maximum:upper.end,omittedMoves:0)
        let colors = [0:"#FFFFFF",1:"#FF0000"]
        let only = try rgba(ToolpathRasterizer.render(path,layer:1,cumulative:false,width:128,height:128,toolColors:colors))
        let both = try rgba(ToolpathRasterizer.render(path,layer:1,cumulative:true,width:128,height:128,toolColors:colors))
        func redCount(_ bytes:[UInt8])->Int {
            stride(from:0,to:bytes.count,by:4).filter { bytes[$0]>120 && bytes[$0+1]<30 && bytes[$0+2]<30 }.count
        }
        XCTAssertEqual(redCount(only),0)
        XCTAssertGreaterThan(redCount(both),20)
        let shifted = try rgba(ToolpathRasterizer.render(path,layer:1,cumulative:true,width:128,height:128,toolColors:colors,zoom:1.2,pan:CGPoint(x:0,y:0.1)))
        let unshifted = try rgba(ToolpathRasterizer.render(path,layer:1,cumulative:true,width:128,height:128,toolColors:colors,zoom:1.2))
        XCTAssertNotEqual(shifted,unshifted)
        let horizontallyShifted = try rgba(ToolpathRasterizer.render(path,layer:1,cumulative:true,width:128,height:128,toolColors:colors,zoom:1.2,pan:CGPoint(x:0.1,y:0)))
        XCTAssertNotEqual(horizontallyShifted,unshifted)
        XCTAssertNotEqual(horizontallyShifted,shifted)
    }

    func testViewportTransformLimitsAndRotationFit() {
        let bounds = CGRect(x:0,y:0,width:200,height:100)
        XCTAssertEqual(PreviewInteraction.frameRect(bounds:bounds,renderedZoom:1,renderedPan:.zero,zoom:2,pan:CGPoint(x:0.1,y:0)),CGRect(x:-80,y:-50,width:400,height:200))
        let panned = PreviewInteraction.frameRect(bounds:bounds,renderedZoom:2,renderedPan:CGPoint(x:0.2,y:-0.1),zoom:3,pan:CGPoint(x:-0.1,y:0.2))
        XCTAssertEqual(panned.origin.x,-130,accuracy:0.001)
        XCTAssertEqual(panned.origin.y,10,accuracy:0.001)
        XCTAssertEqual(panned.width,300,accuracy:0.001)
        XCTAssertEqual(panned.height,150,accuracy:0.001)
        XCTAssertEqual(PreviewInteraction.zoom(2,factor:100,offset:.zero).0,6)
        XCTAssertEqual(PreviewInteraction.zoom(2,factor:0.001,offset:.zero).0,1)
        XCTAssertEqual(PreviewInteraction.scrollFactor(1000,precise:true),PreviewInteraction.scrollFactor(40,precise:true))
        XCTAssertEqual(PreviewInteraction.fit(projectedWidth:1,projectedHeight:3,aspect:2),1.74,accuracy:0.001)
        XCTAssertEqual(PreviewInteraction.rotationFit(radius:1.5,aspect:0.5),3.48,accuracy:0.001)
        XCTAssertEqual(PreviewInteraction.time(3660),"1h 1m")
    }

    func testLogicalThumbnailSizeAndOutlinePolicy() throws {
        let image = CGSize(width:512,height:256), maximum = CGSize(width:512,height:512)
        XCTAssertEqual(try PreviewInteraction.thumbnailReplySize(image:image,maximum:maximum,scale:1),CGSize(width:512,height:256))
        XCTAssertEqual(try PreviewInteraction.thumbnailReplySize(image:image,maximum:maximum,scale:2),CGSize(width:512,height:256))
        XCTAssertEqual(try PreviewInteraction.thumbnailReplySize(image:image,maximum:CGSize(width:128,height:128),scale:2),CGSize(width:128,height:64))
        XCTAssertEqual(try PreviewInteraction.thumbnailReplySize(image:image,maximum:CGSize(width:2048,height:2048),scale:4),CGSize(width:256,height:128))
        XCTAssertThrowsError(try PreviewInteraction.thumbnailReplySize(image:image,maximum:maximum,scale:0))
        XCTAssertThrowsError(try PreviewInteraction.thumbnailReplySize(image:image,maximum:maximum,scale:.infinity))
        XCTAssertEqual(try PreviewInteraction.thumbnailReplySize(image:image,maximum:CGSize(width:2048,height:2048),scale:1),CGSize(width:512,height:256))
        XCTAssertEqual(PreviewInteraction.outlineTone(0),0.55)
        XCTAssertEqual(PreviewInteraction.outlineTone(0.16),0.55)
        XCTAssertNil(PreviewInteraction.outlineTone(0.17))
        XCTAssertNil(PreviewInteraction.outlineTone(0.4))
        XCTAssertNil(PreviewInteraction.outlineTone(0.6))
        XCTAssertNil(PreviewInteraction.outlineTone(1))
    }

    func testPlateMappingCapacityBoundary() throws {
        func config(_ n:Int)->String { "<config>"+(1...n).map{plate($0,$0-1)}.joined()+"</config>" }
        let accepted = try archive(instances,additional:["Metadata/model_settings.config":config(128)])
        XCTAssertEqual(try GeometryReader.readArchive(accepted,plate:1).triangleCount,1)
        let excess = try archive(instances,additional:["Metadata/model_settings.config":config(129)])
        XCTAssertThrowsError(try GeometryReader.readArchive(excess,plate:1))
    }
}
