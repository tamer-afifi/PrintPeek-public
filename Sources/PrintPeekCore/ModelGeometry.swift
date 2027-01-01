import Foundation
import ZIPFoundation

public enum GeometryError: Error, LocalizedError {
    case unsupported, invalid, limit
    public var errorDescription: String? {
        switch self {
        case .unsupported: return "No supported 3D model geometry was found."
        case .invalid: return "The 3D model contains invalid or unsupported structures."
        case .limit: return "The 3D model exceeds PrintPeek’s geometry limits."
        }
    }
}

public struct ModelMesh {
    public let vertices: [SIMD3<Double>]
    public let indices: [Int32]
    public let color: String?
}

public struct ModelGeometry {
    public let meshes: [ModelMesh]
    public let minimum: SIMD3<Double>
    public let maximum: SIMD3<Double>
    public var dimensions: SIMD3<Double> { maximum - minimum }
    public var triangleCount: Int { meshes.reduce(0) { $0 + $1.indices.count / 3 } }
}

private struct Matrix {
    let a: [Double]
    init(_ string: String?) throws {
        guard let string else { a = [1,0,0,0,1,0,0,0,1,0,0,0]; return }
        let parts = string.split(whereSeparator: \.isWhitespace)
        guard parts.count == 12 else { throw GeometryError.invalid }
        let numbers = parts.compactMap { Double($0) }
        guard numbers.count == 12, numbers.allSatisfy({ $0.isFinite && abs($0) <= 1e7 }) else { throw GeometryError.invalid }
        a = numbers
    }
    func apply(_ v: SIMD3<Double>) throws -> SIMD3<Double> {
        let x = v.x*a[0]+v.y*a[3]+v.z*a[6]+a[9]
        let y = v.x*a[1]+v.y*a[4]+v.z*a[7]+a[10]
        let z = v.x*a[2]+v.y*a[5]+v.z*a[8]+a[11]
        guard [x,y,z].allSatisfy({ $0.isFinite && abs($0) <= 1e9 }) else { throw GeometryError.limit }
        return SIMD3(x,y,z)
    }
}

private struct Reference {
    let id: Int
    let path: String?
    let transform: Matrix
    let printable: Bool
    init(_ a: [String:String]) throws {
        guard let id = Int(a["objectid"] ?? ""), id > 0 else { throw GeometryError.invalid }
        self.id = id
        let paths = a.filter { $0.key == "path" || $0.key.hasSuffix(":path") }
        guard paths.count <= 1 else { throw GeometryError.invalid }
        path = paths.values.first
        transform = try Matrix(a["transform"])
        printable = a["printable"] != "0" && a["printable"] != "false"
    }
}

private struct ObjectData {
    var vertices: [SIMD3<Double>] = []
    var indices: [Int32] = []
    var components: [Reference] = []
}

class BoundedXML: NSObject, XMLParserDelegate {
    var stack: [String] = []
    var count = 0
    var failure: Error?

