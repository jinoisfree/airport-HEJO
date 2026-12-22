import HejoCore
import Observation
import SwiftUI

/// `state.dialog`에 맞는 창을 화면 가운데에 띄운다. 없으면 아무것도 그리지 않는다.
struct ArtifactDialogs: View {
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState

    var body: some View {
        if let dialog = state.dialog {
            Group {
                switch dialog {
                case .create:
                    ArtifactCreateDialog(model: model, state: state)
                case .rename(let artifact):
                    ArtifactNameDialog(
                        title: "이름 바꾸기", label: "이름", initial: artifact.title, limit: ArtifactLimits.title, confirm: "바꾸기",
                        model: model, close: close) { await model.rename(artifact.id, to: $0) }
                case .newCollection(let ids):
                    ArtifactNameDialog(
                        title: "새 묶음", label: "묶음 이름", placeholder: "예: 부모님 생신", limit: ArtifactLimits.collectionName, confirm: "만들기",
                        model: model, close: close
                    ) {
                        guard await model.makeCollection($0, adding: ids) else { return false }
                        model.endSelection(of: ids)
                        return true
                    }
                case .renameCollection(let collection):
                    ArtifactNameDialog(
                        title: "묶음 이름 바꾸기", label: "묶음 이름", initial: collection.name, limit: ArtifactLimits.collectionName,
                        confirm: "바꾸기", model: model, close: close) { await model.renameCollection(collection.id, to: $0) }
                case .deleteCollection(let collection):
                    ArtifactCollectionDeleteDialog(collection: collection, model: model, close: close)
                case .use(let artifact):
                    ArtifactUseDialog(artifact: artifact, model: model, close: close)
                }
            }
            .id(dialog.key)
        }
    }

    private func close() { state.dialog = nil }
}

private extension ArtifactDialog {
    /// 다른 창으로 바뀌면 쓰던 글이 섞이지 않게 하는 이름.
    var key: String {
        switch self {
        case .create: "create"
        case .rename(let artifact): "rename.\(artifact.id)"
        case .newCollection(let ids): "new.\(ids.joined(separator: ","))"
        case .renameCollection(let collection): "renameCollection.\(collection.id)"
        case .deleteCollection(let collection): "deleteCollection.\(collection.id)"
        case .use(let artifact): "use.\(artifact.id)"
        }
    }
}

// MARK: 공통 틀

/// 창 하나의 진행 상태.
@MainActor @Observable
private final class ArtifactDialogWork {
    var busy = false
    var failure: String?
    /// 쓰던 글을 버릴지 묻는 중.
    var confirming = false
    /// 올리면 글 칸으로 커서가 간다.
    var focusRequest = 0

    /// 끝날 때까지 다시 부르지 못한다. 실패하면 모델이 방금 알린 까닭을 창에도 남긴다(알림은 막 아래에서 사라진다).
    func run(_ model: any ArtifactScreenModel, fallback: String, job: @escaping @MainActor () async -> Bool, done: @escaping @MainActor () -> Void) {
        guard !busy else { return }
        busy = true
        failure = nil
        let before = model.notice?.id
        Task {
            let succeeded = await job()
            busy = false
            if succeeded { return done() }
            let notice = model.notice
            failure = notice.flatMap { $0.id == before ? nil : $0.text } ?? fallback
            focusRequest += 1
        }
    }

    func requestClose(dirty: Bool, close: @MainActor () -> Void) {
        guard !busy else { return }
        if confirming { keepWriting() } else if dirty { confirming = true } else { close() }
    }

    func keepWriting() {
        confirming = false
        focusRequest += 1
    }
}

private struct ArtifactDialogConfirm {
    var title: String
    var enabled = true
    var destructive = false
    var action: () -> Void
}

