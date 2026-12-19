import AppKit
import SwiftUI

/// 설정 > 금고. 예전 별도 창(HEJO Vault)의 내용(`VaultRoot`)을 설정 탭 폭에 맞춰 보인다.
/// 탭이 보일 때 금고를 열고, 사라지면 표시 정보와 진행 중인 요청을 버린다(`VaultSession`).
struct VaultTabView: View {
    let session: VaultSession?
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(SettingsTab.vault.menuTitle).font(.largeTitle.bold())
                Text("직원별 금고").font(.title3).foregroundStyle(palette.dim)
                Spacer(minLength: 0)
            }
            .settingsAnchor(.vault)
            .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 8)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .coordinateSpace(name: "settings.viewport")
        .foregroundStyle(palette.ink)
        .background(VaultHostWindowReader { window in session?.hostWindow = window })
        .onAppear { session?.appear() }
        .onDisappear { session?.disappear() }
    }

    @ViewBuilder private var content: some View {
        if let session {
            if let model = session.model {
                VaultRoot(model: model)
            } else if session.protected {
                ContentUnavailableView("화면이 잠겨 금고를 닫았습니다", systemImage: "lock",
                    description: Text("잠금을 해제한 뒤 금고를 다시 열어 주세요."))
            } else {
                VStack(spacing: 12) {
                    ContentUnavailableView(session.notice ?? "금고가 닫혀 있습니다", systemImage: "lock.shield")
                    Button("금고 다시 열기") { session.open() }
                        .accessibilityIdentifier("settings.vault.reopen")
                }
            }
        } else {
            ContentUnavailableView(VaultSession.loginRequired, systemImage: "lock.shield")
        }
    }
}

/// 금고 탭을 품은 창을 알려 준다(시트가 열려 있는지 판단하는 데만 쓴다).
private struct VaultHostWindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView { Reader(found: found) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Reader: NSView {
        let found: (NSWindow?) -> Void
        init(found: @escaping (NSWindow?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { found(window) }
        }
    }
}
