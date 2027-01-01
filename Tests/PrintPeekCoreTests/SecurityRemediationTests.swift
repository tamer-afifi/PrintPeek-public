import XCTest
import Foundation
import ZIPFoundation
@testable import PrintPeekCore

final class SecurityRemediationTests: XCTestCase {
    func testArchiveFailureReleasesBackingData() throws {
        var released = false
        try autoreleasepool {
            let size = 1024 * 1024
            let pointer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
            pointer.initializeMemory(as: UInt8.self, repeating: 0, count: size)
            let data = Data(bytesNoCopy: pointer, count: size, deallocator: .custom { ptr, _ in
                ptr.deallocate()
                released = true
            })
            XCTAssertThrowsError(try Archive(data: data, accessMode: .read, pathEncoding: nil))
        }
        XCTAssertTrue(released, "Failed initialization must release backing bytes")
    }

    func testUTF8XMLDeclarationWhitespaceAndBOM() throws {
        for declaration in ["", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>", "<?xml\tversion=\"1.0\"\nencoding=\"utf-8\"?>"] {
            try BoundedXML().parse(Data(("\u{FEFF}" + declaration + "<config/>").utf8))
        }
    }

    func testUnsupportedXMLDeclarationRejected() {
        XCTAssertThrowsError(try BoundedXML().parse(Data("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><config/>".utf8)))
    }