private struct ArtifactDialogShell<Content: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    let work: ArtifactDialogWork
    var dirty = false
    var confirm: ArtifactDialogConfirm?
    /// 글 칸이 없는 창은 '취소'에 커서를 둔다.
    var focusesCancel = false
    let close: @MainActor () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            // 버릴지 묻는 중에 바깥을 또 눌러도 물음이 사라지지 않는다. Esc는 계속 쓰기로 돌아간다.
            ArtifactDialogBackdrop(onClick: { if !work.confirming { requestClose() } }, onEscape: { requestClose() })
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 18, weight: .bold)).padding(.bottom, 14).accessibilityAddTraits(.isHeader)
                content
                if let failure = work.failure {
                    Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 10).accessibilityIdentifier("artifact.dialog.failure")
                }
                footer.padding(.top, 20)
            }
            .font(.system(size: 13))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 24).padding(.vertical, 22)
            .frame(maxWidth: 520, alignment: .leading)
            // 그림자는 바탕에만 준다. 전체에 주면 안쪽 입력칸과 단추에도 하나씩 생긴다.
            .background {
                RoundedRectangle(cornerRadius: 16).fill(ArtifactPickColor.solid(palette))
                    .shadow(color: .black.opacity(0.5), radius: 40, y: 30)
            }
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.line, lineWidth: 1.5).allowsHitTesting(false))
            .contentShape(RoundedRectangle(cornerRadius: 16))
            // 창의 빈 곳을 누른 것이 뒤의 막으로 가지 않게 한다.
            .onTapGesture {}
            .padding(20)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("artifact.dialog")
        }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 8) {
            if work.confirming {
                Text("쓰던 글을 버릴까요?").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                plain("계속 쓰기", "keep", order: 900, focus: true) { work.keepWriting() }
                plain("버리기", "discard", order: 901, tint: TerminalPalette.error) { close() }
            } else {
                if work.busy {
                    ProgressView().controlSize(.small)
                    Text("처리하는 중").foregroundStyle(palette.dim)
                }
                Spacer(minLength: 0)
                plain("취소", "cancel", order: 900, focus: focusesCancel, enabled: !work.busy, action: requestClose)
                if let confirm {
                    ArtifactDialogButton(
                        order: 901, identifier: "artifact.dialog.confirm", name: confirm.title, enabled: confirm.enabled && !work.busy,
                        action: confirm.action
                    ) {
                        Text(confirm.title).font(.system(size: 13, weight: .bold))
                            .foregroundStyle(TerminalPalette.amberInk)
                            .padding(.horizontal, 14).frame(height: 34)
                            .background(confirm.destructive ? TerminalPalette.error : ArtifactPickColor.action, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }
        }
        .frame(minHeight: 34)
    }

    private func plain(
        _ title: String, _ id: String, order: Int, tint: Color? = nil, focus: Bool = false, enabled: Bool = true, action: @escaping () -> Void
    ) -> some View {
        ArtifactDialogButton(
            order: order, identifier: "artifact.dialog.\(id)", name: title, enabled: enabled, focusOnAppear: focus, action: action
        ) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint ?? palette.ink)
                .padding(.horizontal, 14).frame(height: 32)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint ?? palette.line, lineWidth: 1))
        }
    }

    private func requestClose() { work.requestClose(dirty: dirty, close: close) }
}

// MARK: 이름 하나

private struct ArtifactNameDialog: View {
    let title: String
    let label: String
    let placeholder: String
    let initial: String
    let limit: Int
    let confirm: String
    let model: any ArtifactScreenModel
    let close: @MainActor () -> Void
    let save: @MainActor (String) async -> Bool
    @Local private var text: String
    @Local private var work = ArtifactDialogWork()

    init(title: String, label: String, placeholder: String = "", initial: String = "", limit: Int, confirm: String,
         model: any ArtifactScreenModel, close: @escaping @MainActor () -> Void, save: @escaping @MainActor (String) async -> Bool) {
        self.title = title
        self.label = label
        self.placeholder = placeholder
        self.initial = initial
        self.limit = limit
        self.confirm = confirm
        self.model = model
        self.close = close
        self.save = save
        _text = Local(wrappedValue: initial)
    }

    private var name: String { ArtifactPickText.trimmed(text) }
    private var isValid: Bool { !name.isEmpty && ArtifactPickText.over(text, limit: limit) == 0 }

    var body: some View {
        ArtifactDialogShell(
            title: title, work: work, dirty: name != initial,
            confirm: ArtifactDialogConfirm(title: confirm, enabled: isValid, action: submit), close: close
        ) {
            ArtifactDialogTextBox(
                text: text, placeholder: placeholder, label: label, identifier: "artifact.dialog.name", limit: limit,
                isEditable: !work.busy, focusRequest: work.focusRequest,
                onChange: { text = $0; work.confirming = false }, onSubmit: submit)
        }
    }

    private func submit() {
        guard isValid, !work.busy, !work.confirming else { return }
        let name = name
        if name == initial { return close() }
        work.run(model, fallback: "저장하지 못했어요. 다시 시도해 주세요.", job: { await save(name) }, done: close)
    }
}

// MARK: 묶음 지우기

private struct ArtifactCollectionDeleteDialog: View {
    let collection: ArtifactCollection
    let model: any ArtifactScreenModel
    let close: @MainActor () -> Void
    @Local private var work = ArtifactDialogWork()

    var body: some View {
        ArtifactDialogShell(
            title: "묶음을 지울까요?", work: work, confirm: ArtifactDialogConfirm(title: "지우기", destructive: true, action: submit),
            focusesCancel: true, close: close
        ) {
            Text("'\(collection.name)' 묶음만 지워요. 안에 있는 결과물은 그대로 남아요.")
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("artifact.dialog.message")
        }
    }

