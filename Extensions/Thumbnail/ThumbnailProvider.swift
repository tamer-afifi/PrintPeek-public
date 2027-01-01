import QuickLookThumbnailing
import CoreGraphics

final class ThumbnailProvider: QLThumbnailProvider {
    private static let work = ThumbnailWork()
    static func edge(_ request: QLFileThumbnailRequest) throws -> Int {
        guard request.scale.isFinite, request.scale > 0 else { throw GeometryError.invalid }
        let maximum = min(request.maximumSize.width, request.maximumSize.height) * request.scale
        guard maximum.isFinite, maximum >= 1 else { throw GeometryError.invalid }
        return Int(min(512, maximum).rounded(.down))
    }
    static func imageReply(_ image: CGImage, request: QLFileThumbnailRequest) throws -> QLThumbnailReply {
        let size = try PreviewInteraction.thumbnailReplySize(image: CGSize(width: image.width, height: image.height), maximum: request.maximumSize, scale: request.scale)
        return QLThumbnailReply(contextSize: size, drawing: { context in
            context.draw(image, in: CGRect(origin: .zero, size: size))
            return true
        })
    }
    static func meshReply(_ model: ModelGeometry, request: QLFileThumbnailRequest) throws -> QLThumbnailReply {
        try imageReply(MeshThumbnail.render(model, edge: edge(request)), request: request)
    }
    override func provideThumbnail(for request: QLFileThumbnailRequest, _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        do {
            let reply: QLThumbnailReply
            switch request.fileURL.pathExtension.lowercased() {
            case "stl":
                reply = try Self.work.fallback { try STLThumbnail.reply(for: request) }
            case "gcode":
                reply = try Self.work.toolpath {
                    let path = try GCodeReader.readThumbnail(request.fileURL)
                    guard let last = path.layers.indices.last else { throw ToolpathError.unsupported }
                    let size = try Self.edge(request)
                    let image = try ToolpathRasterizer.render(path, layer: last, cumulative: true, width: size, height: size, opaqueBackground: true)
                    return try Self.imageReply(image, request: request)
                }
            default:
                do {
                    reply = try Self.work.embedded {
                        guard let plate = try ProjectPreview.read(request.fileURL, firstOnly: true).first else { throw PreviewError.unsupported }
                        return try Self.imageReply(ThumbnailCrop.trim(plate.image), request: request)
                    }
                } catch PreviewError.unsupported {
                    reply = try Self.work.fallback {
                        let model = try GeometryReader.readThumbnail(request.fileURL)
                        return try Self.meshReply(model, request: request)
                    }
                }
            }
            handler(reply, nil)
        } catch { handler(nil, error) }
    }
}