    /// Bounded, allocation-free lexical check before Foundation can materialize attributes.
    /// Foundation remains responsible for full XML syntax and semantic validation.
    static func preflight(_ data: Data, checkpoint: () throws -> Void = ResourceBudget.check) throws {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var i = 0
            var nextCheck = 0
            func tick() throws {
                if i >= nextCheck { try checkpoint(); nextCheck = i + 4096 }
            }
            func white(_ byte: UInt8) -> Bool {
                byte == 32 || byte == 9 || byte == 10 || byte == 13
            }
            func match(_ token: [UInt8]) -> Bool {
                guard token.count <= bytes.count - i else { return false }
                for k in token.indices where bytes[i+k] != token[k] { return false }
                return true
            }
            func skipWhitespace() throws {
                while i < bytes.count && white(bytes[i]) { try tick(); i += 1 }
            }
            func skipThrough(_ token: [UInt8]) throws {
                while i < bytes.count {
                    try tick()
                    if match(token) { i += token.count; return }
                    i += 1
                }
                throw GeometryError.invalid
            }
            func name() throws {
                let start = i
                while i < bytes.count {
                    let b = bytes[i]
                    if white(b) || b == 61 || b == 47 || b == 62 || b == 60 || b == 34 || b == 39 { break }
                    try tick()
                    i += 1
                    guard i - start <= 1024 else { throw GeometryError.limit }
                }
                guard i > start else { throw GeometryError.invalid }
            }
            while i < bytes.count {
                try tick()
                guard bytes[i] == 60 else { i += 1; continue } // <
                i += 1
                if match([33,45,45]) { i += 3; try skipThrough([45,45,62]); continue } // comment
                if match([33,91,67,68,65,84,65,91]) { i += 8; try skipThrough([93,93,62]); continue } // CDATA
                if match([63]) {
                    i += 1
                    // A processing instruction requires a nonempty XML name target.
                    // Reject malformed targets before any native parser invocation.
                    func initial(_ b: UInt8) -> Bool {
                        (65...90).contains(b) || (97...122).contains(b) || b == 95 || b == 58 || b >= 128
                    }
                    guard i < bytes.count, initial(bytes[i]) else { throw GeometryError.invalid }
                    let targetStart = i
                    while i < bytes.count, initial(bytes[i]) || (48...57).contains(bytes[i]) || bytes[i] == 45 || bytes[i] == 46 {
                        try tick(); i += 1
                        guard i-targetStart <= 1024 else { throw GeometryError.limit }
                    }
                    guard i < bytes.count, white(bytes[i]) else { throw GeometryError.invalid }
                    try skipWhitespace()
                    guard i < bytes.count, !match([63,62]) else { throw GeometryError.invalid }
                    try skipThrough([63,62]); continue
                }
                if match([47]) { // closing tag
                    i += 1; try name(); try skipWhitespace()
                    guard i < bytes.count, bytes[i] == 62 else { throw GeometryError.invalid }
                    i += 1; continue
                }
                guard i < bytes.count, bytes[i] != 33 else { throw GeometryError.invalid }
                let start = i
                try name()
                var attributes = 0
                while true {
                    let beforeSpace = i
                    try skipWhitespace()
                    guard i < bytes.count else { throw GeometryError.invalid }
                    guard i - start <= 4_300_000 else { throw GeometryError.limit }
                    if match([47,62]) { i += 2; break }
                    if bytes[i] == 62 { i += 1; break }
                    guard i > beforeSpace else { throw GeometryError.invalid }
                    attributes += 1
                    guard attributes <= 64 else { throw GeometryError.limit }
                    try name()
                    try skipWhitespace()
                    guard i < bytes.count, bytes[i] == 61 else { throw GeometryError.invalid }
                    i += 1
                    try skipWhitespace()
                    guard i < bytes.count, bytes[i] == 34 || bytes[i] == 39 else { throw GeometryError.invalid }
                    let quote = bytes[i]
                    i += 1
                    let valueStart = i
                    while i < bytes.count && bytes[i] != quote {
                        try tick()
                        guard bytes[i] != 60 else { throw GeometryError.invalid }
                        i += 1
                        guard i - valueStart <= 65536 else { throw GeometryError.limit }
                    }
                    guard i < bytes.count else { throw GeometryError.invalid }
                    i += 1
                }
            }
            try checkpoint()
        }
    }

    func parse(_ data: Data) throws {
        try ResourceBudget.check()
        // Validate UTF-8 once, then inspect exact ASCII bytes (not grapheme clusters).
        guard String(data: data, encoding: .utf8) != nil, !data.contains(0) else { throw GeometryError.invalid }
        var payload = Data(data)
        if payload.starts(with: [0xEF,0xBB,0xBF]) { payload = Data(payload.dropFirst(3)) }
        if payload.starts(with: Data("<?xml".utf8)) {
            let prefix = Data(payload.prefix(256))
            guard let end = prefix.range(of: Data("?>".utf8)),
                  let declaration = String(data: prefix[..<end.upperBound], encoding: .utf8),
                  declaration.range(of: #"^<\?xml[ \t\r\n]+version[ \t\r\n]*=[ \t\r\n]*["']1\.0["'](?:[ \t\r\n]+encoding[ \t\r\n]*=[ \t\r\n]*["'][Uu][Tt][Ff]-8["'])?(?:[ \t\r\n]+standalone[ \t\r\n]*=[ \t\r\n]*["'](?:yes|no)["'])?[ \t\r\n]*\?>$"#,
                                    options: .regularExpression) != nil else { throw GeometryError.invalid }
            payload = Data(payload.dropFirst(end.upperBound))
        }
        for forbidden in ["<?xml", "<!DOCTYPE", "<!ENTITY"] {
            guard payload.range(of: Data(forbidden.utf8)) == nil else { throw GeometryError.invalid }
        }
        try Self.preflight(payload)
        var normalized = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>".utf8)
        normalized.append(payload)
        try ResourceBudget.check()
        let parser = XMLParser(data: normalized)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        let ok = parser.parse()
        try ResourceBudget.check()
        if let failure { throw failure }
        guard ok, stack.isEmpty else { throw GeometryError.invalid }
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String]) {
        do {
            try ResourceBudget.check()
            count += 1
            guard stack.count < 48, count <= 1_600_000, attributeDict.count <= 64,
                  attributeDict.values.allSatisfy({ $0.utf8.count <= 65536 }) else { throw GeometryError.limit }
            let name = String(elementName.split(separator: ":").last ?? Substring(elementName))
            stack.append(name)
            try start(name, attributeDict)
        } catch { failure = error; parser.abortParsing() }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        do { try end(); if !stack.isEmpty { stack.removeLast() } }
        catch { failure = error; parser.abortParsing() }
    }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        failure = GeometryError.invalid; parser.abortParsing(); return nil
    }
    func start(_ name: String, _ a: [String:String]) throws {}
    func end() throws {}
}