    private func submit() {
        work.run(model, fallback: "") {
            await model.deleteCollection(collection.id)
            return true
        } done: {
            // 지운 묶음으로 거른 채면 늘 빈 목록이다.
            if model.query.collectionID == collection.id, !model.collections.contains(where: { $0.id == collection.id }) {
                model.query.collectionID = nil
            }
            close()
        }
    }
}

// MARK: 새로 만들기

/// '시작하기'의 다섯 가지.
enum ArtifactStarter: String, CaseIterable, Identifiable {
    case compare = "비교표", page = "한 장 문서", todo = "할 일 목록", interactive = "움직이는 화면", file = "파일"

    var id: String { rawValue }

    var phrase: String {
        switch self {
        case .compare: "두세 가지를 골라 표로 비교해 줘: "
        case .page: "한 장짜리 문서로 정리해 줘: "
        case .todo: "체크할 수 있는 할 일 목록으로 만들어 줘: "
        case .interactive: "눌러 볼 수 있는 화면으로 만들어 줘: "
        case .file: "파일로 만들어 줘: "
        }
    }

    /// 쓰던 글은 지우지 않는다: 앞에 다른 시작 문구가 있으면 그것만 바꾸고, 없으면 앞에 붙인다.
    func apply(to text: String) -> String {
        let old = Self.allCases.first { text.hasPrefix($0.phrase) }
        return phrase + text.dropFirst(old?.phrase.count ?? 0)
    }
}

extension ArtifactCreateDraft {
    /// 창을 열 때의 값. 쓰던 글이 있으면 고른 게이트를 지키고, 없으면 지금 거른 게이트나 맨 앞(관제실)이다.
    @MainActor func seeded(from model: any ArtifactScreenModel) -> ArtifactCreateDraft {
        let known = Set(model.gates.map(\.id))
        let kept = ArtifactPickText.trimmed(text).isEmpty ? nil : projectID
        var next = self
        next.projectID = [kept, model.query.projectID].compactMap { $0 }.first(where: known.contains) ?? model.gates.first?.id
        return next.staffed(from: model)
    }

    /// 고른 직원이 그 게이트에 없으면 그 게이트의 첫 직원으로 바꾼다.
    @MainActor func staffed(from model: any ArtifactScreenModel) -> ArtifactCreateDraft {
        let people = projectID.map(model.people(in:)) ?? []
        var next = self
        if !people.contains(where: { $0.profile == profile }) { next.profile = people.first?.profile }
        return next
    }
}

private struct ArtifactCreateDialog: View {
    @Environment(\.palette) private var palette
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    @Local private var work = ArtifactDialogWork()

    private static let limit = ContractConstants.sendTextMaxChars

    private var draft: ArtifactCreateDraft { state.create }
    private var people: [ArtifactPerson] { draft.projectID.map(model.people(in:)) ?? [] }
    private var isValid: Bool {
        !ArtifactPickText.trimmed(draft.text).isEmpty && ArtifactPickText.over(draft.text, limit: Self.limit) == 0
            && people.contains { $0.profile == draft.profile }
    }

