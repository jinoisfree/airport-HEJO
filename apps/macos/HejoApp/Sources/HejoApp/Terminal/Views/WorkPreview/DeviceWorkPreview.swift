import SwiftUI

struct DeviceWorkPreview: View {
    @Environment(\.palette) private var palette
    @Local private var collapsed = false
    private let activity = DeviceActivityModel.shared
    private let topicID: String?
    private let deliveryID: String?

    init(topicID: String? = nil, deliveryID: String? = nil) {
        self.topicID = topicID
        self.deliveryID = deliveryID
    }

    // 펫 패널은 기기 전체를, 대화는 해당 전달만 표시한다.
    func current(in model: DeviceActivityModel) -> DevicePreview? {
        guard model.state == .running, let preview = model.preview else { return nil }
        let item = preview.request
        guard (topicID == nil && deliveryID == nil) ||
              (topicID == item.topicID && deliveryID == item.deliveryID) else { return nil }
        return preview
    }

    var body: some View {
        if let preview = current(in: activity) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        collapsed.toggle()
                    } label: {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(collapsed ? "작업 펼치기" : "작업 접기")
                    Text(DeviceActivity.title(for: preview.request.location))
                        .font(.headline)
                    Text(preview.request.profile).lineLimit(1)
                    Spacer(minLength: 0)
                    Button("중단", role: .destructive) { [id = preview.request.id] in
                        guard current(in: activity)?.request.id == id else { return }
                        activity.stop()
                    }
                    .fixedSize()
                }
                if !collapsed {
                    if preview.request.location == "isolated" {
                        Text("서버와 같은 로그인 세션").font(.caption)
                        DeviceWindowPreview(activity: activity, requestID: preview.request.id)
                            .id(preview.request.id)
                    }
                    Text(operation(preview.request.op)).font(.subheadline.bold())
                    if !preview.text.isEmpty {
                        Text(verbatim: preview.text).font(.mono(12))
                            .lineLimit(2).truncationMode(.middle).privacySensitive()
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: 408, alignment: .leading)
            .foregroundStyle(palette.cardInk)
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.agentBubbleBorder))
        }
    }

    private func operation(_ op: String) -> String {
        switch op {
        case "read": "파일 읽기"
        case "write": "파일 쓰기"
        case "command": "명령 실행"
        case "observe": "화면 요소 확인"
        case "click": "클릭"
        case "type": "텍스트 입력"
        default: "작업 중"
        }
    }
}