private final class ModelXML: BoundedXML {
    var unit: Double = 1
    var objects: [Int:ObjectData] = [:]
    var build: [Reference] = []
    var currentID: Int?
    var current = ObjectData()
    var vertexCount = 0
    var triangleCount = 0
    var componentCount = 0
    var sawModel = false
    override func start(_ name: String, _ a: [String:String]) throws {
        switch stack {
        case ["model"]:
            guard !sawModel else { throw GeometryError.invalid }
            sawModel = true
            let units: [String:Double] = ["micron":0.001,"millimeter":1,"centimeter":10,"inch":25.4,"foot":304.8,"meter":1000]
            guard let unit = units[a["unit"] ?? "millimeter"] else { throw GeometryError.invalid }
            self.unit = unit
        case ["model","resources","object"]:
            guard let id = Int(a["id"] ?? ""), id > 0, objects[id] == nil, objects.count < 4096 else { throw GeometryError.invalid }
            currentID = id; current = ObjectData()
        case ["model","resources","object","mesh","vertices","vertex"]:
            guard currentID != nil else { throw GeometryError.invalid }
            vertexCount += 1
            guard vertexCount <= 400_000 else { throw GeometryError.limit }
            let coords = ["x","y","z"].compactMap { a[$0].flatMap(Double.init) }
            guard coords.count == 3, coords.allSatisfy({ $0.isFinite && abs($0) <= 1e7 }) else { throw GeometryError.invalid }
            current.vertices.append(SIMD3(coords[0],coords[1],coords[2]))
        case ["model","resources","object","mesh","triangles","triangle"]:
            triangleCount += 1
            guard triangleCount <= 300_000 else { throw GeometryError.limit }
            let ids = ["v1","v2","v3"].compactMap { a[$0].flatMap(Int32.init) }
            guard ids.count == 3, ids.allSatisfy({ $0 >= 0 && Int($0) < current.vertices.count }) else { throw GeometryError.invalid }
            current.indices.append(contentsOf: ids)
        case ["model","resources","object","components","component"]:
            componentCount += 1
            guard componentCount <= 8192 else { throw GeometryError.limit }
            current.components.append(try Reference(a))
        case ["model","build","item"]:
            guard build.count < 4096 else { throw GeometryError.limit }
            build.append(try Reference(a))
        default: break
        }
    }
    override func end() throws {
        if stack == ["model","resources","object"] {
            guard let id = currentID, objects[id] == nil,
                  (current.indices.isEmpty && !current.components.isEmpty && current.vertices.isEmpty) ||
                  (!current.indices.isEmpty && current.components.isEmpty) else { throw GeometryError.invalid }
            objects[id] = current
            currentID = nil; current = ObjectData()
        }
    }
}

