import Foundation
import ZIPFoundation

public struct FilamentEstimate {
    public let id: Int
    public let material: String?
    public let grams: Double?
    public let meters: Double?
    public let color: String?

    public init(id: Int, material: String?, grams: Double?, meters: Double?, color: String? = nil) {
        self.id = id; self.material = material; self.grams = grams; self.meters = meters
        self.color = FilamentColor.validated(color)
    }
}

public enum FilamentColor {
    public static func validated(_ value: String?) -> String? {
        guard let value, value.utf8.count == 7, value.hasPrefix("#"),
              value.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        return value.uppercased()
    }
}

public struct PrintPlateMetadata {
    public let plate: Int
    public let durationSeconds: Double?
    public let weightGrams: Double?
    public let printer: String?
    public let filaments: [FilamentEstimate]
    public var toolColors: [Int:String] {
        var result: [Int:String] = [:]
        for filament in filaments where (1...64).contains(filament.id) {
            if let color = filament.color { result[filament.id - 1] = color }
        }
        return result
    }
}

private final class SliceInfoXML: BoundedXML {
    var plates: [Int:PrintPlateMetadata] = [:]
    private var fields: [String:String] = [:]
    private var filaments: [Int:FilamentEstimate] = [:]
    private(set) var sawConfig = false
    private func number(_ text: String?, maximum: Double) throws -> Double? {
        guard let text else { return nil }
        guard let result = Double(text), result.isFinite, result >= 0, result <= maximum else { throw GeometryError.invalid }
        return result
    }
    // Render only bounded, printable text. Never interpret filenames, links, or markup.
    private func label(_ text: String?) -> String? {
        guard let text, !text.isEmpty, text.utf8.count <= 100,
              text.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return text
    }
    override func start(_ name: String, _ a: [String:String]) throws {
        guard count <= 10_000 else { throw GeometryError.limit }
        switch stack {
        case ["config"]: sawConfig = true
        case ["config","plate"]: fields = [:]; filaments = [:]
        case ["config","plate","metadata"]:
            guard let key = a["key"], ["index","prediction","weight","printer_model_id"].contains(key) else { return }
            guard let value = a["value"], fields[key] == nil else { throw GeometryError.invalid }
            fields[key] = value
        case ["config","plate","filament"]:
            guard let id = a["id"].flatMap(Int.init), (1...64).contains(id), filaments[id] == nil else { throw GeometryError.invalid }
            filaments[id] = FilamentEstimate(id: id, material: label(a["type"]),
                                              grams: try number(a["used_g"], maximum: 1e6),
                                              meters: try number(a["used_m"], maximum: 1e6), color: a["color"])
        default: break
        }
    }
    override func end() throws {
        if stack == ["config","plate"] {
            guard sawConfig, let id = fields["index"].flatMap(Int.init), (1...9999).contains(id),
                  plates[id] == nil, plates.count < 16 else { throw GeometryError.invalid }
            plates[id] = PrintPlateMetadata(plate: id, durationSeconds: try number(fields["prediction"], maximum: 31_536_000),
                                             weightGrams: try number(fields["weight"],maximum:1e6),
                                             printer: label(fields["printer_model_id"]),
                                             filaments: filaments.values.sorted { $0.id < $1.id })
        }
    }
}

public enum PrintMetadataReader {
    static func readArchive(_ bytes: Data) throws -> [PrintPlateMetadata] {
        try ResourceBudget.check()
        guard !bytes.isEmpty, bytes.count <= ProjectPreview.maxArchive else { throw PreviewError.limit }
        let archive = try Archive(data: bytes, accessMode: .read)
        var found: Entry?
        for entry in try CheckedArchive.entries(archive) {
            try ResourceBudget.check()
            guard entry.path == "Metadata/slice_info.config" else { continue }
            guard found == nil, entry.type == .file else { throw PreviewError.duplicate }
            found = entry
        }
        guard let entry = found else { return [] }
        let limit = 512*1024
        guard entry.uncompressedSize > 0, entry.uncompressedSize <= UInt64(limit) else { throw PreviewError.limit }
        var data = Data()
        let crc = try archive.extract(entry, bufferSize: 64*1024, skipCRC32:false) { chunk in
            try ResourceBudget.check()
            guard chunk.count <= limit-data.count else { throw PreviewError.limit }
            data.append(chunk)
        }
        guard UInt64(data.count) == entry.uncompressedSize, crc == entry.checksum else { throw PreviewError.invalidArchive }
        let parser = SliceInfoXML()
        try parser.parse(data)
        guard parser.sawConfig else { throw GeometryError.invalid }
        return parser.plates.values.sorted { $0.plate < $1.plate }
    }
}

public struct ProjectInspection {
    public let plates: [PlatePreview]
    public let metadata: [PrintPlateMetadata]
    public let metadataUnavailable: Bool
    public let imagesUnavailable: Bool
    public let toolpathsUnavailable: Bool
    public let toolpathPlates: [Int]
    public static func read(_ url: URL) throws -> ProjectInspection {
        try PreviewWork.perform { try inspect(ProjectPreview.readSnapshot(url)) }
    }
    static func inspect(_ bytes: Data) throws -> ProjectInspection {
        try ResourceBudget.check()
        // Invalid archive and incomplete iteration are fatal, not "no preview".
        let archive = try Archive(data: bytes, accessMode: .read, pathEncoding: nil)
        _ = try CheckedArchive.entries(archive)
        var plates: [PlatePreview] = [], imageFailure = false
        do { plates = try ProjectPreview.readArchive(bytes) }
        catch PreviewError.unsupported { /* optional images absent */ }
        catch { try ResourceBudget.check(); imageFailure = true }
        try ResourceBudget.check()
        var toolpathPlates: [Int] = [], toolpathFailure = false
        do { toolpathPlates = try GCodeReader.entries(archive).keys.sorted() }
        catch { try ResourceBudget.check(); toolpathFailure = true }
        var estimates: [PrintPlateMetadata] = [], metadataFailure = false
        do { estimates = try PrintMetadataReader.readArchive(bytes) }
        catch { try ResourceBudget.check(); metadataFailure = true }
        try ResourceBudget.check()
        return ProjectInspection(plates: plates, metadata: estimates, metadataUnavailable: metadataFailure,
            imagesUnavailable: imageFailure, toolpathsUnavailable: toolpathFailure, toolpathPlates: toolpathPlates)
    }
}
