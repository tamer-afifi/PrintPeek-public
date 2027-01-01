import Foundation

/// STL has no unit field. Consumers must label dimensions as assumed millimeters.
public enum STLReader {
    static let maxBytes = 16 * 1024 * 1024
    static let maxTriangles = 133_333

    public static func read(_ url: URL, thumbnail: Bool = false) throws -> ModelGeometry {
        try parse(ProjectPreview.readSnapshot(url, allowedExtension: "stl", limit: thumbnail ? 4 * 1024 * 1024 : maxBytes), triangleLimit: thumbnail ? 25_000 : maxTriangles)
    }

    static func parse(_ bytes: Data, triangleLimit: Int = maxTriangles) throws -> ModelGeometry {
        try ResourceBudget.check()
        guard !bytes.isEmpty, bytes.count <= maxBytes else { throw GeometryError.limit }
        var vertices: [SIMD3<Double>] = []
        var low = SIMD3<Double>(repeating: .infinity)
        var high = SIMD3<Double>(repeating: -.infinity)
        func append(_ v: SIMD3<Double>) throws {
            guard vertices.count < triangleLimit * 3 else { throw GeometryError.limit }
            guard [v.x,v.y,v.z].allSatisfy({ $0.isFinite && abs($0) <= 1e9 }) else { throw GeometryError.invalid }
            low = SIMD3(min(low.x,v.x),min(low.y,v.y),min(low.z,v.z))
            high = SIMD3(max(high.x,v.x),max(high.y,v.y),max(high.z,v.z))
            vertices.append(v)
        }
        let count = bytes.count
        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[bytes.startIndex+offset]) | UInt32(bytes[bytes.startIndex+offset+1]) << 8 |
            UInt32(bytes[bytes.startIndex+offset+2]) << 16 | UInt32(bytes[bytes.startIndex+offset+3]) << 24
        }
        // Binary STL has exactly 84 + 50*n bytes; headers can start with "solid".
        var binary = false
        if count >= 84 {
            let triangles = UInt64(u32(80))
            if 84 + 50 * triangles == UInt64(count) {
                binary = true
                guard triangles > 0, triangles <= UInt64(triangleLimit) else { throw GeometryError.limit }
                vertices.reserveCapacity(Int(triangles)*3)
                for i in 0..<Int(triangles) {
                    if i % 1024 == 0 { try ResourceBudget.check() }
                    let start = 84 + i*50 + 12 // Ignore stored normal, recompute for display.
                    for j in 0..<3 {
                        let offset = start + j*12
                        try append(SIMD3(Double(Float(bitPattern:u32(offset))),
                                         Double(Float(bitPattern:u32(offset+4))),
                                         Double(Float(bitPattern:u32(offset+8)))))
                    }
                }
            }
        }
        if !binary {
            var cursor = bytes.startIndex
            func whitespace(_ b: UInt8) -> Bool { b == 32 || b == 9 || b == 13 || b == 10 }
            func token() throws -> String? {
                while cursor < bytes.endIndex, whitespace(bytes[cursor]) {
                    if cursor % 4096 == 0 { try ResourceBudget.check() }; cursor += 1
                }
                guard cursor < bytes.endIndex else { return nil }
                let start = cursor
                while cursor < bytes.endIndex, !whitespace(bytes[cursor]) {
                    guard cursor-start < 128, (33...126).contains(bytes[cursor]) else { throw GeometryError.invalid }
                    cursor += 1
                }
                return String(decoding: bytes[start..<cursor], as: UTF8.self)
            }
            func expect(_ expected: String) throws {
                guard try token() == expected else { throw GeometryError.invalid }
            }
            func skipNameLine() throws {
                var length = 0
                while cursor < bytes.endIndex, bytes[cursor] != 10, bytes[cursor] != 13 {
                    length += 1
                    guard length <= 1024, bytes[cursor] >= 32 || bytes[cursor] == 9 else { throw GeometryError.invalid }
                    cursor += 1
                }
            }
            func number() throws -> Double {
                guard let value = try token(), let parsed = Double(value), parsed.isFinite, abs(parsed) <= 1e9 else { throw GeometryError.invalid }
                return parsed
            }
            try expect("solid")
            try skipNameLine()
            var facets = 0
            while true {
                try ResourceBudget.check()
                guard let next = try token() else { throw GeometryError.invalid }
                if next == "endsolid" {
                    try skipNameLine()
                    guard try token() == nil else { throw GeometryError.invalid }
                    break
                }
                guard next == "facet" else { throw GeometryError.invalid }
                facets += 1
                guard facets <= triangleLimit else { throw GeometryError.limit }
                try expect("normal")
                _ = try number(); _ = try number(); _ = try number()
                try expect("outer"); try expect("loop")
                for _ in 0..<3 {
                    try expect("vertex")
                    let x = try number(), y = try number(), z = try number()
                    try append(SIMD3(x,y,z))
                }
                try expect("endloop"); try expect("endfacet")
            }
        }
        guard !vertices.isEmpty, vertices.count % 3 == 0 else { throw GeometryError.unsupported }
        let indices = (0..<vertices.count).map(Int32.init)
        return ModelGeometry(meshes: [ModelMesh(vertices: vertices, indices: indices, color: nil)], minimum: low, maximum: high)
    }
}
