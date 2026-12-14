import HejoCore
import SwiftUI

struct MessageAttachmentsView: View {
    let attachments: [Attachment]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(attachments) { attachment in
                let isImage = attachment.kind == .image
                HStack(spacing: 6) {
                    Image(systemName: isImage ? "photo" : "doc")
                    Text(verbatim: attachment.name).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                .help(attachment.name)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(isImage ? "첨부 이미지" : "첨부 파일") \(attachment.name)")
            }
        }
    }
}
