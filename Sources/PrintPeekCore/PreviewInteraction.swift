import Foundation
import CoreGraphics

enum PreviewInteraction {
    static func scrollFactor(_ delta: CGFloat, precise: Bool) -> CGFloat {
        guard delta.isFinite, delta != 0 else { return 1 }
        return CGFloat(exp(Double(max(-40, min(40, delta))) * (precise ? 0.008 : 0.08)))
    }
    static func zoom(_ old: CGFloat, factor: CGFloat, offset: CGPoint) -> (CGFloat, CGPoint) {
        guard factor.isFinite, factor > 0, old.isFinite, old > 0 else { return (old, offset) }
        let next = max(1, min(6, old * factor))
        let ratio = next / old
        return (next, CGPoint(x:offset.x*ratio,y:offset.y*ratio))
    }
    static func fit(projectedWidth: Double, projectedHeight: Double, aspect: Double) -> Double {
        guard aspect.isFinite, aspect > 0 else { return 2.5 }
        return max(0.05, max(projectedHeight, projectedWidth/aspect) * 0.58)
    }
    static func status(_ message: String, toolpathsUnavailable: Bool, failure: String? = nil) -> String {
        [message, failure, toolpathsUnavailable ? "Toolpaths unavailable (invalid archive metadata)." : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
    static func time(_ seconds: Double) -> String {
        if seconds < 60 { return "< 1 min" }
        let minutes = Int((seconds/60).rounded())
        return "\(minutes/60)h \(minutes%60)m"
    }
}

/// The last completed frame remains visible during viewport-only requests.
struct RetainedFrame<Frame> {
    private(set) var value: Frame?
    private(set) var token = UUID()
    mutating func begin(clear: Bool) -> UUID {
        token = UUID()
        if clear { value = nil }
        return token
    }
    @discardableResult mutating func complete(_ frame: Frame, token: UUID) -> Bool {
        guard token == self.token else { return false }
        value = frame
        return true
    }
}
extension PreviewInteraction {
    static func frameRect(bounds: CGRect, renderedZoom: CGFloat, renderedPan: CGPoint, zoom: CGFloat, pan: CGPoint) -> CGRect {
        let ratio = zoom / renderedZoom
        let center = CGPoint(x:bounds.midX + (pan.x-renderedPan.x*ratio)*bounds.width,
                             y:bounds.midY + (pan.y-renderedPan.y*ratio)*bounds.height)
        return CGRect(x:center.x-bounds.width*ratio/2,y:center.y-bounds.height*ratio/2,
                      width:bounds.width*ratio,height:bounds.height*ratio)
    }
    static func rotationFit(radius: Double, aspect: Double) -> Double {
        fit(projectedWidth:2*radius,projectedHeight:2*radius,aspect:aspect)
    }
    static func thumbnailReplySize(image: CGSize, maximum: CGSize, scale: CGFloat) throws -> CGSize {
        guard scale.isFinite, scale > 0, image.width > 0, image.height > 0,
              maximum.width.isFinite, maximum.height.isFinite, maximum.width >= 1, maximum.height >= 1 else { throw PreviewError.invalidImage }
        // Bound logical dimensions independently from the source raster.
        let cap = min(512,1024/scale)
        guard cap >= 1 else { throw PreviewError.invalidImage }
        let factor = min(min(maximum.width,cap)/image.width,min(maximum.height,cap)/image.height)
        return CGSize(width:max(1,floor(image.width*factor)),height:max(1,floor(image.height*factor)))
    }
    static let toolpathBackground: CGFloat = 0.08
    // Only near-black filaments need a contour on the dark neutral canvas.
    static func outlineTone(_ luminance: CGFloat) -> CGFloat? {
        guard luminance <= 0.16 else { return nil }
        return 0.55
    }
}
