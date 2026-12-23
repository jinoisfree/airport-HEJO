import HejoCore
import SwiftUI

// 결과물을 골라 처리하는 것: 고르기 막대와 메뉴. 왼쪽 필터는 `ArtifactSidebar`, 도구줄은 `ArtifactToolbar`, 창은 `ArtifactDialogs`.

extension ArtifactScreenModel {
    /// 화면에 불러온 것 중 그 id의 결과물.
    func loadedArtifacts(_ ids: some Collection<String>) -> [Artifact] {
        let wanted = Set(ids)
        var seen: Set<String> = []
        return (belt.unread + items + [opened?.artifact].compactMap { $0 }).filter { wanted.contains($0.id) && seen.insert($0.id).inserted }
    }

    /// 고른 것을 처리했으면 고르기를 끝낸다(다른 것을 처리했으면 그대로).
    func endSelection(of ids: [String]) {
        if let selection, !selection.isEmpty, selection == Set(ids) { self.selection = nil }
    }
}

/// 고르는 중에 아래에 뜨는 막대. 고르는 중이 아니면 아무것도 그리지 않는다.
struct ArtifactSelectionBar: View {
    @Environment(\.palette) private var palette
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    @Local private var busy = false

    var body: some View {
        if let selection = model.selection {
            let ids = selection.sorted()
            HStack(spacing: 4) {
                Text("\(ids.count)개 고름").font(.system(size: 13, weight: .bold)).padding(.trailing, 10)
                    .accessibilityIdentifier("artifact.bulk.count")
                Group {
                    if model.query.scope == .trash {
                        button("되살리기", "restore") { run { await model.perform(.restore, ids: ids); model.endSelection(of: ids) } }
                    } else {
                        Menu { ArtifactCollectionMenu(ids: ids, model: model, state: state) } label: { label("묶음에 넣기") }
                            .menuStyle(.button).buttonStyle(.hejo).menuIndicator(.hidden)
                            .accessibilityIdentifier("artifact.bulk.collect")
                        button("고정", "pin") { run { await model.perform(.pin, ids: ids); model.endSelection(of: ids) } }
                        button("내보내기", "export") { run { await export(ids) } }
                        button("지우기", "trash") { run { await model.perform(.trash, ids: ids); model.endSelection(of: ids) } }
                    }
                }
                .disabled(ids.isEmpty || busy).opacity(ids.isEmpty || busy ? 0.35 : 1)
                button("취소", "cancel") { model.selection = nil }
            }
            .font(.system(size: 13))
            .foregroundStyle(palette.ink)
            .fixedSize()
            .padding(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 8))
            .background {
                RoundedRectangle(cornerRadius: 12).fill(ArtifactPickColor.solid(palette))
                    .shadow(color: .black.opacity(0.4), radius: 17, y: 14)
            }
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.accent, lineWidth: 1.5).allowsHitTesting(false))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("고른 것 처리")
        }
    }

    private func label(_ title: String) -> some View { Text(title).padding(.horizontal, 8).frame(height: 32) }

    private func button(_ title: String, _ id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { label(title) }.buttonStyle(.hejo).accessibilityIdentifier("artifact.bulk.\(id)")
    }

    private func run(_ job: @escaping @MainActor () async -> Void) {
        guard !busy else { return }
        busy = true
        Task {
            await job()
            busy = false
        }
    }

    /// 압축 파일의 결과는 모델이 아니라 내보내기가 돌려주므로 여기서 알린다. 실패하면 고른 것이 남는다.
    private func export(_ ids: [String]) async {
        do {
            // 고른 뒤 목록을 새로 읽으면 화면에서 빠진 것도 있다.
            let picked = await model.artifacts(ids)
            let result = try await ArtifactExporter().archive(picked, model: model, missing: ids.count - picked.count)
            model.notice = ArtifactNotice(result.message)
            model.endSelection(of: ids)
        } catch is CancellationError {
        } catch {
            model.notice = ArtifactNotice(TerminalErrorText.text(error))
        }
    }
}

/// 결과물 하나의 메뉴(카드의 `···`와 오른쪽 클릭, 열어 보기의 `···`).
struct ArtifactItemMenu: View {
    let artifact: Artifact
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    /// 열어 보기 화면에서는 '열기'와 '내보내기'를 뺀다.
    var inViewer = false

    var body: some View {
        if artifact.trashedAt != nil {
            button("되살리기", "restore") { await model.perform(.restore, ids: [artifact.id]) }
        } else {
            if !inViewer { button("열기", "open") { await model.open(artifact.id) } }
            Button("이름 바꾸기") { state.dialog = .rename(artifact) }.accessibilityIdentifier("artifact.menu.rename")
            button(artifact.pinned ? "고정 풀기" : "고정", "pin") {
                await model.perform(artifact.pinned ? .unpin : .pin, ids: [artifact.id])
            }
            Menu("묶음에 넣기") { ArtifactCollectionMenu(ids: [artifact.id], model: model, state: state) }
                .accessibilityIdentifier("artifact.menu.collect")
            Divider()
            Button("다른 대화에서 쓰기") { state.dialog = .use(artifact) }
                .disabled(artifact.protected).accessibilityIdentifier("artifact.menu.use")
            if artifact.protected {
                Text("개인 기억을 참고한 결과물이라 쓸 수 없어요").accessibilityIdentifier("artifact.menu.use.reason")
            }
            if !inViewer {
                Menu("내보내기") { ArtifactExportMenu(artifact: artifact, model: model) }.accessibilityIdentifier("artifact.menu.export")
            }
            button("대화로 가기", "topic") { if let topic = artifact.topicID { await model.goToTopic(topic) } }
                .disabled(artifact.topicID == nil)
            Divider()
            button("지우기", "trash", role: .destructive) { await model.perform(.trash, ids: [artifact.id]) }
        }
    }

    private func button(
        _ title: String, _ id: String, role: ButtonRole? = nil, action: @escaping @MainActor () async -> Void
    ) -> some View {
        Button(title, role: role) { Task { await action() } }.accessibilityIdentifier("artifact.menu.\(id)")
    }
}

/// '묶음에 넣기' 차림표의 내용.
struct ArtifactCollectionMenu: View {
    let ids: [String]
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState

    var body: some View {
        ForEach(model.collections) { collection in
            // 모두 들어 있으면 체크가 붙고, 누르면 뺀다.
            Toggle(collection.name, isOn: Binding(get: { holdsAll(collection.id) }, set: { _ in toggle(collection.id) }))
                .accessibilityIdentifier("artifact.collect.\(collection.id)")
        }
        if !model.collections.isEmpty { Divider() }
        Button("새 묶음") { state.dialog = .newCollection(adding: ids) }.accessibilityIdentifier("artifact.collect.new")
    }

    private func holdsAll(_ collection: String) -> Bool {
        let found = model.loadedArtifacts(ids)
        return !ids.isEmpty && found.count == Set(ids).count && found.allSatisfy { $0.collectionIDs.contains(collection) }
    }

    private func toggle(_ collection: String) {
        let action: ArtifactBatchAction = holdsAll(collection) ? .uncollect : .collect
        Task {
            await model.perform(action, ids: ids, collectionID: collection)
            model.endSelection(of: ids)
        }
    }
}
