import HejoCore
import ImageIO
import SwiftUI

/// 헤드 채팅의 "카드 입력 허용" 카드. 헤드 또는 직원이 Hermes 금고로 카드를 입력하기 직전에 받은 확인 한 건을 보인다.
/// [허용]·[거절]은 이 Mac의 인증(Touch ID 등)을 거쳐 한 번만 보낸다. 만료되면 카드를 닫는다.
struct VaultConsentCard: View {
    let item: VaultApprovalRequest
    let client: PluginClient
    let head: String
    let state: VaultApprovalState
    var displayName: @MainActor (String) -> String = { $0 }
    @Local private var operation: Task<Void, Never>?
    // 화면은 카드마다 한 번만 그림으로 읽는다. 메모리에만 두고 카드가 사라지면 버린다.
    @Local private var screen: CGImage?
    @Local private var screenRead: String?
    @Environment(\.palette) private var palette

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = Int(context.date.timeIntervalSince1970)
            let seconds = item.expires - now
            if seconds > 0, let consent = item.consent {
                content(consent, seconds: seconds, now: now)
            }
        }
        .task(id: item.id) {
            screen = item.consentScreen.flatMap(Self.decode)
            screenRead = item.id
            // 만료되면 기존 만료 처리로 카드를 닫고 진행 중인 선택을 취소한다.
            let seconds = Double(item.expires) - Date().timeIntervalSince1970
            if seconds > 0 {
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            }
            state.discardExpired(at: Int(Date().timeIntervalSince1970))
        }
        .onDisappear {
            operation?.cancel()
            screen = nil
            screenRead = nil
        }
    }

    private func content(_ consent: VaultChallengeV2, seconds: Int, now: Int) -> some View {
        let working = state.busy || state.selection != nil
        let requester = VaultApprovalRequest.consentRequester(profile: item.profile, head: head,
                                                              displayName: displayName(item.profile))
        return VStack(alignment: .leading, spacing: 6) {
            Label("카드 입력 허용 · \(requester)", systemImage: "creditcard").bold()
            LabeledContent("사이트") { Text(verbatim: consent["origin"]).textSelection(.enabled) }
            LabeledContent("카드") { Text(verbatim: consent["label"]) }
            if let image = screen {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit()
                    .frame(maxWidth: 360, maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .allowsHitTesting(false)
                    .accessibilityLabel("결제 화면")
                    .privacySensitive()
            } else if item.consentScreenNotice != nil || (item.consentScreen != nil && screenRead == item.id) {
                // 해시가 맞아도 그림으로 읽지 못하면 화면이 없는 것과 같이 다룬다.
                Text(item.consentScreenNotice ?? "\(VaultApprovalRequest.consentUnverified) · 받은 화면을 열 수 없습니다.")
                    .foregroundStyle(palette.cardSubtle)
                    .accessibilityIdentifier("chat.vault.consent.noScreen")
            }
            if let captured = VaultApprovalRequest.consentCapturedText(capturedAt: consent.capturedAt, now: now) {
                Text(captured).foregroundStyle(palette.cardSubtle)
                    .accessibilityIdentifier("chat.vault.consent.capturedAt")
            }
            if let stale = VaultApprovalRequest.consentStaleText(capturedAt: consent.capturedAt, now: now) {
                Label(stale, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("chat.vault.consent.stale")
            }
            Text(item.consentGuide)
            HStack {
                Text("만료까지 \(VaultApprovalRequest.remainingText(seconds))")
                    .monospacedDigit().foregroundStyle(palette.cardSubtle)
                Spacer()
                if working {
                    ProgressView().controlSize(.small)
                }
                Button("거절") { decide(.deny) }
                    .accessibilityIdentifier("chat.vault.consent.deny")
                Button("허용") { decide(.approve) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("chat.vault.consent.approve")
            }
            .disabled(working)
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("chat.vault.consent")
    }

    private func decide(_ decision: VaultApprovalState.Decision) {
        guard operation == nil else { return }
        operation = Task {
            await state.decideConsent(item, decision, client: client, head: head)
            operation = nil
        }
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg" else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1200,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
