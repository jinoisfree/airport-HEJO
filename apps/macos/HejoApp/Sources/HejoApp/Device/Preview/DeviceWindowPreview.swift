import SwiftUI

/// 대화와 펫은 각각 보이는 동안만 같은 전달의 한 스트림을 공유한다.
struct DeviceWindowPreview: View {
    let activity: DeviceActivityModel
    let requestID: String
    @Local private var viewer = UUID()
    @Local private var visible = false

    var body: some View {
        Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if visible, activity.request?.id == requestID,
                   let bytes = activity.frameData, let image = NSImage(data: bytes) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .accessibilityLabel("전용 웹 창 미리보기")
                        .privacySensitive()
                } else {
                    Text("전용 창 화면 대기 중").font(.caption).foregroundStyle(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .background(WindowVisibilityReader { visible = $0 })
            .onChange(of: visible) { _, shown in
                activity.setViewing(viewer, visible: shown && activity.request?.id == requestID)
            }
            .onAppear {
                if visible, activity.request?.id == requestID { activity.setViewing(viewer, visible: true) }
            }
            .onDisappear { activity.setViewing(viewer, visible: false) }
    }
}
