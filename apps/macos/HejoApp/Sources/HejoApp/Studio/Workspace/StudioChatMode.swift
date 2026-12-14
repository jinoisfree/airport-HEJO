import HejoCore
import SwiftUI

/// 개발 준비가 안 됐을 때(대화 모드)의 화면 조각. 안내 문구·안내 주소는 서버 readiness 값만 쓴다.
extension StudioWorkspaceModel {
    /// 준비 안내 줄의 버튼. 설치 안내는 paseo_missing이면서 서버 주소가 https일 때만 보인다.
    enum ReadinessAction: Equatable {
        case install(URL)
        case guide(URL)

        /// 버튼이 여는 주소. 서버가 준 guide_url 그대로다.
        var url: URL {
            switch self {
            case .install(let url), .guide(let url): url
            }
        }
    }

    /// 준비 안내 줄에 보일 내용. 준비됐거나 readiness를 모르면 nil(안내 줄 없음).
    var readinessNotice: (message: String, action: ReadinessAction?)? {
        guard let readiness, !readiness.isReady else { return nil }
        let action: ReadinessAction? = guideURL.map { readiness.state == "paseo_missing" ? .install($0) : .guide($0) }
        return (readiness.message, action)
    }

    /// 대화 모드 입력창 값. 공통 입력창 그대로이고, 모델·추론 칩은 고를 수 없으며 이유를 보인다.
    func chatComposerBindings() -> ComposerBindings {
        var bindings = composerBindings { _ in }
        bindings.placeholder = "개발 담당에게 물어보기"
        bindings.model = "기본 모델"
        bindings.reasoning = "기본 추론"
        bindings.disabledReason = sendBlocker ?? Self.chatModeNote
        bindings.usage = nil
        bindings.chooseModel = nil
        bindings.chooseReasoning = nil
        bindings.compact = nil
        return bindings
    }
}

/// 대화 모드 입력창. 모양은 개발 입력창과 같은 공통 `SharedComposer`다.
struct StudioChatComposer: View {
    let workspace: StudioWorkspaceModel

    var body: some View {
        SharedComposer(bindings: workspace.chatComposerBindings())
    }
}

/// 채팅 칸 위쪽의 준비 안내 한 줄: 서버 문구, 서버가 준 안내 주소 버튼, 다시 확인.
struct StudioReadinessNotice: View {
    let workspace: StudioWorkspaceModel
    @Environment(\.openURL) private var openURL
    @Environment(\.palette) private var palette

    var body: some View {
        if let notice = workspace.readinessNotice {
            HStack(spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text(verbatim: notice.message).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("studio.readiness.message")
                if let action = notice.action {
                    switch action {
                    case .install:
                        Button("Paseo 설치 안내") { Self.open(action, with: openURL) }
                            .help(action.url.absoluteString)
                            .accessibilityIdentifier("studio.readiness.install")
                    case .guide:
                        Button("안내 보기") { Self.open(action, with: openURL) }
                            .buttonStyle(.link)
                            .help(action.url.absoluteString)
                            .accessibilityIdentifier("studio.readiness.guide")
                    }
                }
                Button("다시 확인") { Task { await workspace.recheckReadiness() } }
                    .disabled(workspace.loading)
                    .accessibilityIdentifier("studio.readiness.recheck")
            }
            .font(.caption).controlSize(.small)
            .foregroundStyle(palette.cardSubtle)
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    /// 안내 버튼의 동작: 서버가 준 주소 하나만 환경의 openURL로 연다.
    static func open(_ action: StudioWorkspaceModel.ReadinessAction, with openURL: OpenURLAction) {
        openURL(action.url)
    }
}
