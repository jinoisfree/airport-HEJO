import AppKit
import HejoCore
import SwiftUI

/// 표시와 클릭에 같은 사각형을 쓴다. 원점은 좌상단이고 오른쪽·아래 경계는 포함하지 않는다.
enum SecureScreenLayout {
    static func fitted(_ pixels: CGSize, in container: CGSize) -> CGRect {
        let scale = min(container.width / pixels.width, container.height / pixels.height)
        let width = pixels.width * scale, height = pixels.height * scale
        return CGRect(x: (container.width - width) / 2, y: (container.height - height) / 2,
                      width: width, height: height)
    }

    static func normalized(_ point: CGPoint, in rect: CGRect) -> CGPoint? {
        guard rect.width > 0, rect.height > 0,
              point.x >= rect.minX, point.x < rect.maxX,
              point.y >= rect.minY, point.y < rect.maxY else { return nil }
        return CGPoint(x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
    }
}

/// 일반 확대와 도움 요청은 같은 창과 입력 뷰를 쓴다. 화면 바깥 여백에는 이벤트를 붙이지 않는다.
struct BrowserPreviewCanvas: View {
    let image: CGImage
    let documentID: String?
    let enabled: Bool
    let send: @MainActor (SecureInputCenter.ScreenInput) -> Bool
    let onBlur: @MainActor () -> Void

    var body: some View {
        GeometryReader { proxy in
            let pixels = CGSize(width: image.width, height: image.height)
            let rect = SecureScreenLayout.fitted(pixels, in: proxy.size)
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: rect.width, height: rect.height)
                .overlay {
                    if enabled {
                        BrowserInputReceiver(send: send, onBlur: onBlur).id(documentID)
                    }
                }
                .position(x: rect.midX, y: rect.midY)
                .accessibilityIdentifier("chat.browserPreview.large")
        }
    }
}

/// 직접 조작 요청은 원래 탭이 준비되기를 기다리며 같은 미리보기에서만 표시한다.
struct BrowserHelpPreview: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    @Binding var enlarged: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label("도움이 필요해요", systemImage: "hand.tap").font(.headline)
                Text(verbatim: item.label).lineLimit(2)
                Spacer()
                Button("작게 보기") { enlarged = false }
            }
            Text("지금은 직접 조작이 필요해요. 처리한 뒤 ‘AI에게 권한 넘기기’를 눌러 주세요. 이어서 제가 진행할게요.")
                .fixedSize(horizontal: false, vertical: true)
            Group {
                switch center.screens[item.id] {
                case .confirm(let origin, let id):
                    VStack(spacing: 12) {
                        Text("사이트 주소가 바뀌었습니다. 주소를 확인하세요.")
                        Text(verbatim: origin).font(.body.monospaced().bold())
                        Button("이 주소에서 계속") {
                            Task { await center.approveScreen(item, origin: origin, confirmationID: id) }
                        }.disabled(busy)
                    }
                case .ready(let frame, _):
                    Text(verbatim: frame.origin).font(.body.monospaced().bold())
                    if let image = NSImage(data: frame.png)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                        BrowserPreviewCanvas(image: image, documentID: frame.origin, enabled: true,
                            send: { input in center.directInput(input, item: item, frameID: frame.frameID) },
                            onBlur: { center.discardPending(item.id) })
                    } else {
                        Text(SecureInputCenter.screenUnavailable)
                    }
                case .message(let message):
                    Text(message)
                    Button("화면 다시 확인") { Task { await center.loadScreen(item) } }.disabled(busy)
                case .loading, nil:
                    ProgressView("작업 중인 탭을 확인하고 있습니다")
                }
            }
            Spacer(minLength: 0).frame(maxHeight: ready ? 0 : .infinity)
            Text(SecureInputCenter.screenPrivacyNote).font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("요청 취소", role: .destructive) { Task { await center.cancel(item) } }
                    .disabled(center.sending.contains(item.id))
                Spacer()
                Button("AI에게 권한 넘기기") { Task { await center.finish(item) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ready || busy)
                    .accessibilityIdentifier("chat.secureInput.screen.done")
            }
        }
        .padding(10)
        .foregroundStyle(palette.cardInk)
        .background(palette.agentBubble)
        .privacySensitive()
    }

    private var ready: Bool {
        if case .ready = center.screens[item.id] { return true }
        return false
    }

    private var busy: Bool {
        center.refreshingScreens.contains(item.id) || center.controlling.contains(item.id)
            || center.sending.contains(item.id)
    }
}
