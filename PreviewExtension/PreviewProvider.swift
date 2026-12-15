import FITSKit
import QuickLookUI
import UniformTypeIdentifiers

final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let reply = QLPreviewReply(dataOfContentType: .html, contentSize: CGSize(width: 900, height: 900)) { reply in
            var attachments: [String: QLPreviewReplyAttachment] = [:]
            let page = PreviewPage(options: .fromApp()) { png, name in
                attachments[name] = QLPreviewReplyAttachment(data: png, contentType: .png)
                return "cid:\(name)"
            }
            let html = page.html(for: url)
            reply.attachments = attachments
            return Data(html.utf8)
        }
        reply.stringEncoding = .utf8
        reply.title = url.lastPathComponent
        return reply
    }
}