private final class BambuXML: BoundedXML {
    var object: Int?
    var part: Int?
    var objectSlots: [Int:Int] = [:]
    var partSlots: [Int:[Int:Int]] = [:]
    var excluded: [Int:Set<Int>] = [:]
    override func start(_ name: String, _ a: [String:String]) throws {
        switch stack {
        case ["config","object"]: object = a["id"].flatMap(Int.init)
        case ["config","object","part"]:
            part = a["id"].flatMap(Int.init)
            if let object, let part, let subtype = a["subtype"], subtype != "normal_part" {
                excluded[object, default: []].insert(part)
            }
        case ["config","object","metadata"], ["config","object","part","metadata"]:
            guard a["key"] == "extruder", let id = object, let slot = a["value"].flatMap(Int.init), (1...64).contains(slot) else { return }
            if let part { partSlots[id, default: [:]][part] = slot }
            else { objectSlots[id] = slot }
        default: break
        }
    }
    override func end() throws {
        if stack == ["config","object","part"] { part = nil }
        if stack == ["config","object"] { object = nil }
    }
}

// Bambu model_settings maps root build object IDs and zero-based instance ordinals to plates.
private final class BambuPlateMap: BoundedXML {
    struct Instance: Hashable { let object: Int; let ordinal: Int }
    var plates: [Int:Set<Instance>] = [:]
    private var plateID: Int?
    private var members = Set<Instance>()
    private var objectID: Int?
    private var ordinal: Int?
    private var all = Set<Instance>()
    override func start(_ name: String, _ a: [String:String]) throws {
        switch stack {
        case ["config","plate"]:
            plateID = nil; members = []
        case ["config","plate","metadata"]:
            if a["key"] == "plater_id" {
                guard plateID == nil, let id = a["value"].flatMap(Int.init), (1...9999).contains(id) else { throw GeometryError.invalid }
                plateID = id
            }
        case ["config","plate","model_instance"]:
            objectID = nil; ordinal = nil
        case ["config","plate","model_instance","metadata"]:
            if a["key"] == "object_id" {
                guard objectID == nil, let id = a["value"].flatMap(Int.init), id > 0 else { throw GeometryError.invalid }
                objectID = id
            } else if a["key"] == "instance_id" {
                guard ordinal == nil, let id = a["value"].flatMap(Int.init), (0..<8192).contains(id) else { throw GeometryError.invalid }
                ordinal = id
            }
        default: break
        }
    }
    override func end() throws {
        switch stack {
        case ["config","plate","model_instance"]:
            guard let objectID, let ordinal, all.count < 8192 else { throw GeometryError.invalid }
            let instance = Instance(object: objectID, ordinal: ordinal)
            guard all.insert(instance).inserted else { throw GeometryError.invalid }
            members.insert(instance)
        case ["config","plate"]:
            guard let plateID, plates[plateID] == nil, plates.count < 128 else { throw GeometryError.invalid }
            plates[plateID] = members
        default: break
        }
    }
}

public enum GeometryReader {
    public static func read(_ url: URL, plate: Int? = nil) throws -> ModelGeometry {
        try PreviewWork.perform {
            if url.pathExtension.lowercased() == "stl" { guard plate == nil else { throw GeometryError.unsupported }; return try STLReader.read(url) }
            return try readArchive(ProjectPreview.readSnapshot(url), plate: plate)
        }
    }

    /// Automatic previews have a smaller input and output budget than explicit 3D.
    static func readThumbnail(_ url: URL, plate: Int? = nil) throws -> ModelGeometry {
        try PreviewWork.perform {
            try readArchive(ProjectPreview.readSnapshot(url, limit: 8 * 1024 * 1024), thumbnail: true, plate: plate)
        }
    }

    static func utf8JSON(_ data: Data) throws -> Data {
        try ResourceBudget.check()
        guard let text = String(data: data, encoding: .utf8), !text.utf8.contains(0) else { throw GeometryError.invalid }
        return Data(data.starts(with: [0xEF,0xBB,0xBF]) ? data.dropFirst(3) : data)
    }

