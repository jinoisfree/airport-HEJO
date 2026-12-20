import HejoCore
import ImageIO
import SwiftUI

@MainActor @Observable
final class BrowserPreview {
    private(set) var frame: CGImage?
    private(set) var collapsed = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let decode: @Sendable (Data) -> CGImage?
    var paused = false

    init(decode: @escaping @Sendable (Data) -> CGImage? = BrowserPreview.decodeThumbnail) {
        self.decode = decode
    }

    func toggleCollapse() {
        collapsed.toggle()
        clear()
    }

    func clear() {
        generation += 1
        frame = nil
        paused = false
    }

    func refresh(_ fetch: () async throws -> Data?) async {
        guard !collapsed, !Task.isCancelled else { return }
        let started = generation
        // 통신 실패도 화면 없음과 같이 처리한다. 마지막 성공 화면을 대신 보여 주지 않는다.
        let data = try? await fetch()
        guard started == generation, !Task.isCancelled else { return }
        // 그림 풀기는 메인 스레드 밖에서 하고, 그동안 사라짐·접기·취소가 있었으면 결과를 버린다.
        var image: CGImage?
        if let data {
            let decode = self.decode
            image = await Task.detached(priority: .userInitiated) { decode(data) }.value
            guard started == generation, !Task.isCancelled else { return }
        }
        // 일시정지 중에도 전용 탭 종료나 권한 상실을 반영한다.
        guard let image else {
            clear()
            return
        }
        if !paused { frame = image }
    }

    nonisolated static func decodeThumbnail(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // 압축 파일 크기와 별도로 표시용 비트맵도 제한한다.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1700,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

struct BrowserPreviewView: View {
    let client: PluginClient
    let topicID: String
    let deliveryID: String
    @Environment(\.palette) private var palette
    @Local private var preview = BrowserPreview()
    @Local private var enlarged = false

    var body: some View {
        VStack(spacing: 0) {
            if preview.collapsed || preview.frame != nil {
                VStack(spacing: 0) {
                    toolbar(expanded: false)
                    if let frame = preview.frame {
                        Image(decorative: frame, scale: 1)
                            .resizable().scaledToFit()
                            .frame(maxHeight: 230)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: 408)
                .background(palette.agentBubble)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.agentBubbleBorder))
                .padding(.bottom, 4)
                .popover(isPresented: $enlarged) {
                    VStack(spacing: 0) {
                        toolbar(expanded: true)
                        if let image = preview.frame {
                            Image(decorative: image, scale: 1)
                                .resizable().scaledToFit()
                                .frame(width: 850, height: 480)
                                .allowsHitTesting(false)
                        }
                    }
                    .background(palette.agentBubble)
                }
            }
        }
        .task(id: preview.collapsed) {
            while !Task.isCancelled && !preview.collapsed {
                await preview.refresh {
                    try await client.browserPreview(topicID: topicID, deliveryID: deliveryID)
                }
                if preview.frame == nil { enlarged = false }
                do { try await Task.sleep(for: .milliseconds(1500)) }
                catch { return }
            }
        }
        .onDisappear {
            enlarged = false
            preview.clear()
        }
    }

    private func toolbar(expanded: Bool) -> some View {
        HStack(spacing: 6) {
            if !expanded {
                control(preview.collapsed ? "펼치기" : "접기", preview.collapsed ? "chevron.right" : "chevron.down") {
                    enlarged = false
                    preview.toggleCollapse()
                }
            }
            Text("EGO Lite").font(.mono(12, .semibold))
            Text(preview.paused ? "일시정지" : "읽기 전용").font(.caption)
            Spacer(minLength: 0)
            if !preview.collapsed {
                control(preview.paused ? "미리보기 재개" : "미리보기 일시정지",
                        preview.paused ? "play.fill" : "pause.fill") {
                    preview.paused.toggle()
                }
                control(expanded ? "축소" : "확대", expanded ? "arrow.down.right.and.arrow.up.left"
                                                         : "arrow.up.left.and.arrow.down.right") {
                    enlarged = !expanded
                }
            }
        }
        .lineLimit(1)
        .foregroundStyle(palette.cardInk)
        .padding(6)
    }

    private func control(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}