    var body: some View {
        // 쓰던 글은 `state.create`에 남으므로 묻지 않고 닫는다.
        ArtifactDialogShell(
            title: "무엇을 만들까요?", work: work, confirm: ArtifactDialogConfirm(title: "만들기", enabled: isValid, action: submit),
            close: { state.dialog = nil }
        ) {
            ArtifactDialogTextBox(
                text: draft.text, placeholder: "예: 주말에 볼 영화 다섯 편을 표로 비교해 줘", label: "만들 내용",
                identifier: "artifact.create.text", limit: Self.limit, multiline: true, isEditable: !work.busy,
                focusRequest: work.focusRequest, onChange: { state.create.text = $0 })
            VStack(alignment: .leading, spacing: 10) {
                line("시작하기") {
                    ForEach(Array(ArtifactStarter.allCases.enumerated()), id: \.element) { index, starter in
                        option(starter.rawValue, "start.\(index)", order: 100 + index, on: nil) {
                            state.create.text = starter.apply(to: draft.text)
                            work.focusRequest += 1
                        }
                    }
                }
                line("직원") {
                    if people.isEmpty {
                        Text("이 게이트에는 맡길 직원이 없어요.").foregroundStyle(palette.dim).frame(minHeight: 30)
                            .accessibilityIdentifier("artifact.create.nobody")
                    }
                    ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                        option(person.name, "person.\(person.profile)", order: 200 + index, on: draft.profile == person.profile, avatar: person.profile) {
                            state.create.profile = person.profile
                        }
                    }
                }
                line("게이트") {
                    ForEach(Array(model.gates.enumerated()), id: \.element.id) { index, gate in
                        option(gate.name, "gate.\(gate.id)", order: 400 + index, on: draft.projectID == gate.id) {
                            var next = draft
                            next.projectID = gate.id
                            state.create = next.staffed(from: model)
                        }
                    }
                }
            }
            .padding(.top, 12)
        }
        .onAppear { state.create = draft.seeded(from: model) }
    }

    private func line(_ name: String, @ViewBuilder options: () -> some View) -> some View {
        let options = options()
        return HStack(alignment: .top, spacing: 10) {
            Text(name).foregroundStyle(palette.dim).frame(width: 64, height: 30, alignment: .leading)
            // 게이트나 직원이 아주 많아도 창이 화면을 넘지 않는다.
            ArtifactPickCapped(height: 102) {
                ArtifactPickFlow { options }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func option(
        _ name: String, _ id: String, order: Int, on: Bool?, avatar: String? = nil, action: @escaping () -> Void
    ) -> some View {
        ArtifactDialogButton(
            order: order, identifier: "artifact.create.\(id)", name: name, enabled: !work.busy, selected: on, action: action
        ) {
            HStack(spacing: 6) {
                if let avatar { AvatarView(profile: avatar, name: name, size: 16) }
                Text(name).fontWeight(on == true ? .semibold : .regular).lineLimit(1).truncationMode(.tail)
            }
            .padding(.horizontal, 11).frame(height: 30)
            .background(palette.accent.opacity(on == true ? 0.15 : 0), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(on == true ? palette.accent : palette.line, lineWidth: 1))
        }
    }

    private func submit() {
        guard isValid else { return }
        var sent = draft
        sent.text = ArtifactPickText.trimmed(sent.text)
        work.run(model, fallback: "시작하지 못했어요. 다시 시도해 주세요.", job: { await model.create(sent) }) {
            state.create = ArtifactCreateDraft()
            state.dialog = nil
            // '만드는 중'은 거르지 않은 목록의 벨트에만 보인다.
            if !model.query.isUnfiltered { model.query = ArtifactQuery(sort: model.query.sort) }
            state.beltExpanded = true
            state.beltPlayed = false
        }
    }
}

// MARK: 다른 대화에서 쓰기

private struct ArtifactUseDialog: View {
    @Environment(\.palette) private var palette
    let artifact: Artifact
    let model: any ArtifactScreenModel
    let close: @MainActor () -> Void
    @Local private var choices: [ArtifactTopicChoice]?
    @Local private var work = ArtifactDialogWork()

    /// 새 대화가 생길 게이트. 그 결과물의 게이트가 지워졌으면 맨 앞(관제실)이다.
    private var home: ArtifactGate? { model.gates.first { $0.id == artifact.projectID } ?? model.gates.first }

    var body: some View {
        // 대화가 있으면 첫 줄이 커서를 받는다.
        ArtifactDialogShell(title: "어느 대화에서 쓸까요?", work: work, focusesCancel: choices?.isEmpty ?? true, close: close) {
            VStack(alignment: .leading, spacing: 0) {
                if let choices {
                    if choices.isEmpty { note("최근 대화가 없어요.") }
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(choices.enumerated()), id: \.element.id) { index, topic in
                                row(topic.flightCode, topic.title, topic.projectName, "topic.\(topic.id)", order: 1 + index, focus: index == 0) {
                                    use(.topic(topic))
                                }
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: CGFloat(min(choices.count, 7)) * 42)
                } else {
                    note("대화를 불러오는 중이에요.")
                }
                if let home {
                    row("+", "새 대화에서 쓰기", home.name, "new", order: 800, focus: false) { use(.newTopic(projectID: home.id)) }
                }
            }
        }
        .task { choices = await model.topicChoices() }
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(palette.dim).padding(.horizontal, 10).frame(height: 42)
            .accessibilityIdentifier("artifact.use.note")
    }

    private func row(
        _ code: String, _ title: String, _ place: String, _ id: String, order: Int, focus: Bool, action: @escaping () -> Void
    ) -> some View {
        ArtifactDialogButton(
            order: order, identifier: "artifact.use.\(id)", name: "\(title), \(place)", enabled: !work.busy, focusOnAppear: focus,
            isRow: true, action: action
        ) {
            HStack(spacing: 12) {
                Text(code).font(.mono(12, .semibold)).foregroundStyle(palette.accent).fixedSize()
                Text(title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Text(place).font(.system(size: 12)).foregroundStyle(palette.dim).lineLimit(1).frame(maxWidth: 140, alignment: .trailing)
            }
            .padding(.horizontal, 10).frame(height: 42)
        }
    }

    private func use(_ target: ArtifactUseTarget) {
        work.run(model, fallback: "대화에 붙이지 못했어요. 다시 시도해 주세요.", job: { await model.use(artifact.id, in: target) }, done: close)
    }
}
