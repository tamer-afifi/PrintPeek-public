import Foundation
import CoreGraphics

public enum ToolpathRasterizer {
    private static let admission = WorkAdmission()
    public static func render(_ path: Toolpath, layer: Int, cumulative: Bool, width: Int, height: Int, toolColors: [Int:String] = [:], zoom: Double = 1, pan: CGPoint = .zero, opaqueBackground: Bool = false) throws -> CGImage {
        try ResourceBudget.withDeadline(seconds: 4) {
            try admission.withSlot(waitSeconds: 1) {
                try draw(path,layer:layer,cumulative:cumulative,width:width,height:height,toolColors:toolColors,zoom:zoom,pan:pan,opaqueBackground:opaqueBackground)
            }
        }
    }
    private static func draw(_ path: Toolpath, layer: Int, cumulative: Bool, width: Int, height: Int, toolColors: [Int:String], zoom: Double, pan: CGPoint, opaqueBackground: Bool) throws -> CGImage {
        guard zoom.isFinite, (1...6).contains(zoom), pan.x.isFinite, pan.y.isFinite, abs(pan.x) <= 3, abs(pan.y) <= 3,
              path.layers.indices.contains(layer), (1...1024).contains(width), (1...1024).contains(height),
              let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                                      space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ToolpathError.limit }
        if opaqueBackground {
            let tone = PreviewInteraction.toolpathBackground
            context.setFillColor(red:tone,green:tone,blue:tone,alpha:1)
            context.fill(CGRect(x:0,y:0,width:width,height:height))
        }
        let extentX = path.maximum.x-path.minimum.x, extentY = path.maximum.y-path.minimum.y
        let w=Double(width), h=Double(height), scale=min(max(1,w-36)/max(0.001,extentX),max(1,h-36)/max(0.001,extentY))
        let center=(path.minimum+path.maximum)/2
        func point(_ v:SIMD3<Double>)->CGPoint { CGPoint(x:w/2+(v.x-center.x)*scale*zoom+Double(pan.x)*w,y:h/2+(v.y-center.y)*scale*zoom+Double(pan.y)*h) }
        let colors: [(CGFloat,CGFloat,CGFloat)] = [(0.08,0.65,0.7),(0.9,0.42,0.1),(0.55,0.3,0.8),(0.2,0.45,0.9),(0.9,0.2,0.5),(0.15,0.7,0.3),(0.8,0.7,0.1),(0.85,0.2,0.2)]
        let first=cumulative ? 0:layer
        var count=0
        for item in path.layers[first...layer] {
            var paths = [Int:CGMutablePath]()
            for segment in item.segments {
                if count % 256 == 0 { try ResourceBudget.check() }
                count += 1
                guard count <= 250_000, (0..<64).contains(segment.tool) else { throw ToolpathError.limit }
                let slot = segment.tool
                let line=paths[slot] ?? CGMutablePath()
                line.move(to:point(segment.start)); line.addLine(to:point(segment.end)); paths[slot]=line
            }
            for slot in paths.keys.sorted() {
            try ResourceBudget.check()
            guard let line=paths[slot] else { continue }
            let rgb: (CGFloat,CGFloat,CGFloat)
            if let hex = FilamentColor.validated(toolColors[slot]), let v = UInt32(hex.dropFirst(), radix: 16) {
                rgb = (CGFloat((v >> 16) & 255)/255, CGFloat((v >> 8) & 255)/255, CGFloat(v & 255)/255)
            } else { rgb = colors[slot % colors.count] }
            let luminance: CGFloat = rgb.0 * 0.2126 + rgb.1 * 0.7152 + rgb.2 * 0.0722
            // Narrow contour for near-black filament; ordinary greys retain their tone.
            if let outline = PreviewInteraction.outlineTone(luminance) {
                context.setStrokeColor(red:outline,green:outline,blue:outline,alpha:1)
                context.setLineWidth(1.6); context.addPath(line); context.strokePath()
            }
            context.setStrokeColor(red:rgb.0,green:rgb.1,blue:rgb.2,alpha:1)
            context.setLineWidth(1.1); context.addPath(line); context.strokePath()
        }
        }
        try ResourceBudget.check()
        guard let image=context.makeImage() else { throw ToolpathError.limit }
        return image
    }
}