    // Internal package references only. Never turn a package member into a filesystem URL.
    static func resolve(_ ref: String?, from path: String) throws -> String {
        guard let ref else { return path }
        guard let separator = path.lastIndex(of: "/") else { throw GeometryError.invalid }
        let absolute = ref.hasPrefix("/") ? String(ref.dropFirst()) : String(path.prefix(through: separator)) + ref
        let parts = absolute.split(separator: "/", omittingEmptySubsequences: false)
        guard absolute.utf8.count <= 240, parts.first == "3D", absolute.hasSuffix(".model"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.first != " " && $0.last != " " &&
                  $0.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [32,45,46,95].contains($0) }) }) else { throw GeometryError.invalid }
        return absolute
    }

    static func readArchive(_ bytes: Data, thumbnail: Bool = false, plate: Int? = nil) throws -> ModelGeometry {
        try ResourceBudget.check()
        guard !bytes.isEmpty, bytes.count <= (thumbnail ? 8 * 1024 * 1024 : ProjectPreview.maxArchive) else { throw GeometryError.limit }
        let archive = try Archive(data: bytes, accessMode: .read)
        var entries: [String:Entry] = [:]
        let root = "3D/3dmodel.model"
        let colorPath = "Metadata/project_settings.config"
        let configPath = "Metadata/model_settings.config"
        for entry in try CheckedArchive.entries(archive) {
            try ResourceBudget.check()
            guard entry.path.hasPrefix("3D/") && entry.path.hasSuffix(".model") || entry.path == colorPath || entry.path == configPath else { continue }
            guard entry.type == .file, entries[entry.path] == nil else { throw GeometryError.invalid }
            entries[entry.path] = entry
        }
        var extracted = 0
        func payload(_ path: String, limit: Int) throws -> Data {
            guard let entry = entries[path] else { throw GeometryError.unsupported }
            guard entry.uncompressedSize > 0, entry.uncompressedSize <= UInt64(limit) else { throw GeometryError.limit }
            var data = Data()
            let crc = try archive.extract(entry, bufferSize: 65536, skipCRC32: false) { chunk in
                try ResourceBudget.check()
                guard chunk.count <= limit-data.count, chunk.count <= (thumbnail ? 8 : 48)*1024*1024-extracted else { throw GeometryError.limit }
                data.append(chunk); extracted += chunk.count
            }
            guard UInt64(data.count) == entry.uncompressedSize, crc == entry.checksum else { throw GeometryError.invalid }
            return data
        }
        var models: [String:ModelXML] = [:]
        var totalVertices = 0, totalTriangles = 0
        func model(_ path: String) throws -> ModelXML {
            if let found = models[path] { return found }
            guard models.count < 32 else { throw GeometryError.limit }
            let value = ModelXML()
            try value.parse(payload(path, limit: (thumbnail ? 4 : 32)*1024*1024))
            guard value.sawModel else { throw GeometryError.invalid }
            totalVertices += value.vertexCount; totalTriangles += value.triangleCount
            guard totalVertices <= (thumbnail ? 50_000 : 400_000), totalTriangles <= (thumbnail ? 25_000 : 300_000) else { throw GeometryError.limit }
            models[path] = value
            return value
        }
        let main = try model(root)
        var palette: [String] = []
        if entries[colorPath] != nil {
            let raw = try payload(colorPath, limit: 1024*1024)
            // Bound nesting before delegating to Foundation's JSON decoder.
            let data = try utf8JSON(raw)
            var nesting = 0, quoted = false, escaped = false
            for (index, byte) in data.enumerated() {
                if index % 4096 == 0 { try ResourceBudget.check() }
                if quoted {
                    if escaped { escaped = false }
                    else if byte == 92 { escaped = true }
                    else if byte == 34 { quoted = false }
                } else if byte == 34 { quoted = true }
                else if byte == 123 || byte == 91 { nesting += 1; if nesting > 32 { throw GeometryError.limit } }
                else if byte == 125 || byte == 93 { nesting -= 1; if nesting < 0 { throw GeometryError.invalid } }
            }
            guard nesting == 0, !quoted, !escaped else { throw GeometryError.invalid }
            struct Settings: Decodable { let filament_colour: [String]? }
            if let settings = try? JSONDecoder().decode(Settings.self, from: data), let colors = settings.filament_colour, colors.count <= 64 {
                palette = colors
            }
        }
        let config = BambuXML()
        var build = main.build.filter(\.printable)
        if entries[configPath] != nil {
            let data = try payload(configPath, limit: 2*1024*1024)
            try config.parse(data)
            if let plate {
                let mapping = BambuPlateMap()
                try mapping.parse(data)
                guard let members = mapping.plates[plate], !members.isEmpty else { throw GeometryError.unsupported }
                var ordinals: [Int:Int] = [:]
                var seen = Set<BambuPlateMap.Instance>()
                var selected: [Reference] = []
                let externalIDs = Set(main.build.filter { $0.path != nil }.map(\.id))
                for item in main.build {
                    try ResourceBudget.check()
                    let ordinal = ordinals[item.id, default: 0]
                    ordinals[item.id] = ordinal + 1
                    let key = BambuPlateMap.Instance(object: item.id, ordinal: ordinal)
                    seen.insert(key)
                    if members.contains(key) {
                        guard !externalIDs.contains(item.id) else { throw GeometryError.unsupported }
                        if item.printable { selected.append(item) }
                    }
                }
                guard members.isSubset(of: seen), !selected.isEmpty else { throw GeometryError.invalid }
                build = selected
            }
        } else if plate != nil { throw GeometryError.unsupported }
        func color(_ top: Int, _ part: Int) -> String? {
            guard let slot = config.partSlots[top]?[part] ?? config.objectSlots[top], palette.indices.contains(slot-1) else { return nil }
            let c = palette[slot-1]
            guard c.count == 7, c.hasPrefix("#"), c.dropFirst().utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
            return c
        }
        var meshes: [ModelMesh] = [], active = Set<String>()
        var outputVertices = 0, outputTriangles = 0, visits = 0, transformWork = 0
        var minV = SIMD3<Double>(repeating: .infinity), maxV = SIMD3<Double>(repeating: -.infinity)
        func visit(_ ref: Reference, path: String, chain: [Matrix], top: Int) throws {
            try ResourceBudget.check()
            visits += 1
            guard chain.count < 16, visits <= 8192 else { throw GeometryError.limit }
            let next = try resolve(ref.path, from: path), key = next + "#" + String(ref.id)
            guard active.insert(key).inserted else { throw GeometryError.invalid }
            defer { active.remove(key) }
            let doc = try model(next)
            guard doc.unit == main.unit, let object = doc.objects[ref.id] else { throw GeometryError.invalid }
            let transforms = chain + [ref.transform]
            if !object.indices.isEmpty {
                if config.excluded[top]?.contains(ref.id) == true { return }
                outputVertices += object.vertices.count; outputTriangles += object.indices.count / 3
                transformWork += object.vertices.count * transforms.count
                guard transformWork <= 1_600_000 else { throw GeometryError.limit }
                guard outputVertices <= (thumbnail ? 50_000 : 400_000), outputTriangles <= (thumbnail ? 25_000 : 300_000), meshes.count < 2048 else { throw GeometryError.limit }
                let points = try object.vertices.enumerated().map { index, original -> SIMD3<Double> in
                    if index % 256 == 0 { try ResourceBudget.check() }
                    var v = original
                    for t in transforms.reversed() { v = try t.apply(v) }
                    v *= main.unit
                    guard [v.x,v.y,v.z].allSatisfy({ $0.isFinite && abs($0) <= 1e9 }) else { throw GeometryError.limit }
                    minV = SIMD3(Swift.min(minV.x,v.x),Swift.min(minV.y,v.y),Swift.min(minV.z,v.z))
                    maxV = SIMD3(Swift.max(maxV.x,v.x),Swift.max(maxV.y,v.y),Swift.max(maxV.z,v.z))
                    return v
                }
                meshes.append(ModelMesh(vertices: points, indices: object.indices, color: color(top,ref.id)))
            } else {
                for component in object.components { try visit(component, path: next, chain: transforms, top: top) }
            }
        }
        for item in build { try visit(item, path: root, chain: [], top: item.id) }
        guard !meshes.isEmpty else { throw GeometryError.unsupported }
        return ModelGeometry(meshes: meshes, minimum: minV, maximum: maxV)
    }
}
