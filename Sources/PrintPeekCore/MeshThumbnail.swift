import Foundation
import CoreGraphics

/// Small CPU-only orthographic thumbnail, no scene graph or GPU initialization in Finder.
enum MeshThumbnail {
    private struct Face {
        let points: [CGPoint]
        let depth: Double
        let color: UInt32
        let shade: Double
    }
    private static let admission = WorkAdmission()
    static func render(_ model: ModelGeometry, edge requestedEdge: Int) throws -> CGImage {
        try ResourceBudget.withDeadline(seconds: 3) {
            try admission.withSlot(waitSeconds: 0.25) {
                try draw(model, edge: requestedEdge)
            }
        }
    }
    private static func draw(_ model: ModelGeometry, edge requestedEdge: Int) throws -> CGImage {
        // Large meshes use Finder's generic icon rather than an incomplete sampled rendering.
        guard (1...512).contains(requestedEdge), (1...25_000).contains(model.triangleCount) else { throw GeometryError.limit }
        let center = (model.minimum + model.maximum) / 2
        let extent = max(model.dimensions.x,max(model.dimensions.y,model.dimensions.z))
        guard extent.isFinite, extent > 0 else { throw GeometryError.invalid }
        var faces: [Face] = []
        var low = CGPoint(x: CGFloat.infinity,y: CGFloat.infinity)
        var high = CGPoint(x: -CGFloat.infinity,y: -CGFloat.infinity)
        for mesh in model.meshes {
            guard mesh.indices.count.isMultiple(of: 3) else { throw GeometryError.invalid }
            for i in stride(from: 0,to: mesh.indices.count,by: 3) {
                if i % 768 == 0 { try ResourceBudget.check() }
                guard (0..<3).allSatisfy({ mesh.vertices.indices.contains(Int(mesh.indices[i+$0])) }) else { throw GeometryError.invalid }
                let vertices = (0..<3).map { (mesh.vertices[Int(mesh.indices[i+$0])]-center)/extent }
                let points = vertices.map { v in CGPoint(x: (v.y-v.x)*0.7071,y: v.z*0.8165-(v.x+v.y)*0.4082) }
                for point in points {
                    low.x = min(low.x,point.x); low.y = min(low.y,point.y)
                    high.x = max(high.x,point.x); high.y = max(high.y,point.y)
                }
                let rgb = mesh.color.flatMap { UInt32($0.dropFirst(), radix: 16) } ?? 0x2099A6
                let a = vertices[1] - vertices[0], b = vertices[2] - vertices[0]
                let normal = SIMD3(a.y*b.z-a.z*b.y, a.z*b.x-a.x*b.z, a.x*b.y-a.y*b.x)
                let length = sqrt(normal.x*normal.x + normal.y*normal.y + normal.z*normal.z)
                let shade = length > 0 ? 0.55 + 0.45 * min(1, abs(normal.x+normal.y+normal.z)/(length*sqrt(3))) : 0.65
                faces.append(Face(points: points,depth: vertices.reduce(0) { $0+$1.x+$1.y+$1.z }, color: rgb, shade: shade))
            }
        }
        faces.sort { $0.depth < $1.depth }
        guard (1...512).contains(requestedEdge) else { throw GeometryError.limit }
        let edge = CGFloat(requestedEdge)
        let scale = (edge * 0.86) / max(0.00001,max(high.x-low.x,high.y-low.y))
        let mid = CGPoint(x:(high.x+low.x)/2,y:(high.y+low.y)/2)
        // Render while the process-wide slot is held; the reply retains only a small bitmap.
        let pixels = Int(edge.rounded(.down))
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: pixels * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw GeometryError.limit }
        for (index, face) in faces.enumerated() {
                if index % 256 == 0 { try ResourceBudget.check() }
                let points = face.points.map { CGPoint(x:edge/2+($0.x-mid.x)*scale,y:edge/2+($0.y-mid.y)*scale) }
                context.beginPath();context.move(to:points[0]);context.addLine(to:points[1]);context.addLine(to:points[2]);context.closePath()
                let shade = CGFloat(face.shade)
                let red = CGFloat((face.color >> 16) & 255)/255 * shade
                let green = CGFloat((face.color >> 8) & 255)/255 * shade
                let blue = CGFloat(face.color & 255)/255 * shade
                context.setFillColor(red:red,green:green,blue:blue,alpha:1)
                context.setStrokeColor(red:red,green:green,blue:blue,alpha:1)
                context.setLineWidth(0.25);context.drawPath(using:.fillStroke)
        }
        try ResourceBudget.check()
        guard let image = context.makeImage() else { throw GeometryError.limit }
        return image
    }
}
