import Foundation
import ZIPFoundation

public enum ToolpathError: Error, LocalizedError {
    case unsupported, invalid, limit
    public var errorDescription: String? {
        switch self {
        case .unsupported: return "No supported deposition toolpath found."
        case .invalid: return "The toolpath has an invalid or ambiguous format."
        case .limit: return "The toolpath exceeds PrintPeek’s visualization limits."
        }
    }
}

public struct ToolpathSegment {
    public let start: SIMD3<Double>
    public let end: SIMD3<Double>
    public let tool: Int
}
public struct ToolpathLayer {
    public let height: Double
    public let segments: [ToolpathSegment]
}
public struct Toolpath {
    public let layers: [ToolpathLayer]
    public let minimum: SIMD3<Double>
    public let maximum: SIMD3<Double>
    public let omittedMoves: Int
    public var segmentCount: Int { layers.reduce(0) { $0 + $1.segments.count } }
}

/// Offline visualization only. No firmware, printer transport or command execution.
public enum GCodeReader {
    static let maxBytes = 32 * 1024 * 1024
    static let maxSegments = 250_000
    static func plateID(_ path: String) -> Int? {
        let prefix = "Metadata/plate_"
        guard path.hasPrefix(prefix), path.hasSuffix(".gcode") else { return nil }
        let digits = path.dropFirst(prefix.count).dropLast(6)
        guard (1...4).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let id = Int(digits), id > 0, String(id) == String(digits) else { return nil }
        return id
    }
    static func entries(_ archive: Archive) throws -> [Int:Entry] {
        var result: [Int:Entry] = [:]
        for entry in try CheckedArchive.entries(archive) {
            try ResourceBudget.check()
            guard let id = plateID(entry.path) else { continue }
            guard entry.type == .file, result[id] == nil else { throw ToolpathError.invalid }
            guard result.count < 16 else { throw ToolpathError.limit }
            result[id] = entry
        }
        return result
    }
    public static func read(_ url: URL, plate: Int? = nil) throws -> Toolpath {
        try PreviewWork.perform {
            if url.pathExtension.lowercased() == "gcode" {
                return try parse(ProjectPreview.readSnapshot(url,allowedExtension:"gcode",limit:maxBytes))
            }
            let bytes = try ProjectPreview.readSnapshot(url)
            return try readArchive(bytes,plate:plate)
        }
    }
    static func readThumbnail(_ url: URL) throws -> Toolpath {
        try PreviewWork.thumbnailToolpath {
            try parse(ProjectPreview.readSnapshot(url, allowedExtension: "gcode", limit: 8 * 1024 * 1024))
        }
    }
    static func readArchive(_ bytes: Data, plate: Int?) throws -> Toolpath {
        try ResourceBudget.check()
        guard !bytes.isEmpty, bytes.count <= ProjectPreview.maxArchive else { throw ToolpathError.limit }
        let archive = try Archive(data:bytes,accessMode:.read)
        let members = try entries(archive)
        guard let id = plate ?? members.keys.min(), let entry = members[id] else { throw ToolpathError.unsupported }
        guard entry.uncompressedSize > 0, entry.uncompressedSize <= UInt64(maxBytes) else { throw ToolpathError.limit }
        var data = Data()
        let crc = try archive.extract(entry,bufferSize:64*1024,skipCRC32:false) { chunk in
            try ResourceBudget.check()
            guard chunk.count <= maxBytes-data.count else { throw ToolpathError.limit }
            data.append(chunk)
        }
        guard UInt64(data.count) == entry.uncompressedSize, crc == entry.checksum else { throw ToolpathError.invalid }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> Toolpath {
        try ResourceBudget.check()
        guard !data.isEmpty,data.count <= maxBytes else { throw ToolpathError.limit }
        var position: [Double?] = [nil,nil,nil]
        var absolute = true, eAbsolute = true, units = 1.0
        var extruder: [Int:Double] = [:]
        var tool = 0
        var debt: [Int:Double] = [:]
        var layers: [Int:[ToolpathSegment]] = [:]
        var low = SIMD3<Double>(repeating:.infinity), high = SIMD3<Double>(repeating: -.infinity)
        var total = 0, omitted = 0, lines = 0
        var offset = data.startIndex
        func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>) throws {
            guard total < maxSegments else { throw ToolpathError.limit }
            guard [a.x,a.y,a.z,b.x,b.y,b.z].allSatisfy({ $0.isFinite && abs($0) <= 100_000 }) else { throw ToolpathError.invalid }
            let layer = Int((b.z*1000).rounded())
            guard layers[layer] != nil || layers.count < 4096 else { throw ToolpathError.limit }
            layers[layer,default:[]].append(ToolpathSegment(start:a,end:b,tool:tool))
            total += 1
            for p in [a,b] {
                low = SIMD3(min(low.x,p.x),min(low.y,p.y),min(low.z,p.z))
                high = SIMD3(max(high.x,p.x),max(high.y,p.y),max(high.z,p.z))
            }
        }
        func point(_ p:[Double?]) -> SIMD3<Double>? {
            guard let x=p[0],let y=p[1],let z=p[2] else { return nil }
            return SIMD3(x,y,z)
        }
        // Strict numeric words, no expressions, macros, filenames or string execution.
        func words(_ raw: Data.SubSequence) throws -> [(UInt8,Double)]? {
            let line = raw.prefix { $0 != 59 } // semicolon comment
            var i = line.startIndex, result: [(UInt8,Double)] = []
            func space(_ c:UInt8)->Bool { c == 32 || c == 9 || c == 13 }
            while i < line.endIndex {
                while i < line.endIndex,space(line[i]) { i += 1 }
                if i == line.endIndex { break }
                let key = line[i]
                guard (65...90).contains(key) || (97...122).contains(key) else { return nil }
                i += 1
                let start = i
                if i < line.endIndex, line[i] == 43 || line[i] == 45 { i += 1 }
                var dots = 0, digits = 0
                while i < line.endIndex {
                    let c = line[i]
                    if (48...57).contains(c) { digits += 1; i += 1 }
                    else if c == 46 && dots == 0 { dots += 1; i += 1 }
                    else { break }
                    guard i-start <= 32 else { throw ToolpathError.limit }
                }
                guard digits > 0, let value = Double(String(decoding:line[start..<i],as:UTF8.self)),value.isFinite,abs(value)<=1e9 else { return nil }
                result.append((key >= 97 ? key-32:key,value))
                guard result.count <= 48 else { throw ToolpathError.limit }
            }
            return result
        }
        // XY arcs using I/J center offsets; R-format and other planes are explicitly omitted.
        func arc(_ a:SIMD3<Double>,_ b:SIMD3<Double>,_ p:[UInt8:Double], clockwise:Bool) throws -> Bool {
            guard p[82] == nil,p[80] == nil,(p[73] != nil || p[74] != nil) else { return false }
            let cx = a.x+(p[73] ?? 0)*units, cy = a.y+(p[74] ?? 0)*units
            let radius = hypot(a.x-cx,a.y-cy), endRadius = hypot(b.x-cx,b.y-cy)
            guard radius > 0.0001,radius <= 10_000,abs(radius-endRadius) <= max(0.05,radius*0.005) else { return false }
            let startAngle=atan2(a.y-cy,a.x-cx),endAngle=atan2(b.y-cy,b.x-cx)
            var sweep=endAngle-startAngle
            if clockwise { if sweep >= 0 { sweep -= 2*Double.pi } }
            else { if sweep <= 0 { sweep += 2*Double.pi } }
            let steps = max(1,Int(ceil(abs(sweep)*radius/0.5)))
            guard steps <= 512 else { return false }
            var previous=a
            for i in 1...steps {
                if i % 64 == 0 { try ResourceBudget.check() }
                let fraction=Double(i)/Double(steps),angle=startAngle+sweep*fraction
                let next=i == steps ? b:SIMD3(cx+radius*cos(angle),cy+radius*sin(angle),a.z+(b.z-a.z)*fraction)
                try add(previous,next); previous=next
            }
            return true
        }

        var xyPlane = true
        while offset < data.endIndex {
            lines += 1
            guard lines <= 1_200_000 else { throw ToolpathError.limit }
            if lines % 256 == 0 { try ResourceBudget.check() }
            let start=offset
            while offset < data.endIndex,data[offset] != 10 {
                offset += 1
                if offset % 4096 == 0 { try ResourceBudget.check() }
                guard offset-start <= 65_536 else { throw ToolpathError.limit }
            }
            let raw=data[start..<offset]
            if offset < data.endIndex { offset += 1 }
            let trimmed=raw.drop(while:{$0 == 32 || $0 == 9 || $0 == 13})
            guard let first=trimmed.first,first != 59 else { continue }
            guard [71,77,84,103,109,116].contains(first) else { omitted += 1; continue }
            // Non-motion firmware commands are ignored; they cannot become executable actions.
            guard let tokens=try words(raw),let command=tokens.first,command.1.rounded()==command.1 else {
                omitted += 1
                if first == 71 || first == 103 { position=[nil,nil,nil];extruder[tool]=nil }
                continue
            }
            let kind=command.0,code=Int(command.1)
            var p:[UInt8:Double]=[:]
            var duplicate=false
            for (key,value) in tokens.dropFirst() {
                if p.updateValue(value,forKey:key) != nil { duplicate=true }
            }
            if duplicate { omitted += 1; if kind==71 { position=[nil,nil,nil];extruder[tool]=nil };continue }
            if kind==84 {
                if (0...63).contains(code) { tool=code;extruder[tool]=nil;debt[tool]=0 }
                else { omitted += 1;extruder[tool]=nil }
                continue
            }
            if kind==77 {
                if code==82 { eAbsolute=true }
                if code==83 { eAbsolute=false }
                continue
            }
            guard kind==71 else { continue }
            switch code {
            case 17: xyPlane=true
            case 18,19: xyPlane=false
            case 20: units=25.4
            case 21: units=1
            case 90: absolute=true;eAbsolute=true
            case 91: absolute=false;eAbsolute=false
            case 28: position=[nil,nil,nil]
            case 92:
                // Spatial coordinate re-origin is not modeled: discard the old location.
                if p[88] != nil || p[89] != nil || p[90] != nil { position=[nil,nil,nil];omitted += 1 }
                if let e=p[69] { extruder[tool]=e*units }
            case 0,1,2,3:
                let previous=point(position)
                for (index,key) in [UInt8(88),89,90].enumerated() {
                    if let v=p[key] {
                        let n=v*units
                        guard abs(n)<=100_000 else { throw ToolpathError.invalid }
                        position[index]=absolute ? n:position[index].map { $0+n }
                        if let next=position[index],abs(next)>100_000 { throw ToolpathError.invalid }
                    }
                }
                var delta=0.0
                if let e=p[69] {
                    let value=e*units
                    if eAbsolute { if let old=extruder[tool] { delta=value-old };extruder[tool]=value }
                    else { delta=value;extruder[tool]=(extruder[tool] ?? 0)+value }
                    guard delta.isFinite,abs(delta)<=1e9 else { throw ToolpathError.invalid }
                }
                if delta < 0 { debt[tool,default:0] = min(1e9,debt[tool,default:0]-delta) }
                let consumed=min(max(0,delta),debt[tool,default:0])
                debt[tool,default:0]-=consumed
                let deposition=delta-consumed
                guard deposition>0.0000001,let a=previous,let b=point(position) else { continue }
                if code==2 || code==3 {
                    if !xyPlane { omitted += 1 }
                    else if !(try arc(a,b,p,clockwise:code==2)) { omitted += 1 }
                } else if abs(a.x-b.x)+abs(a.y-b.y)>0.0000001 { try add(a,b) }
            default:
                // Unknown G motion can change position; don't bridge across it.
                if code != 4 { position=[nil,nil,nil];omitted += 1 }
            }
        }
        try ResourceBudget.check()
        guard total>0 else { throw ToolpathError.unsupported }
        let result=layers.keys.sorted().compactMap { key in layers[key].map{ToolpathLayer(height:Double(key)/1000,segments:$0)} }
        return Toolpath(layers:result,minimum:low,maximum:high,omittedMoves:omitted)
    }
}
