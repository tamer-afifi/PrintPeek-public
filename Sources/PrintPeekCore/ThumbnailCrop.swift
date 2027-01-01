import CoreGraphics
import Foundation

public enum ThumbnailCrop {
    /// Trim only a uniform transparent or opaque background; retain the original if uncertain.
    public static func trim(_ image: CGImage) throws -> CGImage {
        let scale = min(1.0, 512.0 / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale))
        let h = max(1, Int(Double(image.height) * scale))
        guard w >= 12, h >= 12,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let raw = context.data else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = raw.assumingMemoryBound(to: UInt8.self)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let i = (y * w + x) * 4
            return [pixels[i], pixels[i+1], pixels[i+2], pixels[i+3]]
        }
        let background = pixel(0,0)
        guard background[3] == 0 || background[3] == 255,
              pixel(w-1,0) == background, pixel(0,h-1) == background, pixel(w-1,h-1) == background else { return image }
        var x0 = w, y0 = h, x1 = -1, y1 = -1
        for y in 0..<h {
            try ResourceBudget.check()
            for x in 0..<w {
                let i = (y*w+x)*4
                if pixels[i] != background[0] || pixels[i+1] != background[1] || pixels[i+2] != background[2] || pixels[i+3] != background[3] {
                    x0 = min(x0,x); y0 = min(y0,y); x1 = max(x1,x); y1 = max(y1,y)
                }
            }
        }
        guard x1 >= x0, y1 >= y0 else { return image }
        let margin = max(2, max(x1-x0+1,y1-y0+1)/10)
        x0 = max(0,x0-margin); y0 = max(0,y0-margin)
        x1 = min(w-1,x1+margin); y1 = min(h-1,y1+margin)
        // Keep a minimum crop footprint to avoid magnifying a tiny stray pixel.
        let minWidth = min(w, 32), minHeight = min(h, 32)
        if x1-x0+1 < minWidth { x0 = max(0, min(x0 - (minWidth-x1+x0-1)/2, w-minWidth)); x1 = x0 + minWidth-1 }
        if y1-y0+1 < minHeight { y0 = max(0, min(y0 - (minHeight-y1+y0-1)/2, h-minHeight)); y1 = y0 + minHeight-1 }
        guard x1-x0+1 < w || y1-y0+1 < h else { return image }
        guard let bounded = context.makeImage(),
              let cropped = bounded.cropping(to: CGRect(x:x0,y:y0,width:x1-x0+1,height:y1-y0+1)) else { return image }
        return cropped
    }
}
