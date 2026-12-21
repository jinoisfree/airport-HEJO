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

struct SecureScreenView: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    @Binding var value: String
    @Binding var enlarged: Bool
    let expanded: Bool
    let refresh: () -> Void

    var body: some View {
        let sending = center.sending.contains(item.id)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("전용 인증 화면", systemImage: "lock.shield").font(.headline)
                Spacer()
                if expanded {
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        Text(SecureInputCenter.remainingText(expires: item.expires, now: tick.date))
                            .monospacedDigit()
                    }
                }
                Button(expanded ? "카드로 돌아가기" : "확대") {
                    enlarged = !expanded
                }
                .accessibilityIdentifier("chat.secureInput.screen.zoom")
            }
            Group {
                if sending {
                    ProgressView("보내는 중")
                } else {
                    switch center.screens[item.id] {
                    case .confirm(let origin, let confirmationID):
                        VStack(spacing: 12) {
                            Label("사이트 주소가 바뀌었습니다", systemImage: "lock.fill").font(.headline)
                            SecureScreenOrigin(origin: origin)
                            Text("확인할 때까지 화면과 입력이 잠깁니다. 모르는 주소라면 요청을 취소하세요.")
                            Button("이 주소에서 계속") {
                                Task { await center.approveScreen(item, origin: origin, confirmationID: confirmationID) }
                            }
                            .accessibilityIdentifier("chat.secureInput.screen.approve")
                            .disabled(loading)
                        }
                    case .ready(let frame, _):
                        SecureScreenContent(center: center, item: item, frame: frame, value: $value,
                                            expanded: expanded, loading: loading)
                    case .loading:
                        ProgressView("인증 화면을 불러오는 중")
                    case .message(let message):
                        Text(message).accessibilityIdentifier("chat.secureInput.screen.status")
                    case nil:
                        Text(center.notice ?? "새 화면을 받아 주세요.")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil)
            if expanded { Text(SecureInputCenter.privacyNote).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Button("새 화면", systemImage: "arrow.clockwise", action: refresh)
                .disabled(loading)
                .accessibilityIdentifier("chat.secureInput.screen.refresh")
                Spacer()
                Button("요청 취소", role: .destructive) { Task { await center.cancel(item) } }
                    .accessibilityIdentifier("chat.secureInput.screen.cancel")
                Button("완료") { Task { await center.finish(item) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasFrame || loading)
                    .accessibilityIdentifier("chat.secureInput.screen.done")
            }
            .disabled(sending)
        }
        .controlSize(expanded ? .regular : .small)
        .privacySensitive()
    }

    private var loading: Bool {
        center.refreshingScreens.contains(item.id)
    }

    private var hasFrame: Bool {
        if case .ready = center.screens[item.id] { return true }
        return false
    }
}

private struct SecureScreenOrigin: View {
    let origin: String

    var body: some View {
        Text(verbatim: origin).font(.body.monospaced().bold())
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("chat.secureInput.screen.origin")
    }
}

private struct SecureScreenContent: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    let frame: SecureScreenFrame
    @Binding var value: String
    let expanded: Bool
    let loading: Bool

    var body: some View {
        VStack(spacing: 10) {
            SecureScreenOrigin(origin: frame.origin)
            Text("주소를 확인한 뒤 사이트 입력칸을 누르고 문자를 보내세요.")
            if let image = NSImage(data: frame.png) {
                GeometryReader { proxy in
                    let pixels = CGSize(width: frame.width, height: frame.height)
                    let rect = SecureScreenLayout.fitted(pixels, in: proxy.size)
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .background(.black.opacity(0.08))
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let point = SecureScreenLayout.normalized(location, in: rect) else { return }
                            send(.click(point))
                        }
                        .accessibilityLabel("사이트 인증 화면")
                        .accessibilityHint("화면에서 누른 위치에 한 번 클릭을 보냅니다.")
                        .accessibilityIdentifier("chat.secureInput.screen.image")
                        .allowsHitTesting(!loading)
                }
                .frame(height: expanded ? nil : 170)
                HStack {
                    Button("위로", systemImage: "arrow.up") { send(.scroll(-400)) }
                        .disabled(loading)
                        .accessibilityIdentifier("chat.secureInput.screen.up")
                    Button("아래로", systemImage: "arrow.down") { send(.scroll(400)) }
                        .disabled(loading)
                        .accessibilityIdentifier("chat.secureInput.screen.down")
                    Spacer()
                    Text(loading ? "갱신 중" : "자동 갱신").font(.caption)
                }
                HStack {
                    SecureField("선택한 사이트 입력칸에 보낼 문자", text: $value)
                        .textContentType(nil)
                        .autocorrectionDisabled()
                        .privacySensitive()
                        .onSubmit(submit)
                        .accessibilityIdentifier("chat.secureInput.screen.field")
                    Button("문자 보내기", action: submit)
                        .disabled(!valid || loading)
                        .accessibilityIdentifier("chat.secureInput.screen.send")
                }
                if !value.isEmpty && !valid {
                    Text(SecureInputCardRules.formatHint(.text)).font(.caption)
                }
            } else {
                Text(SecureInputCenter.screenUnavailable)
            }
        }
    }

    private var valid: Bool { SecureInputRequest.isValidValue(value, mode: .text) }

    private func submit() {
        guard valid else { return }
        send(.text(value))
    }

    private func send(_ input: SecureInputCenter.ScreenInput) {
        guard !loading else { return }
        value = ""
        Task { [center, item, frameID = frame.frameID] in
            await center.applyScreen(item, frameID: frameID, input: input)
        }
    }
}
