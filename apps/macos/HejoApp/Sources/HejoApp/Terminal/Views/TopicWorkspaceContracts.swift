import SwiftUI

struct TopicRowData: Identifiable, Equatable {
    let id: String
    let title: String
    let preview: String
    let completed: Bool
    let busy: Bool
}

enum TopicListFilter: String, CaseIterable {
    case all = "전체", active = "진행 중", completed = "완료"
}

struct TopicSelection {
    var rows: [TopicRowData]
    var selectedID: String?
    var search: Binding<String>
    var filter: Binding<TopicListFilter>
    var select: (String) -> Void
    var create: () -> Void
    var toggleCompletion: () -> Void
    /// 목록 아래 만들기 단추 문구(금융 창만 "＋ New Topic"으로 바꾼다).
    var createTitle = "＋ New Project"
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
