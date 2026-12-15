import FITSKit
import QuickLookThumbnailing

final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest,
                                   _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        guard let thumbnail = Thumbnail(url: request.fileURL, maximumSize: request.maximumSize,
                                        scale: request.scale, options: .fromApp()) else {
            // With neither a reply nor an error, the generic icon stays
            handler(nil, nil)
            return
        }
        handler(QLThumbnailReply(contextSize: thumbnail.size) { context in
            // The context is in pixels, not in points
            context.saveGState()
            context.scaleBy(x: request.scale, y: request.scale)
            thumbnail.draw(in: context)
            context.restoreGState()
            return true
        }, nil)
    }
}
