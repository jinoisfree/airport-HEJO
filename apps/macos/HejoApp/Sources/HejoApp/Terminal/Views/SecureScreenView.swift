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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let sending = center.sending.contains(item.id)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("전용 인증 화면", systemImage: "lock.shield").font(.headline)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    Text(SecureInputCenter.remainingText(expires: item.expires, now: tick.date))
                        .monospacedDigit()
                }
            }
            Group {
                if sending {
                    ProgressView("보내는 중")
                } else {
                    switch center.screens[item.id] {
                    case .start(let token):
                        SecureScreenStart(center: center, item: item, token: token).id(token)
                    case .confirm(let origin, let confirmationID):
                        VStack(spacing: 12) {
                            Label("사이트 주소가 바뀌었습니다", systemImage: "lock.fill").font(.headline)
                            SecureScreenOrigin(origin: origin)
                            Text("확인할 때까지 화면과 입력이 잠깁니다. 모르는 주소라면 요청을 취소하세요.")
                            Button("이 주소에서 계속") {
                                Task { await center.approveScreen(item, origin: origin, confirmationID: confirmationID) }
                            }
                            .accessibilityIdentifier("chat.secureInput.screen.approve")
                        }
                    case .ready(let frame, let deadline):
                        SecureScreenContent(center: center, item: item, frame: frame, deadline: deadline)
                            .id(frame.frameID)
                    case .loading:
                        ProgressView("인증 화면을 불러오는 중")
                    case .message(let message):
                        Text(message).accessibilityIdentifier("chat.secureInput.screen.status")
                    case nil:
                        Text(center.notice ?? "새 화면을 받아 주세요.")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(SecureInputCenter.privacyNote).font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("새 화면", systemImage: "arrow.clockwise") {
                    Task { await center.loadScreen(item) }
                }
                .disabled(loading)
                .accessibilityIdentifier("chat.secureInput.screen.refresh")
                Spacer()
                Button("닫기") { dismiss() }
                    .help("인증 요청을 남겨 두고 화면만 닫습니다.")
                Button("요청 취소", role: .destructive) { Task { await center.cancel(item) } }
                    .accessibilityIdentifier("chat.secureInput.screen.cancel")
                Button("완료") { Task { await center.finish(item) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!hasFrame)
                    .accessibilityIdentifier("chat.secureInput.screen.done")
            }
            .disabled(sending)
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 960, minHeight: 420, idealHeight: 680)
        .privacySensitive()
        .task { await center.loadScreen(item) }
        .onDisappear { center.dismissScreen(item) }
    }

    private var loading: Bool {
        if case .loading = center.screens[item.id] { return true }
        return false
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

struct SecureScreenStart: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    let token: Int
    @Local private var address = ""

    static func origin(for address: String) -> String? {
        var value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix("/") { value.removeLast() }
        if !value.lowercased().hasPrefix("https://") { value = "https://" + value }
        guard value.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let origin = value.lowercased()
        return SecureScreenState.isValidOrigin(origin) ? origin : nil
    }

    var body: some View {
        let origin = Self.origin(for: address)
        VStack(alignment: .leading, spacing: 12) {
            Text("격리 창에서 시작").font(.headline)
            Text("기존 탭의 로그인 정보는 가져오지 않습니다. 사이트를 열어 직접 로그인하고 인증할 페이지로 이동하세요.")
            TextField("사이트 도메인 또는 HTTPS 주소", text: $address)
                .textContentType(nil)
                .autocorrectionDisabled()
                .accessibilityIdentifier("chat.secureInput.screen.address")
            if let origin {
                SecureScreenOrigin(origin: origin)
            } else {
                Text("공개 HTTPS 사이트의 도메인만 입력하세요. 경로, 포트, 계정 정보는 제외하세요.")
                    .foregroundStyle(.secondary)
            }
            Button("주소 확인 후 열기") {
                guard let origin else { return }
                address = ""
                Task { [center, item, token] in await center.startScreen(item, token: token, origin: origin) }
            }
            .disabled(origin == nil)
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("chat.secureInput.screen.start")
        }
        .frame(maxWidth: 480)
        .onDisappear { address = "" }
    }
}

private struct SecureScreenContent: View {
    let center: SecureInputCenter
    let item: SecureInputRequest
    let frame: SecureScreenFrame
    let deadline: Date
    @Local private var value = ""

    var body: some View {
        VStack(spacing: 10) {
            SecureScreenOrigin(origin: frame.origin)
            Text("주소를 확인하고 화면에서 직접 이동하세요. 문자는 사이트 입력칸을 먼저 누른 뒤 아래에서 보내세요.")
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
                }
                HStack {
                    Button("위로", systemImage: "arrow.up") { send(.scroll(-400)) }
                        .accessibilityIdentifier("chat.secureInput.screen.up")
                    Button("아래로", systemImage: "arrow.down") { send(.scroll(400)) }
                        .accessibilityIdentifier("chat.secureInput.screen.down")
                    SecureField("선택한 사이트 입력칸에 보낼 문자", text: $value)
                        .textContentType(nil)
                        .autocorrectionDisabled()
                        .privacySensitive()
                        .onSubmit(submit)
                        .accessibilityIdentifier("chat.secureInput.screen.field")
                    Button("문자 보내기", action: submit)
                        .disabled(!valid)
                        .accessibilityIdentifier("chat.secureInput.screen.send")
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        Text("화면 유효 시간 \(max(0, Int(ceil(deadline.timeIntervalSince(tick.date)))))초")
                            .font(.caption.monospacedDigit())
                    }
                }
                if !value.isEmpty && !valid {
                    Text(SecureInputCardRules.formatHint(.text)).font(.caption)
                }
            } else {
                Text(SecureInputCenter.screenUnavailable)
            }
        }
        .task(id: deadline) { [center, item, deadline] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSince(center.now())))) }
            catch { return }
            center.expireScreen(item)
        }
        .onDisappear { value = "" }
    }

    private var valid: Bool { SecureInputRequest.isValidValue(value, mode: .text) }

    private func submit() {
        guard valid else { return }
        send(.text(value))
    }

    private func send(_ input: SecureInputCenter.ScreenInput) {
        value = ""
        Task { [center, item, frameID = frame.frameID] in
            await center.applyScreen(item, frameID: frameID, input: input)
        }
    }
}
