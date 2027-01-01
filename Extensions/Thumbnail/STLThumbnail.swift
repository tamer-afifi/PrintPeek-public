import QuickLookThumbnailing
import CoreGraphics

enum STLThumbnail {
    static func reply(for request: QLFileThumbnailRequest) throws -> QLThumbnailReply {
        let model = try STLReader.read(request.fileURL, thumbnail: true)
        return try ThumbnailProvider.meshReply(model, request: request)
    }
}
