import AppKit
import HejoCore
import ImageIO
import SwiftUI

/// 현재 화면에만 속한다. 동일한 PNG의 식별자가 갱신돼도 다시 디코딩하지 않는다.
struct BrowserFrameImage: Sendable {
    let image: CGImage
    private let png: Data
    private let origin: String

    nonisolated static func prepare(_ state: SecureScreenState, previous: Self?) async -> Self? {
        guard !Task.isCancelled else { return nil }
        let frame: SecureScreenPreview
        switch state {
        case .frame(let current): frame = current.preview
        case .preview(let current): frame = current
        case .waiting, .confirm: return nil
        }
        if let previous, previous.origin == frame.origin, previous.png == frame.png { return previous }
        return decode(frame.png, origin: frame.origin, width: frame.width, height: frame.height)
    }

    nonisolated static func decode(_ data: Data, origin: String, width: Int, height: Int) -> Self? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              image.width == width, image.height == height else { return nil }
        return Self(image: image, png: data, origin: origin)
    }
}

struct BrowserOwnerBadge: View {
    let text: String
    let active: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(active ? palette.ok : palette.accent).frame(width: 6, height: 6)
            Text(verbatim: text).font(.system(size: 11, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(palette.cardInk)
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(palette.agentBubble, in: Capsule())
        .overlay(Capsule().strokeBorder(palette.agentBubbleBorder))
    }
}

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
    let frameID: String?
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
                        BrowserInputReceiver(send: send, onBlur: onBlur, frameID: frameID).id(documentID)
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
        let frame = center.displayFrame(item)
        let decoded = center.decodedScreens[item.id]
        let origin = frame?.origin ?? previewOrigin
        let interactive = ready && frame != nil && decoded != nil && !center.finishing.contains(item.id)
        let document = frame.map { SecureInputCenter.documentKey(origin: $0.origin, frameID: $0.frameID) }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "airplane").foregroundStyle(palette.accent)
                Text(verbatim: item.label).font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).help(item.label)
                Spacer(minLength: 4)
                BrowserOwnerBadge(text: interactive ? "사용자 조작 중" : status, active: interactive)
                Button { enlarged = false } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                }.buttonStyle(.plain).help("작게 보기").accessibilityLabel("작게 보기")
            }
            .padding(.horizontal, 14).frame(height: 40)
            HStack(spacing: 6) {
                Image(systemName: "globe").foregroundStyle(palette.cardSubtle)
                Text(verbatim: origin ?? "브라우저").font(.mono(12, .semibold))
                    .lineLimit(1).truncationMode(.middle).help(origin ?? "")
                Spacer()
                Text("AI 대기 중").font(.system(size: 11)).foregroundStyle(palette.cardSubtle)
            }
            .padding(.horizontal, 14).frame(height: 28)
            .background(palette.agentBubble)
            ZStack {
                palette.background
                if let origin, let decoded {
                    BrowserPreviewCanvas(image: decoded.image, documentID: document ?? origin, frameID: frame?.frameID, enabled: interactive,
                        send: { input in
                            guard let frame else { return false }
                            return center.directInput(input, item: item, frameID: frame.frameID)
                        },
                        onBlur: { center.discardPending(item.id) })
                } else {
                    placeholder
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transaction { $0.animation = nil }
            HStack(spacing: 10) {
                Button("취소", role: .destructive) { Task { await center.cancel(item) } }
                    .disabled(center.sending.contains(item.id))
                if interactive {
                    Text("직접 처리한 뒤 권한을 넘겨주세요.")
                        .font(.system(size: 12, weight: .medium)).lineLimit(2)
                }
                Spacer(minLength: 0)
                Button { Task { await center.finish(item) } } label: {
                    Label("AI에게 권한 넘기기", systemImage: "arrow.right.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TerminalPalette.amberInk)
                        .padding(.horizontal, 12).frame(height: 30)
                        .background(palette.accent, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(!center.canFinishScreen(item))
                .transaction { $0.animation = nil }
                .accessibilityIdentifier("chat.secureInput.screen.done")
            }
            .padding(.horizontal, 14).frame(height: 46)
            Text(SecureInputCenter.screenPrivacyNote)
                .font(.system(size: 11)).foregroundStyle(palette.cardSubtle)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.bottom, 8)
        }
        .foregroundStyle(palette.cardInk)
        .background(palette.cardBackground)
        .privacySensitive()
    }

    private var previewOrigin: String? {
        guard case .preview(let origin) = center.screens[item.id],
              let deadline = center.screenDeadlines[item.id], center.now() < min(deadline, item.expiresAt)
        else { return nil }
        return origin
    }

    private var status: String {
        switch center.screens[item.id] {
        case .preview: return "입력 준비 중"
        case .confirm: return "주소 확인 필요"
        case .message, .ready: return "화면 확인 중"
        default: return "연결 중"
        }
    }

    @ViewBuilder private var placeholder: some View {
        VStack(spacing: 12) {
            switch center.screens[item.id] {
            case .confirm(let origin, let id):
                Text("사이트 주소가 바뀌었습니다. 주소를 확인하세요.")
                Text(verbatim: origin).font(.body.monospaced().bold()).textSelection(.enabled)
                Button("이 주소에서 계속") {
                    Task { await center.approveScreen(item, origin: origin, confirmationID: id) }
                }.disabled(busy)
            case .loading, .waiting, nil:
                ProgressView("작업 중인 탭을 확인하고 있습니다")
            default:
                if case .message(let message) = center.screens[item.id] {
                    Text(message)
                } else {
                    Text(SecureInputCenter.screenUnavailable)
                }
                Button("화면 다시 확인") { Task { await center.loadScreen(item) } }
                    .disabled(center.sending.contains(item.id))
            }
        }.padding(16).foregroundStyle(palette.ink)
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
