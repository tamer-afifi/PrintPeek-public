import AppKit

final class ToolpathView: NSView {
    private(set) var toolpath: Toolpath?
    private(set) var toolColors: [Int:String] = [:]
    private var selectedLayer = 0
    private var cumulative = false
    private struct RenderedFrame { let image: CGImage; let zoom: CGFloat; let pan: CGPoint }
    private var retainedFrame = RetainedFrame<RenderedFrame>()
    private var work: Task<Void,Never>?
    private var requestedSize = CGSize.zero
    private var failed = false
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    func adjustZoom(_ factor: CGFloat) {
        let (next, shifted) = PreviewInteraction.zoom(zoom, factor: factor, offset: offset)
        guard next != zoom else { return }
        zoom = next; offset = shifted
        constrainOffset()
        schedule()
    }
    func resetZoom() { zoom = 1; offset = .zero; schedule() }
    private func constrainOffset() {
        let x = max(0, bounds.width * (zoom - 1) / 2)
        let y = max(0, bounds.height * (zoom - 1) / 2)
        offset.x = min(x, max(-x, offset.x))
        offset.y = min(y, max(-y, offset.y))
    }
    override func scrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaY != 0 else { return }
        adjustZoom(PreviewInteraction.scrollFactor(event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas))
    }
    override func magnify(with event: NSEvent) {
        adjustZoom(max(0.5, min(2, 1 + event.magnification)))
    }
    override func mouseDragged(with event: NSEvent) {
        offset.x += event.deltaX; offset.y -= event.deltaY
        constrainOffset(); schedule()
    }
    override var isFlipped: Bool { false }

    func setToolpath(_ path: Toolpath, colors: [Int:String] = [:]) {
        clear(); toolpath=path; toolColors=colors; schedule()
    }
    func select(layer: Int, cumulative: Bool) {
        guard selectedLayer != layer || self.cumulative != cumulative else { return }
        selectedLayer=layer; self.cumulative=cumulative; schedule(clear: true)
    }
    func clear() {
        _ = retainedFrame.begin(clear: true); work?.cancel(); work=nil
        toolpath=nil; toolColors=[:]; selectedLayer=0; cumulative=false
        requestedSize = .zero; failed=false; resetZoom()
    }
    override func layout() {
        super.layout()
        constrainOffset()
        let size = rasterSize()
        if size != requestedSize { schedule() }
    }
    private func rasterSize() -> CGSize {
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width>=1, bounds.height>=1 else { return .zero }
        let scale=min(window?.backingScaleFactor ?? 1,1024/max(bounds.width,bounds.height))
        return CGSize(width:max(1,floor(bounds.width*scale)),height:max(1,floor(bounds.height*scale)))
    }
    private func schedule(clear: Bool = false) {
        let token=retainedFrame.begin(clear: clear); work?.cancel(); work=nil; failed=false; needsDisplay=true
        let size=rasterSize(); requestedSize=size
        guard let path=toolpath, size != .zero, path.layers.indices.contains(selectedLayer) else { return }
        let layer=selectedLayer, all=cumulative, colors=toolColors
        let magnification = Double(zoom), pan = CGPoint(x:offset.x/bounds.width,y:offset.y/bounds.height)
        work=Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 40_000_000) } catch { return }
            guard !Task.isCancelled else { return }
            let renderer=Task.detached(priority:.userInitiated) {
                try ToolpathRasterizer.render(path,layer:layer,cumulative:all,width:Int(size.width),height:Int(size.height),toolColors:colors,zoom:magnification,pan:pan)
            }
            do {
                let image=try await withTaskCancellationHandler(operation:{try await renderer.value},onCancel:{renderer.cancel()})
                guard let self,self.retainedFrame.token==token,!Task.isCancelled else { return }
                self.retainedFrame.complete(RenderedFrame(image: image, zoom: CGFloat(magnification), pan: pan), token: token);self.work=nil;self.needsDisplay=true
            } catch {
                guard let self,self.retainedFrame.token==token,!Task.isCancelled else { return }
                self.failed=true;self.work=nil;self.needsDisplay=true
            }
        }
    }
    override func draw(_ dirtyRect:NSRect) {
        NSColor(white:PreviewInteraction.toolpathBackground,alpha:1).setFill(); NSBezierPath(rect:bounds).fill()
        if let rendered = retainedFrame.value, let context=NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.clip(to: bounds)
            let pan = CGPoint(x:offset.x/max(1,bounds.width),y:offset.y/max(1,bounds.height))
            context.draw(rendered.image, in: PreviewInteraction.frameRect(bounds:bounds,renderedZoom:rendered.zoom,renderedPan:rendered.pan,zoom:zoom,pan:pan))
            context.restoreGState()
        }
        if toolpath != nil && (retainedFrame.value == nil || failed) {
            let label = failed ? "Toolpath redraw unavailable; adjust view to retry." : "Rendering toolpath…"
            (label as NSString).draw(at:NSPoint(x:12,y:12),withAttributes:[.foregroundColor:NSColor(white:0.85,alpha:1)])
        }
    }
}
