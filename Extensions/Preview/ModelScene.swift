import AppKit
import SceneKit
import simd

enum ModelScene {
    static func make(_ model: ModelGeometry) throws -> (SCNScene, CGSize) {
        try ResourceBudget.check()
        let scene = SCNScene()
        let center = (model.minimum + model.maximum) / 2
        let extent = max(model.dimensions.x, max(model.dimensions.y, model.dimensions.z))
        let scale = 2 / max(extent, 0.000001)
        var radius = 0.0
        for mesh in model.meshes {
            try ResourceBudget.check()
            let normalized = try mesh.vertices.enumerated().map { index, v -> SIMD3<Float> in
                if index % 1024 == 0 { try ResourceBudget.check() }
                let p = (v-center)*scale
                let q = SIMD3<Double>(p.x,p.z,-p.y)
                radius = max(radius, simd_length(q))
                return SIMD3(Float(q.x),Float(q.y),Float(q.z))
            }
            var normals = Array(repeating: SIMD3<Float>(repeating: 0), count: normalized.count)
            for offset in stride(from: 0, to: mesh.indices.count, by: 3) {
                if offset % 3072 == 0 { try ResourceBudget.check() }
                let a = Int(mesh.indices[offset]), b = Int(mesh.indices[offset+1]), c = Int(mesh.indices[offset+2])
                let normal = simd_cross(normalized[b]-normalized[a], normalized[c]-normalized[a])
                normals[a] += normal; normals[b] += normal; normals[c] += normal
            }
            let positions = normalized.map { SCNVector3($0.x,$0.y,$0.z) }
            let directions = normals.map { n -> SCNVector3 in
                let length = simd_length(n)
                let v = length > 0.000001 ? n/length : SIMD3<Float>(0,1,0)
                return SCNVector3(v.x,v.y,v.z)
            }
            let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: positions), SCNGeometrySource(normals: directions)],
                                       elements: [SCNGeometryElement(indices: mesh.indices, primitiveType: .triangles)])
            let material = SCNMaterial()
            material.diffuse.contents = color(mesh.color)
            material.lightingModel = .blinn
            material.specular.contents = NSColor(white: 0.18, alpha: 1)
            material.shininess = 0.25
            material.isDoubleSided = true
            geometry.materials = [material]
            scene.rootNode.addChildNode(SCNNode(geometry: geometry))
        }
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = 2.5
        camera.camera?.zNear = 0.01
        camera.camera?.zFar = 100
        camera.position = SCNVector3(3, 2.3, 3.5)
        camera.look(at: SCNVector3Zero)
        scene.rootNode.addChildNode(camera)
        try ResourceBudget.check()
        return (scene, CGSize(width:2*radius,height:2*radius))
    }
    private static func color(_ hex: String?) -> NSColor {
        guard let hex, let value = UInt32(hex.dropFirst(), radix: 16) else { return NSColor(srgbRed: 0.1, green: 0.6, blue: 0.65, alpha: 1) }
        return NSColor(srgbRed: CGFloat((value >> 16) & 255)/255,
                       green: CGFloat((value >> 8) & 255)/255,
                       blue: CGFloat(value & 255)/255, alpha: 1)
    }
}
