import HejoCore
import SwiftUI

struct LightHeader: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var showingInfo = false
    @Local private var list: LightTopicSummary.ListKind?
    @Local private var query = ""

    var body: some View {
        let summary = model.lightTopicSummary
        GeometryReader { proxy in
            let gap: CGFloat = 12
            let width = max(0, proxy.size.width - gap)
            let picture = min(TerminalColumnLayout.gatesWidth, width * 0.48)
            HStack(spacing: gap) {
                ControlRoomBox(model: model, collapsible: true).frame(width: picture)
                VStack(spacing: 8) {
                    headInfo
                    HStack(spacing: 6) {
                        counter(.running, count: summary.runningCount, tint: palette.ok)
                        counter(.waiting, count: summary.waitingCount, tint: palette.accent)
                    }
                    .disabled(!model.lightReady)
                    topicButtons.disabled(!model.lightReady)
                }
                .frame(width: width - picture)
            }
            .buttonStyle(.hejo(.row))
        }
        .frame(height: ControlRoomBox.height)
        .onChange(of: model.avatars.generation) { _, _ in
            showingInfo = false
            list = nil
            query = ""
        }
        .onChange(of: model.lightReady) { _, ready in if !ready { list = nil } }
    }

    private var headName: String {
        guard model.phase.isConnected else { return "관제실" }
        if model.lightHeadLoading { return "헤드 확인 중" }
        if model.lightHeadUnassigned { return "헤드 미지정" }
        if model.lightHeadFailure != nil { return "조회 실패" }
        guard let head = model.head else { return "관제실" }
        guard head.isAssigned else { return "헤드 미지정" }
        guard model.lightReady else { return "관제실" }
        return model.headProject?.members.first { $0.profile == head.profile }?.displayNameOrProfile ?? head.profile
    }

    private var connection: (label: String, color: Color) {
        switch model.phase {
        case .connecting: return ("연결 중", palette.dim)
        case .authRequired: return ("로그인 필요", palette.accent)
        case .disconnected: return ("연결 실패", palette.accent)
        case .connected:
            switch model.eventStream {
            case .idle: return ("연결 중", palette.dim)
            case .live: return ("연결됨", palette.ok)
            case .reconnecting: return ("재연결 중", palette.accent)
            case .stopped: return ("실시간 끊김", palette.accent)
            }
        }
    }

    private var headInfo: some View {
        Button { showingInfo = true } label: {
            HStack(spacing: 5) {
                Text(headName).font(.system(size: 14, weight: .bold)).lineLimit(1)
                Spacer(minLength: 0)
                Circle().fill(connection.color).frame(width: 6, height: 6)
                Text(connection.label).font(.system(size: 11, weight: .medium)).fixedSize()
            }
            .padding(.horizontal, 9).frame(height: 38)
        }
        .roomBox(radius: 10)
        .help("\(headName) · \(model.connectionText.label)")
        .accessibilityLabel("헤드 정보 및 연결 상태, \(headName), \(connection.label)")
        .popover(isPresented: $showingInfo) {
            VStack(alignment: .leading, spacing: 10) {
                Text(headName).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(model.connectionText.label)
                if model.phase.isConnected {
                    Text("실시간 갱신 · \(connection.label)")
                    if let failure = model.lightHeadFailure { Text(failure) }
                    if !model.lightHeadLoading && !model.lightReady {
                        Button("다시 읽기") { showingInfo = false; model.retryLightHead() }
                    }
                    Button("전체에서 관제실 설정 열기") { showingInfo = false; model.openFullControlSettings() }
                } else if model.phase != .connecting {
                    Button("다시 연결") { showingInfo = false; model.submit(.reconnect) }
                    Button("전체에서 연결 설정 열기") { showingInfo = false; model.openFullForSettings() }
                }
            }
            .foregroundStyle(palette.ink)
            .padding(16).frame(width: 264, alignment: .leading).background(palette.background)
            .onExitCommand { showingInfo = false }
        }
    }

    private func counter(_ kind: LightTopicSummary.ListKind, count: Int?, tint: Color) -> some View {
        let value = count.map { String($0) } ?? "미확인"
        return Button { list = kind } label: {
            VStack(spacing: 2) {
                Text(kind.rawValue).font(.system(size: 11, weight: .medium))
                Text(value)
                    .font(count == nil ? .system(size: 12, weight: .semibold) : .mono(16, .bold))
                    .foregroundStyle(count == nil ? palette.dim : tint)
            }
            .frame(maxWidth: .infinity).frame(height: 48)
        }
        .roomBox(radius: 10, highlighted: kind == .waiting && (count ?? 0) > 0)
        .accessibilityLabel("\(kind.rawValue) 주제, \(value)")
        .popover(isPresented: presented(kind)) { topicList(kind) }
    }

    private var topicButtons: some View {
        let topic = model.lightReady ? model.selectedTopic : nil
        let title = topic?.title ?? LightTopicSummary.ListKind.topics.rawValue
        return HStack(spacing: 6) {
            Button { list = .topics } label: {
                HStack(spacing: 4) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                }
                .padding(.horizontal, 9).frame(height: 36)
            }
            .roomBox(radius: 10)
            .help(topic.map { "\($0.flightCode) · \($0.title)" } ?? "주제 선택 및 검색")
            .accessibilityLabel("주제 선택 및 검색, \(title)")
            .popover(isPresented: presented(.topics)) { topicList(.topics) }
            Button { model.startLightTopic() } label: {
                Image(systemName: "plus").font(.system(size: 14, weight: .semibold)).frame(width: 36, height: 36)
            }
            .roomBox(radius: 10)
            .help("새 주제").accessibilityLabel("새 주제")
        }
    }

    private func presented(_ kind: LightTopicSummary.ListKind) -> Binding<Bool> {
        Binding(get: { list == kind }, set: { visible in
            if visible { list = kind }
            else if list == kind { list = nil }
        })
    }

    private func topicList(_ kind: LightTopicSummary.ListKind) -> some View {
        LightTopicList(model: model, kind: kind, query: $query) { list = nil }
    }
}