    func testJSONEncodingPolicy() throws {
        let json = "{\"filament_colour\":[\"#123456\"]}"
        XCTAssertEqual(try GeometryReader.utf8JSON(Data(json.utf8)), Data(json.utf8))
        XCTAssertEqual(try GeometryReader.utf8JSON(Data([0xEF,0xBB,0xBF])+Data(json.utf8)), Data(json.utf8))
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            XCTAssertThrowsError(try GeometryReader.utf8JSON(XCTUnwrap(json.data(using: encoding))))
        }
    }

    func testDeadlineAndNestedBudget() throws {
        XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds: 0) { XCTFail("expired budget must fail before work") })
        XCTAssertNoThrow(try ResourceBudget.withDeadline(seconds: 1) {
            XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds: 0) { try ResourceBudget.check() })
            try ResourceBudget.check()
        })
        XCTAssertNoThrow(try ResourceBudget.check())
    }

    func testAdmissionRejectsOverlapAndReleasesAfterFailure() throws {
        let gate = WorkAdmission()
        XCTAssertThrowsError(try gate.withSlot {
            XCTAssertThrowsError(try gate.withSlot { XCTFail("overlap must fail") })
            throw PreviewError.limit
        })
        XCTAssertEqual(try gate.withSlot { 42 }, 42)
    }
    func testShortConcurrentRequestsAreServed() {
        let gate = WorkAdmission()
        let lock = NSLock()
        var completed = 0, active = 0, maximum = 0
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            do {
                try gate.withSlot(waitSeconds: 1.5) {
                    lock.lock(); active += 1; maximum = max(maximum, active); lock.unlock()
                    Thread.sleep(forTimeInterval: 0.01)
                    lock.lock(); active -= 1; completed += 1; lock.unlock()
                }
            } catch { XCTFail("Short valid work should be admitted: \(error)") }
        }
        XCTAssertEqual(completed, 16)
        XCTAssertEqual(maximum, 1)
    }

    func testQueueCapacityAndTimeout() throws {
        let gate = WorkAdmission(maximumWaiters: 0)
        try gate.withSlot {
            XCTAssertThrowsError(try gate.withSlot(waitSeconds: 0.1) { XCTFail("Queue cap ignored") })
        }
        let timed = WorkAdmission()
        try timed.withSlot {
            let start = ProcessInfo.processInfo.systemUptime
            XCTAssertThrowsError(try timed.withSlot(waitSeconds: 0.03) { XCTFail("Timeout ignored") })
            XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime-start, 0.02)
        }
        XCTAssertEqual(try timed.withSlot { 7 }, 7)
    }

    func testMalformedArchiveIsNotReportedAsAbsentOptionalData() throws {
        XCTAssertThrowsError(try ProjectInspection.inspect(Data("not an archive".utf8)))
    }

    func testProjectInspectionReportsInvalidOptionalImage() throws {
        let archive = try Archive(accessMode: .create, pathEncoding: nil)
        let data = Data("not an image".utf8)
        try archive.addEntry(with:"Metadata/plate_1.png",type:.file,uncompressedSize:Int64(data.count),compressionMethod:.none) { offset,count in
            let start=Int(offset)
            return data.subdata(in:start..<min(start+count,data.count))
        }
        let result=try ProjectInspection.inspect(XCTUnwrap(archive.data))
        XCTAssertTrue(result.imagesUnavailable)
        XCTAssertFalse(result.metadataUnavailable)
        XCTAssertFalse(result.toolpathsUnavailable)
        XCTAssertTrue(result.plates.isEmpty)
    }

    func testToolpathRasterBoundsAndValidImage() throws {
        let segment=ToolpathSegment(start:SIMD3(0,0,0.2),end:SIMD3(10,10,0.2),tool:0)
        let path=Toolpath(layers:[ToolpathLayer(height:0.2,segments:[segment])],
                          minimum:SIMD3(0,0,0.2),maximum:SIMD3(10,10,0.2),omittedMoves:0)
        let bitmap=try ToolpathRasterizer.render(path,layer:0,cumulative:false,width:128,height:64)
        XCTAssertEqual(bitmap.width,128)
        XCTAssertEqual(bitmap.height,64)
        XCTAssertThrowsError(try ToolpathRasterizer.render(path,layer:0,cumulative:false,width:1025,height:64))
        XCTAssertThrowsError(try ToolpathRasterizer.render(path,layer:1,cumulative:false,width:128,height:64))
    }
    func testWorkAdmissionReportsBusyAndAllowsRetry() throws {
        let gate = WorkAdmission(maximumWaiters: 0)
        try gate.withSlot {
            XCTAssertThrowsError(try gate.withSlot(waitSeconds: 1) { XCTFail("unexpected admission") }) {
                XCTAssertEqual($0 as? PreviewError, .busy)
            }
        }
        XCTAssertEqual(try gate.withSlot { 3 }, 3)
        XCTAssertNotEqual(PreviewError.busy.errorDescription, PreviewError.limit.errorDescription)
    }

    func testDeadlineCheckedAfterWorkAndRestoredAfterThrow() throws {
        XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds: 0.01) {
            Thread.sleep(forTimeInterval: 0.04)
            return 1
        }) { XCTAssertEqual($0 as? PreviewError, .deadline) }
        XCTAssertNoThrow(try ResourceBudget.check())
        XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds: 1) {
            throw PreviewError.invalidImage
        })
        XCTAssertNoThrow(try ResourceBudget.check())
    }

    private func twoEntryArchive() throws -> Data {
        let archive = try Archive(accessMode: .create, pathEncoding: nil)
        let data = Data("abc".utf8)
        for name in ["one.txt", "two.txt"] {
            try archive.addEntry(with:name,type:.file,uncompressedSize:Int64(data.count),compressionMethod:.none) { offset,count in
                let start=Int(offset)
                return data.subdata(in:start..<min(start+count,data.count))
            }
        }
        return try XCTUnwrap(archive.data)
    }

    func testDirectoryCountMatchesAndInconsistentMetadataRejected() throws {
        let good = try twoEntryArchive()
        let archive = try Archive(data:good,accessMode:.read,pathEncoding:nil)
        XCTAssertEqual(try CheckedArchive.entries(archive).map(\.path), ["one.txt","two.txt"])
        // Synthetic malformed fixture: declare an incorrect count in an otherwise tiny ZIP.
        for count in [UInt8(0),1,3] {
            var bad=good
            let eocd=bad.count-22
            bad[eocd+8]=count; bad[eocd+9]=0
            bad[eocd+10]=count; bad[eocd+11]=0
            XCTAssertThrowsError(try ProjectInspection.inspect(bad)) {
                XCTAssertEqual($0 as? PreviewError, .invalidArchive)
            }
        }
    }

    func testDirectoryExtentAndTrailingDataRejected() throws {
        var bad = try twoEntryArchive()
        bad.append(0)
        XCTAssertThrowsError(try ProjectInspection.inspect(bad))
        let empty=try Archive(accessMode:.create,pathEncoding:nil)
        let reopened=try Archive(data:XCTUnwrap(empty.data),accessMode:.read,pathEncoding:nil)
        XCTAssertTrue(try CheckedArchive.entries(reopened).isEmpty)
    }

    func testCancelledReaderCannotEnterSlot() async throws {
        let gate = WorkAdmission()
        let task=Task.detached { () throws -> Int in
            withUnsafeCurrentTask { $0?.cancel() }
            return try gate.withSlot(waitSeconds:1) { 1 }
        }
        do { _ = try await task.value; XCTFail("Cancelled work was admitted") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected cancellation error: \(error)") }
        XCTAssertEqual(try gate.withSlot { 4 }, 4)
    }

    func testActiveDeadlineWinsOverAdmissionWaitAndSlotRecovers() throws {
        let gate = WorkAdmission()
        try gate.withSlot {
            let start = ProcessInfo.processInfo.systemUptime
            XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds: 0.03) {
                try gate.withSlot(waitSeconds: 1) { XCTFail("Unexpected admission") }
            }) { XCTAssertEqual($0 as? PreviewError, .deadline) }
            XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 0.8)
        }
        XCTAssertEqual(try gate.withSlot { 17 }, 17)
    }

    func testNestedDeadlineCannotExtendParent() throws {
        XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds: 0.02) {
            try ResourceBudget.withDeadline(seconds: 2) {
                Thread.sleep(forTimeInterval: 0.04)
                try ResourceBudget.check()
            }
        }) { XCTAssertEqual($0 as? PreviewError, .deadline) }
        XCTAssertNoThrow(try ResourceBudget.check())
        for invalid in [Double.nan, Double.infinity, -1] {
            XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds: invalid) {
                XCTFail("Invalid deadline accepted")
            }) { XCTAssertEqual($0 as? PreviewError, .deadline) }
        }
    }

    func testPublicReadersShareAdmission() throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".3mf")
        try PreviewWork.admission.withSlot {
            let readers: [() throws -> Void] = [
                { _ = try GeometryReader.read(missing) },
                { _ = try GCodeReader.read(missing) },
                { _ = try ProjectInspection.read(missing) }
            ]
            for read in readers {
                XCTAssertThrowsError(try read()) { XCTAssertEqual($0 as? PreviewError, .busy) }
            }
        }
        XCTAssertEqual(try PreviewWork.admission.withSlot { 1 }, 1)
    }

    func testExpiredBudgetStopsAllParserEntryPoints() throws {
        let data = try twoEntryArchive()
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".3mf")
        let readers: [() throws -> Void] = [
            { _ = try ProjectPreview.readSnapshot(missing) },
            { _ = try ProjectPreview.readArchive(data) },
            { _ = try ProjectInspection.inspect(data) },
            { _ = try GeometryReader.readArchive(data) },
            { _ = try GCodeReader.readArchive(data, plate: nil) },
            { _ = try PrintMetadataReader.readArchive(data) },
            { _ = try STLReader.parse(Data()) },
            { _ = try GCodeReader.parse(Data()) },
            { _ = try GeometryReader.utf8JSON(Data("{}".utf8)) },
            { try BoundedXML().parse(Data("<config/>".utf8)) }
        ]
        XCTAssertThrowsError(try ResourceBudget.withDeadline(seconds: 0.03) {
            Thread.sleep(forTimeInterval: 0.06)
            for read in readers {
                XCTAssertThrowsError(try read()) { XCTAssertEqual($0 as? PreviewError, .deadline) }
            }
        }) { XCTAssertEqual($0 as? PreviewError, .deadline) }
        XCTAssertNoThrow(try ResourceBudget.check())
    }

    func testXMLDepthAndAttributeBoundaries() throws {
        func nested(_ count: Int) -> Data {
            Data((String(repeating: "<a>", count: count) + String(repeating: "</a>", count: count)).utf8)
        }
        try BoundedXML().parse(nested(48))
        XCTAssertThrowsError(try BoundedXML().parse(nested(49)))
        func attributes(_ count: Int) -> Data {
            Data(("<a " + (0..<count).map { "a\($0)=\"v\"" }.joined(separator: " ") + "/>").utf8)
        }
        try BoundedXML().parse(attributes(64))
        XCTAssertThrowsError(try BoundedXML().parse(attributes(65)))
        try BoundedXML().parse(Data(("<a v=\"" + String(repeating:"x",count:65536) + "\"/>").utf8))
        XCTAssertThrowsError(try BoundedXML().parse(Data(("<a v=\"" + String(repeating:"x",count:65537) + "\"/>").utf8)))
    }

    func testXMLRejectsUnsupportedEncodingsAndDeclarations() throws {
        let text = "<?xml version=\"1.0\"?><config/>"
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            XCTAssertThrowsError(try BoundedXML().parse(XCTUnwrap(text.data(using: encoding))))
        }
        for invalid in [Data([0xff, 0xfe]), Data("<!DOCTYPE config><config/>".utf8),
                        Data(("<?xml version=\"1.0\"" + String(repeating:" ",count:256) + "?><config/>").utf8)] {
            XCTAssertThrowsError(try BoundedXML().parse(invalid))
        }
        try BoundedXML().parse(Data("<?xml version='1.0' standalone='yes'?><config/>".utf8))
    }

    func testDirectoryValidationSharedByAllConsumers() throws {
        var malformed = try twoEntryArchive()
        malformed.append(0)
        let readers: [() throws -> Void] = [
            { _ = try ProjectPreview.readArchive(malformed) },
            { _ = try GeometryReader.readArchive(malformed) },
            { _ = try GCodeReader.readArchive(malformed, plate: nil) },
            { _ = try PrintMetadataReader.readArchive(malformed) },
            { _ = try ProjectInspection.inspect(malformed) }
        ]
        for read in readers {
            XCTAssertThrowsError(try read()) { XCTAssertEqual($0 as? PreviewError, .invalidArchive) }
        }
    }

    func testLocalHeaderMetadataMustAgreeWithDirectory() throws {
        let valid = try twoEntryArchive()
        let original = try Archive(data:valid, accessMode:.read)
        try original.validateMemoryDirectory(maximumEntries:4096) {}
        // A small ordinary fixture with an inconsistent local filename must fail closed.
        var inconsistent = valid
        inconsistent[30] ^= 1
        let archive = try Archive(data:inconsistent, accessMode:.read)
        XCTAssertThrowsError(try archive.validateMemoryDirectory(maximumEntries:4096) {})
        XCTAssertThrowsError(try ProjectInspection.inspect(inconsistent)) {
            XCTAssertEqual($0 as? PreviewError, .invalidArchive)
        }
    }

    func testDeflateRoundTripsAcrossChunkBoundaries() throws {
        for count in [0, 63, 64, 65, 128, 1024, 65536] {
            let original = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            var compressed = Data()
            let checksum = try Data.compress(size:Int64(original.count), bufferSize:64, provider:{ offset, size in
                let start = Int(offset)
                return original.subdata(in:start..<(start + size))
            }, consumer:{ compressed.append($0) })
            for buffer in [64, 128, max(1, compressed.count)] {
                var decoded = Data()
                let crc = try Data.decompress(size:Int64(compressed.count), bufferSize:buffer, skipCRC32:false,
                    provider:{ offset, size in
                        let start = Int(offset)
                        return compressed.subdata(in:start..<min(start+size,compressed.count))
                    }, consumer:{ decoded.append($0) })
                XCTAssertEqual(decoded, original)
                XCTAssertEqual(crc, checksum)
            }
        }
    }

    func testIncompleteDeflateFailsWithoutWaitingForDeadline() throws {
        let original = Data("A small ordinary ZIP compression fixture".utf8)
        var compressed = Data()
        _ = try Data.compress(size:Int64(original.count), bufferSize:64, provider:{ offset, size in
            let start = Int(offset)
            return original.subdata(in:start..<(start + size))
        }, consumer:{ compressed.append($0) })
        let incomplete = Data(compressed.dropLast())
        let start = ProcessInfo.processInfo.systemUptime
        var callbacks = 0
        var requests = 0
        XCTAssertThrowsError(try Data.decompress(size:Int64(incomplete.count), bufferSize:max(1,incomplete.count),
            skipCRC32:false, provider:{ offset, size in
                requests += 1
                guard requests <= 4 else { throw PreviewError.deadline }
                let begin = Int(offset)
                guard size > 0, begin < incomplete.count else { return Data() }
                return incomplete.subdata(in:begin..<min(begin + size,incomplete.count))
            }, consumer:{ _ in
                callbacks += 1
                guard callbacks <= 8 else { throw PreviewError.deadline }
            })) {
                XCTAssertNotEqual($0 as? PreviewError, .deadline, "Decoder must terminate on invalid input without relying on a caller deadline")
            }
        XCTAssertLessThanOrEqual(requests, 4)
        XCTAssertLessThanOrEqual(callbacks, 8)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1)
    }

    func testShortDeflateProviderFailsClosed() throws {
        var consumerCalls = 0
        XCTAssertThrowsError(try Data.decompress(size:Int64(64), bufferSize:64, skipCRC32:false,
            provider:{ _, _ in Data() }, consumer:{ _ in
                consumerCalls += 1
                if consumerCalls > 2 { throw PreviewError.deadline }
            })) {
                XCTAssertNotEqual($0 as? PreviewError, .deadline)
            }
        XCTAssertEqual(consumerCalls, 0)
    }

    func testXMLPreflightEnforcesLimitsBeforeFoundation() throws {
        let attributes = (0..<65).map { "a\($0)=\"v\"" }.joined(separator: " ")
        let xml = Data(("<root><child " + attributes + "/></root>").utf8)
        let reader = BoundedXML()
        XCTAssertThrowsError(try reader.parse(xml)) {
            guard case GeometryError.limit = $0 else { return XCTFail("Unexpected error: \($0)") }
        }
        XCTAssertEqual(reader.count, 0, "No native parser delegate callback may precede preflight rejection")
        XCTAssertThrowsError(try BoundedXML.preflight(Data(("<a " + String(repeating:"x",count:1025) + "=\"v\"/>").utf8)))
        XCTAssertThrowsError(try BoundedXML.preflight(Data(("<a v=\"" + String(repeating:"x",count:65537) + "\"/>").utf8)))
    }

    func testXMLPreflightHandlesQuotingCommentsAndCDATA() throws {
        let xml = "<root value=\"a > b / c\" single='a > b'><!----><!-- <fake a=\"x\"> --><![CDATA[<not-a-tag>]]><?note text?><child/></root>"
        try BoundedXML.preflight(Data(xml.utf8))
        try BoundedXML().parse(Data(xml.utf8))
        for invalid in ["<a v=\"unclosed", "<a v=noquote/>", "<a><!-- missing", "<a><![CDATA[broken", "<a><?broken"] {
            XCTAssertThrowsError(try BoundedXML.preflight(Data(invalid.utf8)))
        }
    }

    func testXMLPreflightChecksBudgetDuringOrdinaryText() throws {
        let data = Data(("<root>" + String(repeating:"a",count:12000) + "</root>").utf8)
        var checks = 0
        XCTAssertThrowsError(try BoundedXML.preflight(data, checkpoint:{
            checks += 1
            if checks == 2 { throw PreviewError.deadline }
        })) { XCTAssertEqual($0 as? PreviewError, .deadline) }
        XCTAssertEqual(checks, 2)
    }

    func testArchiveMetadataLimitsIndependently() throws {
        let archive = try Archive(data:twoEntryArchive(), accessMode:.read)
        try archive.validateMemoryDirectory(maximumEntries:2, maximumCentralMetadata:1024, maximumLocalMetadata:1024) {}
        XCTAssertThrowsError(try archive.validateMemoryDirectory(maximumEntries:1) {})
        XCTAssertThrowsError(try archive.validateMemoryDirectory(maximumEntries:2, maximumCentralMetadata:1) {})
        XCTAssertThrowsError(try archive.validateMemoryDirectory(maximumEntries:2, maximumLocalMetadata:1) {})
    }

    func testArchiveValidationPropagatesCancellation() throws {
        let archive = try Archive(data:twoEntryArchive(), accessMode:.read)
        var checks = 0
        XCTAssertThrowsError(try archive.validateMemoryDirectory(maximumEntries:2) {
            checks += 1
            if checks == 3 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(checks, 3)
    }

    func testDeflateConsumerCheckpointEvenForEmptyOutput() throws {
        let original = Data()
        var compressed = Data()
        _ = try Data.compress(size:Int64(0), bufferSize:64, provider:{ _, _ in original },
                              consumer:{ compressed.append($0) })
        var checkpoints = 0
        XCTAssertThrowsError(try Data.decompress(size:Int64(compressed.count), bufferSize:64, skipCRC32:false,
            provider:{ offset, size in
                let start = Int(offset)
                return compressed.subdata(in:start..<min(start+size,compressed.count))
            }, consumer:{ data in
                XCTAssertTrue(data.isEmpty)
                checkpoints += 1
                throw CancellationError()
            })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(checkpoints, 1)
    }

    func testOrdinaryZIPLocalRecordFieldsMustAgree() throws {
        let original = try twoEntryArchive()
        // Small ordinary two-file fixture; alter one local metadata field at a time.
        for field in [6, 8, 14, 18, 22] {
            var inconsistent = original
            inconsistent[field] ^= 1
            let archive = try Archive(data:inconsistent, accessMode:.read)
            XCTAssertThrowsError(try archive.validateMemoryDirectory(maximumEntries:2) {},
                                 "Local metadata inconsistency at field \(field)")
        }
    }

    func testOrdinaryZIPDataDescriptorsRemainCompatible() throws {
        // Python stdlib zipfile, non-seekable output: two benign deflated text entries.
        let encoded = "UEsDBBQACAAIAKwen10AAAAAAAAAAAAAAAAHAAAAb25lLnR4dMtIzcnJVyjPL8pJAQBQSwcIhRFKDQ0AAAALAAAAUEsDBBQACAAIAKwen10AAAAAAAAAAAAAAAAHAAAAdHdvLnR4dMsvSsnMSyyqVEjLzEkFAFBLBwiSPVmQDwAAAA0AAABQSwECFAMUAAgACACsHp9dhRFKDQ0AAAALAAAABwAAAAAAAAAAAAAAgAEAAAAAb25lLnR4dFBLAQIUAxQACAAIAKwen12SPVmQDwAAAA0AAAAHAAAAAAAAAAAAAACAAUIAAAB0d28udHh0UEsFBgAAAAACAAIAagAAAIYAAAAAAA=="
        let data = try XCTUnwrap(Data(base64Encoded:encoded))
        let archive = try Archive(data:data,accessMode:.read)
        let entries = try CheckedArchive.entries(archive)
        XCTAssertEqual(entries.map(\.path), ["one.txt","two.txt"])
        var first = Data()
        let crc = try archive.extract(entries[0],bufferSize:64,skipCRC32:false) { first.append($0) }
        XCTAssertEqual(first,Data("hello world".utf8))
        XCTAssertEqual(crc,entries[0].checksum)
    }
}
