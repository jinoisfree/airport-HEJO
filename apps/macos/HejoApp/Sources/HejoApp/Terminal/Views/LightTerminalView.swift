import SwiftUI

/// 전체 패널의 같은 모델과 조작부를 사용한다. 대상 확인 전에는 직원 대화나 입력창을 만들지 않는다.
struct LightTerminalView: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var confirmDiscard = false

    var body: some View {
        ZStack(alignment: .top) {
            GridBackground()
            VStack(spacing: 0) {
                TopBarView(model: model)
                LightHeader(model: model)
                    .frame(height: ControlRoomBox.height)
                    .padding(12)
                GeometryReader { viewport in
                    if model.lightReady {
                        ChatView(model: model)
                            .frame(width: viewport.size.width, height: viewport.size.height)
                    } else {
                        connectionCard
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            if model.overlay == .newTopic, model.lightReady {
                ZStack {
                    Color.black.opacity(0.6).onTapGesture { model.submit(.tapOverlayBackground) }
                    VStack(alignment: .leading, spacing: 8) {
                        if let warning = model.newTopicHeadWarning {
                            Text(warning).font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
                        }
                        TopicStartCardView(model: model)
                    }
                    .padding(16)
                    .frame(maxWidth: TopicStartCardView.width)
                    .foregroundStyle(palette.cardInk)
                    .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 16))
                    .padding(12)
                }
                .padding(.top, 56)
            } else if model.overlay != nil && model.lightReady {
                OverlayHost(model: model)
            }
        }
        .environment(\.isLightTerminal, true)
    }

    private var connectionCard: some View {
        VStack(spacing: 12) {
            if model.lightHeadLoading || model.phase == .connecting {
                ProgressView().controlSize(.small)
                Text("관제실에 연결하는 중…")
            } else if !model.phase.isConnected {
                Image(systemName: "network.slash")
                Text("서버 연결을 확인해 주세요.")
                Button("다시 연결") { model.reconnect() }
                Button("전체 모드에서 연결 설정 열기") { model.openFullForSettings() }
            } else {
                Image(systemName: "airplane.departure")
                Text(model.lightHeadFailure ?? "관제실을 확인해 주세요.")
                Button("다시 읽기") { model.retryLightHead() }
                if model.overlay == nil {
                    Button("관제실 설정 열기") { model.openFullControlSettings() }
                } else {
                    // 닫기 전 작성 중이던 카드는 재확인 전까지 가린다. 설정 이동을 위해 자동으로 버리지 않는다.
                    Text("관제실을 다시 확인하면 작성 중이던 화면으로 돌아갑니다.")
                    Button("작성 화면 닫기") {
                        if model.topicStart?.hasContent == true { confirmDiscard = true }
                        else { model.overlay = nil }
                    }
                    .disabled(model.topicStart?.isSending == true)
                    .alert("작성 중인 새 주제를 닫을까요?", isPresented: $confirmDiscard) {
                        Button("계속 작성", role: .cancel) {}
                        Button("초안 삭제", role: .destructive) { model.overlay = nil }
                    } message: {
                        Text("새 주제에 작성한 글과 첨부가 사라집니다.")
                    }
                }
            }
        }
        .multilineTextAlignment(.center)
        .font(.system(size: 13))
        .foregroundStyle(palette.cardInk)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder, lineWidth: 1))
    }
}
