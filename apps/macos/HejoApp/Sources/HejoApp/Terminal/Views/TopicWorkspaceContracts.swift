import SwiftUI
import HejoCore

struct TopicPinMenuItem: View {
    let model: TerminalModel
    let topic: Topic

    var body: some View {
        Button(topic.pinOrder == nil ? "고정" : "고정 해제") {
            Task { await model.setTopicPinned(topic, pinned: topic.pinOrder == nil) }
        }
        .disabled(topic.archived)
    }
}

/// 고정한 줄의 작은 핀.
struct TopicPinMark: View {
    static let label = "고정됨"
    var color = TerminalPalette.boardAmber

    var body: some View {
        Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(color)
            .rotationEffect(.degrees(28)).accessibilityLabel(Self.label)
    }
}

struct TopicRowData: Identifiable, Equatable {
    let id: String
    let title: String
    let preview: String
    let completed: Bool
    let busy: Bool
    /// 보관된 주제(개발실만 쓴다). 보관 탭에만 보이고 진행 표시가 없다.
    var archived: Bool = false
    var pinned: Bool = false
}

enum TopicListFilter: String, CaseIterable {
    case all = "전체", active = "진행 중", completed = "완료", archived = "보관"

    /// 보관 탭이 없는 기본 탭 줄(금융·일반 채팅).
    static let standard: [TopicListFilter] = [.all, .active, .completed]

    /// 탭 글자. 탭이 넷인 화면(개발실)은 짧은 표기를 쓴다.
    func label(short: Bool) -> String { short && self == .active ? "진행" : rawValue }
}

/// 메뉴를 연 행과 확인 후 실행할 동작을 함께 보관한다. 현재 선택을 다시 읽어 대상을 고르지 않는다.
struct TopicDeletionTarget: Identifiable {
    let id: String
    let title: String
    let detail: String
    /// 시크릿 대화다. Hermes 기록까지 지운다고 알린다.
    var secret = false
    /// 확인창을 열기 전에 읽는 덧붙임 줄(남는 고정 아티팩트). 없으면 바로 연다.
    var note: (@MainActor () async -> String?)?
    let confirm: @MainActor () -> Void
}

struct TopicSelection {
    var rows: [TopicRowData]
    var selectedID: String?
    var search: Binding<String>
    var filter: Binding<TopicListFilter>
    /// 이 화면이 보이는 탭. 기본은 보관 없는 세 탭이다.
    var filters: [TopicListFilter] = TopicListFilter.standard
    var shortLabels = false
    var select: (String) -> Void
    var create: () -> Void
    var toggleCompletion: () -> Void
    /// 목록 아래 만들기 단추 문구(금융 창만 "＋ New Topic"으로 바꾼다).
    var createTitle = "＋ New Project"
    var deletionTarget: (@MainActor (String) -> TopicDeletionTarget?)? = nil
    var pinModel: TerminalModel? = nil
}

struct TopicSplit<Content: View, Chat: View>: View {
    let title: String
    let selection: TopicSelection
    @Binding var topicWidth: Double
    @Binding var chatWidth: Double
    @ViewBuilder var content: () -> Content
    @ViewBuilder var chat: () -> Chat

    var body: some View {
        TopicWorkspace(title: title, selection: selection, topicWidth: $topicWidth,
                       chatWidth: $chatWidth, content: content, chat: chat)
    }
}
