import HejoCore
import ImageIO
import SwiftUI

@MainActor @Observable
final class BrowserPreview {
    private(set) var frame: CGImage?
    /// 지금 보이는 화면의 주인 프로필(헤드 또는 위임받은 직원). 서버가 알려 주지 않으면 nil.
    private(set) var profile: String?
    private(set) var collapsed = false
    @ObservationIgnored private var generation = 0
    var paused = false

    func toggleCollapse() {
        collapsed.toggle()
        clear()
    }

    func clear() {
        generation += 1
        frame = nil
        profile = nil
        paused = false
    }

    func refresh(_ fetch: () async throws -> Data?) async {
        await refreshFrame { try await fetch().map { BrowserPreviewFrame(jpeg: $0) } }
    }

    func refreshFrame(_ fetch: () async throws -> BrowserPreviewFrame?) async {
        guard !collapsed, !Task.isCancelled else { return }
        let started = generation
        // 통신 실패도 화면 없음과 같이 처리한다. 마지막 성공 화면을 대신 보여 주지 않는다.
        let result = try? await fetch()
        guard started == generation, !Task.isCancelled else { return }
        // 일시정지 중에도 전용 탭 종료나 권한 상실을 반영한다.
        guard let result, let image = Self.decode(result.jpeg) else {
            clear()
            return
        }
        // 화면 주인이 바뀌면(헤드 → 직원) 일시정지한 이전 주인의 화면을 계속 보이지 않는다.
        if paused, result.profile != profile {
            paused = false
        }
        if !paused {
            frame = image
            profile = result.profile
        }
    }

    /// 작은 화면 위 제목. 주인을 모르면 일반 제목을 쓴다.
    static func title(profile: String?, name: @MainActor (String) -> String) -> String {
        guard let profile else { return "브라우저" }
        return "\(name(profile))의 브라우저"
    }

    private static func decode(_ data: Data) -> CGImage? {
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
    /// 프로필을 표시 이름으로 바꾼다. 호출하는 쪽이 넘기지 않으면 프로필 그대로 보인다.
    var displayName: @MainActor (String) -> String = { $0 }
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
                await preview.refreshFrame {
                    try await client.browserPreviewFrame(topicID: topicID, deliveryID: deliveryID)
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
            Text(BrowserPreview.title(profile: preview.profile, name: displayName))
                .font(.mono(12, .semibold))
                .truncationMode(.tail)
                .accessibilityIdentifier("chat.browserPreview.owner")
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
