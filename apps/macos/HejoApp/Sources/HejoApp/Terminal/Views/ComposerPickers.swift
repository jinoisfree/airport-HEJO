// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import Observation
import SwiftUI

// MARK: 종류·키·고른 값

/// 입력창 칩 셋(모델·추론·허용)의 선택 창 종류.
enum ComposerPickerKind: Equatable, Sendable {
    case model, reasoning, permission
}

/// 선택 창이 받는 키(↑·↓·Return·Esc).
enum ComposerPickerKey: Equatable, Sendable {
    case up, down, select, escape
}

/// 선택 창에서 고른 값. 고르면 그 항목만 담은 부분 저장(`updateSettings`)이 한 번 나간다.
enum ComposerPickerChoice: Hashable, Sendable {
    case model(ModelRef)
    case defaultModel, defaultReasoning, defaultPermission
    case reasoning(ReasoningLevel)
    case permission(PermissionMode)

    var update: SettingsUpdate {
        switch self {
        case .model(let ref): return SettingsUpdate(model: ref)
        case .defaultModel: return SettingsUpdate(clearModel: true)
        case .defaultReasoning: return SettingsUpdate(clearReasoning: true)
        case .defaultPermission: return SettingsUpdate(permission: .ask)
        case .reasoning(let level): return SettingsUpdate(reasoning: level)
        case .permission(let mode): return SettingsUpdate(permission: mode)
        }
    }
}

extension ComposerGlyph {
    /// 권한 값으로 판정해 모델 이름이나 다른 설정에 같은 글자가 있어도 색을 바꾸지 않는다.
    func titleText(_ title: String, palette: TerminalPalette) -> Text {
        let text = Text(verbatim: title)
        guard self == .permission(.bypass) else { return text }
        return text.foregroundStyle(GateMark.error.color(isDark: palette.isDark))
    }
}

// MARK: 줄

/// 선택 창의 줄 하나.
struct ComposerPickerRow: Equatable, Identifiable {
    struct Option: Equatable {
        var choice: ComposerPickerChoice
        var glyph: ComposerGlyph
        var title: String
        var subtitle: String
        var isCurrent: Bool
        var accessibilityLabel: String { subtitle.isEmpty ? title : title + ", " + subtitle }
    }

    enum Kind: Equatable {
        /// 구역 이름(흐린 글, 고를 수 없음).
        case section(String)
        /// 목록 밖의 현재 모델(고를 수 없음).
        case outsideCurrent(String)
        /// 고를 수 있는 값.
        case option(Option)
        /// 접힌·펼친 `이전 모델 (N)` 줄. Return·누르기는 펼치거나 접기만 한다.
        case previousToggle(ModelCatalog.Provider, title: String, expanded: Bool)
        /// 결과 없음·읽는 중 같은 안내(고를 수 없음).
        case notice(String)
    }

    let id: String
    let kind: Kind

    /// ↑·↓로 옮겨 갈 수 있는 줄(값과 `이전 모델 (N)`).
    var isFocusable: Bool {
        switch kind {
        case .option, .previousToggle: return true
        case .section, .outsideCurrent, .notice: return false
        }
    }

    var option: Option? {
        if case .option(let option) = kind { return option }
        return nil
    }
}

/// 선택 창 줄 만들기(순수 계산).
enum ComposerPickerRows {
    static let noMatch = "맞는 모델이 없습니다"
    static let noSubscription = "구독 로그인을 확인할 수 없어요.\n모델 선택 창을 다시 열면 목록을 갱신해요."
    static let loading = "모델 목록을 읽는 중…"
    static let searchPlaceholder = "모델 검색…"

    /// 추천 밖의 현재 모델을 먼저 보이고, 구역마다 이름·최신 모델·`이전 모델 (N)`을 보인다.
    /// 검색어가 있으면 이전 모델도 바로 결과에 나오고 접힌 줄은 없다. 결과가 없으면 `맞는 모델이 없습니다`.
    static func model(catalog: ModelCatalog?, composer: ComposerState, query: String, expanded: Set<ModelCatalog.Provider>) -> [ComposerPickerRow] {
        var rows: [ComposerPickerRow] = []
        if let line = catalog?.outsideCurrentLine {
            rows.append(ComposerPickerRow(id: "outside", kind: .outsideCurrent(line)))
        }
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let sections = catalog?.search(query) ?? []
        if sections.isEmpty {
            let message = catalog.map { $0.isEmpty ? noSubscription : noMatch } ?? loading
            rows.append(ComposerPickerRow(id: "notice", kind: .notice(message)))
        }
        for section in sections {
            rows.append(ComposerPickerRow(id: "section:" + section.id, kind: .section(section.title)))
            rows += section.latest.map { modelRow($0, current: catalog?.current) }
            if searching {
                rows += section.previous.map { modelRow($0, current: catalog?.current) }
            } else if let title = section.previousToggleTitle {
                let open = expanded.contains(section.provider)
                rows.append(ComposerPickerRow(id: "previous:" + section.id, kind: .previousToggle(section.provider, title: title, expanded: open)))
                if open { rows += section.previous.map { modelRow($0, current: catalog?.current) } }
            }
        }
        // 다른 제공자로 옮겼을 때 미확인 제공자를 추천에 넣지 않고 주제 지정만 해제한다.
        let base = composer.profileConfig?.model ?? composer.models?.current
        if !searching, let picked = composer.start?.model ?? composer.settings?.model.value,
           composer.start != nil || picked.provider != base?.provider {
            rows.append(ComposerPickerRow(id: "model:default", kind: .option(.init(
                choice: .defaultModel, glyph: .otherModel, title: "직원 기본값으로", subtitle: "", isCurrent: false))))
        }
        return rows
    }

    private static func modelRow(_ entry: ModelCatalog.Entry, current: ModelRef?) -> ComposerPickerRow {
        ComposerPickerRow(id: "model:" + entry.ref.provider + "/" + entry.ref.id, kind: .option(.init(
            choice: .model(entry.ref), glyph: .provider(entry.provider), title: entry.displayName, subtitle: entry.subtitle,
            isCurrent: entry.ref == current)))
    }

    /// 추론 능력 선택 창.
    static func reasoning(current: ReasoningLevel?) -> [ComposerPickerRow] {
        [ComposerPickerRow(id: "section:reasoning", kind: .section("추론 능력 · ⌘⇧/"))]
            + ReasoningLevel.allCases.map { level in
                ComposerPickerRow(id: "reasoning:" + level.rawValue, kind: .option(.init(
                    choice: .reasoning(level), glyph: .reasoning, title: level.rawValue, subtitle: effortHint(level), isCurrent: level == current)))
            }
    }

    /// 허용 정도 선택 창.
    static func permission(current: PermissionMode?) -> [ComposerPickerRow] {
        [ComposerPickerRow(id: "section:permission", kind: .section("허용 정도 · ⇧Tab"))]
            + PermissionMode.allCases.map { mode in
                ComposerPickerRow(id: "permission:" + mode.rawValue, kind: .option(.init(
                    choice: .permission(mode), glyph: .permission(mode), title: mode.rawValue, subtitle: permissionHint(mode), isCurrent: mode == current)))
            }
    }

    static func effortHint(_ level: ReasoningLevel) -> String {
        switch level {
        case .low: return "짧게 생각"
        case .medium: return "보통"
        case .high: return "깊게 생각"
        case .max: return "최대한 깊게"
        }
    }

    static func permissionHint(_ mode: PermissionMode) -> String {
        switch mode {
        case .ask: return "항상 허락한 것 말고는 허락 요청"
        case .acceptEdits: return "파일 수정은 자동, 명령은 허락"
        case .plan: return "계획만 세우고 실행 안 함"
        case .bypass: return "허락 없이 모두 실행"
        }
    }
}

// MARK: 칩

/// 입력창 칩 하나의 모양: `기호 + 값 + 펼침 표시`. 칩 글자가 곧 손쉬운 사용 이름이다.
struct ComposerChip: Equatable {
    var glyph: ComposerGlyph
    var title: String
    var help: String

    var accessibilityLabel: String { title }

    /// Hermes가 지원하지 않아 적용되지 않은 항목의 표시(저장은 됨).
    static func unappliedMark(_ applied: Bool?) -> String { applied == false ? " (미적용)" : "" }

    static func model(catalog: ModelCatalog?, composer: ComposerState) -> ComposerChip {
        let title = composer.selection.modelTitle
        let glyph: ComposerGlyph = catalog?.currentEntry.map { .provider($0.provider) } ?? .otherModel
        return ComposerChip(glyph: glyph, title: title + unappliedMark(composer.settings?.model.applied), help: "AI 모델 (⌘/ 로 순환)")
    }

    static func reasoning(composer: ComposerState) -> ComposerChip {
        ComposerChip(
            glyph: .reasoning, title: composer.selection.reasoningTitle + unappliedMark(composer.settings?.reasoning.applied),
            help: "추론 능력 (⌘⇧/ 로 순환)")
    }

    /// 설정을 읽지 못했으면 값을 짐작하지 않는다.
    static func permission(settings: AgentSettings?) -> ComposerChip {
        let help = "허용 정도 (⇧Tab 으로 순환)"
        guard let mode = settings?.permission.value else { return ComposerChip(glyph: .permission(.ask), title: "미확인", help: help) }
        return ComposerChip(glyph: .permission(mode), title: mode.rawValue + unappliedMark(settings?.permission.applied), help: help)
    }
}

// MARK: 선택 창 상태와 키 처리

/// 입력창 선택 창 셋의 상태. 화면의 키 처리(`press`)와 줄 누르기(`activate`)가 모두 이 한 곳을 지난다.
///
/// - 모델 선택 창을 열 때마다 그 직원의 모델 목록을 다시 읽는다(`TerminalModel.reloadComposerModels`). 읽는 동안에는 앞 목록을 보이고,
///   실패하면 앞 목록을 둔 채 한 줄로 알린다. 목록의 출처는 `TerminalModel.composerModelCatalog` 하나다(칩·선택 창·⌘/가 같은 목록).
/// - 값을 고르면 창을 닫고 `updateSettings`를 한 번 보낸다. Esc는 아무것도 보내지 않고 닫는다.
@MainActor
@Observable
final class ComposerPickerSession {
    static let reloadFailureText = "모델 목록을 새로 읽지 못했어요 · 앞 목록을 보여 줘요"

    @ObservationIgnored let model: TerminalModel
    @ObservationIgnored private var target: (connection: UUID?, topic: String?, profile: String)?
    private(set) var openKind: ComposerPickerKind?
    var query = "" {
        didSet { if query != oldValue { highlightedID = nil } }
    }
    private(set) var expanded: Set<ModelCatalog.Provider> = []
    private(set) var highlightedID: String?
    private(set) var isReloading = false
    private(set) var reloadFailure: String?
    /// 가장 최근 다시 읽기의 번호. 앞서 시작한 읽기의 결과가 늦게 와도 상태를 덮지 않게 한다.
    @ObservationIgnored private var reloadGeneration = 0

    let starting: Bool
    private var defaults = ComposerState()
    private var startGeneration = 0
    private var startCatalog: ModelCatalog?

    init(model: TerminalModel, starting: Bool = false) {
        self.model = model
        self.starting = starting
    }

    private var composer: ComposerState {
        guard starting else { return model.composer }
        guard let profile = model.topicStartRecipient.primaryProfile else { return ComposerState() }
        var state = defaults.profile == profile ? defaults : ComposerState(profile: profile)
        state.start = model.topicStart?.settings[profile] ?? TopicStartSettings()
        return state
    }

    @discardableResult
    func loadStartDefaults() async -> Bool {
        guard starting, let profile = model.topicStartRecipient.primaryProfile, let plugin = model.pluginClient else { return false }
        startGeneration += 1
        let generation = startGeneration
        if defaults.profile != profile {
            defaults = ComposerState(profile: profile)
            startCatalog = nil
        }
        async let list = try? await plugin.models(agent: profile)
        async let config = try? await plugin.agentConfig(profile: profile)
        let (models, values) = await (list, config)
        guard !Task.isCancelled, generation == startGeneration, model.topicStartRecipient.primaryProfile == profile,
              model.pluginClient?.connectionID == plugin.connectionID else { return false }
        if let models { defaults.models = models }
        if let values { defaults.profileConfig = values }
        refreshStartCatalog()
        return models != nil
    }

    private func refreshStartCatalog() {
        let state = composer
        startCatalog = state.models.map { ModelCatalog(list: $0, current: state.selection.model) }
    }

    var catalog: ModelCatalog? {
        guard starting else { return model.composerModelCatalog }
        return defaults.profile == model.topicStartRecipient.primaryProfile ? startCatalog : nil
    }

    var modelChip: ComposerChip {
        var chip = ComposerChip.model(catalog: catalog, composer: composer)
        if starting {
            chip.help = "AI 모델"
            if composer.selection.model == nil { chip.title = "직원 기본" }
        }
        return chip
    }

    var reasoningChip: ComposerChip {
        var chip = ComposerChip.reasoning(composer: composer)
        if starting {
            chip.help = "추론 능력"
            if composer.start?.reasoning == nil && composer.profileConfig?.reasoning?.isEmpty != false { chip.title = "직원 기본" }
        }
        return chip
    }

    var permissionUnapplied: Bool { !starting && composer.settings?.permission.applied == false }

    var permissionChip: ComposerChip {
        guard starting else { return ComposerChip.permission(settings: composer.settings) }
        let mode = composer.start?.permission ?? .ask
        let suffix = composer.start?.permission == nil ? ReasoningName.defaultSuffix : ""
        return ComposerChip(glyph: .permission(mode), title: mode.rawValue + suffix, help: "허용 정도")
    }

    /// 지금 열린 선택 창의 줄. 닫혀 있으면 빈 배열.
    var rows: [ComposerPickerRow] { openKind.map(rows(for:)) ?? [] }

    func rows(for kind: ComposerPickerKind) -> [ComposerPickerRow] {
        switch kind {
        case .model: return ComposerPickerRows.model(catalog: catalog, composer: composer, query: query, expanded: expanded)
        case .reasoning:
            let rows = ComposerPickerRows.reasoning(current: composer.start?.reasoning ?? composer.settings?.reasoning.value)
            return starting ? rows + [resetRow(.defaultReasoning, active: composer.start?.reasoning == nil)] : rows
        case .permission:
            let rows = ComposerPickerRows.permission(current: composer.start?.permission ?? composer.settings?.permission.value)
            return starting ? rows + [resetRow(.defaultPermission, active: composer.start?.permission == nil)] : rows
        }
    }

    private func resetRow(_ choice: ComposerPickerChoice, active: Bool) -> ComposerPickerRow {
        ComposerPickerRow(id: "default", kind: .option(.init(
            choice: choice, glyph: choice == .defaultPermission ? .permission(.ask) : .reasoning,
            title: "직원 기본값으로", subtitle: choice == .defaultPermission ? "Ask" : "", isCurrent: active)))
    }

    /// 강조된 줄: 고른 줄이 지금 줄에 있으면 그것, 없으면 현재 값의 줄, 그것도 없으면 첫 줄.
    var highlightedRowID: String? {
        let focusable = rows.filter(\.isFocusable)
        if let highlightedID, focusable.contains(where: { $0.id == highlightedID }) { return highlightedID }
        return (focusable.first { $0.option?.isCurrent == true } ?? focusable.first)?.id
    }

    // MARK: 열고 닫기

    func open(_ kind: ComposerPickerKind) {
        guard let profile = composer.profile else { return }
        target = (model.pluginClient?.connectionID, starting ? model.topicStart?.clientMessageID : model.selectedTopicID, profile)
        openKind = kind
        query = ""
        highlightedID = nil
        expanded = []
        if kind == .model {
            if let provider = catalog?.expandedProviderForCurrent { expanded = [provider] }
            reloadModels()
        }
    }

    func close() {
        target = nil
        openKind = nil
        query = ""
        highlightedID = nil
    }

    func toggle(_ kind: ComposerPickerKind) {
        if openKind == kind { close() } else { open(kind) }
    }

    /// 그 직원의 모델 목록을 다시 읽는다. 읽는 동안·실패해도 앞 목록은 그대로 보인다.
    private func reloadModels() {
        guard let profile = composer.profile else { return }
        reloadGeneration += 1
        let generation = reloadGeneration
        isReloading = true
        reloadFailure = nil
        let model = model
        let starting = starting
        Task { @MainActor [weak self] in
            let succeeded = starting ? await self?.loadStartDefaults() == true : await model.reloadComposerModels()
            guard let self, self.reloadGeneration == generation else { return }
            self.isReloading = false
            guard self.composer.profile == profile else { return }
            if succeeded {
                // 새 목록에서 현재 모델이 이전 모델이 됐으면 그 구역을 펼친다.
                if let provider = self.catalog?.expandedProviderForCurrent { self.expanded.insert(provider) }
            } else {
                self.reloadFailure = Self.reloadFailureText
            }
        }
    }

    // MARK: 키와 누르기

    /// 열린 선택 창에 키 하나를 넣는다. 처리했으면 참(닫힌 상태에서는 거짓).
    @discardableResult
    func press(_ key: ComposerPickerKey) -> Bool {
        guard openKind != nil else { return false }
        switch key {
        case .up: move(by: -1)
        case .down: move(by: 1)
        case .escape: close()
        case .select:
            let rows = rows
            if let id = highlightedRowID, let row = rows.first(where: { $0.id == id }) { activate(row) }
        }
        return true
    }

    /// 줄 하나를 누른 것과 같다: 값이면 보내고 닫고, `이전 모델 (N)`이면 펼치거나 접기만 한다.
    func activate(_ row: ComposerPickerRow) {
        guard openKind != nil else { return }
        guard let target, target.connection == model.pluginClient?.connectionID,
              target.topic == (starting ? model.topicStart?.clientMessageID : model.selectedTopicID), target.profile == composer.profile else {
            close()
            return
        }
        switch row.kind {
        case .option(let option):
            close()
            if starting {
                model.chooseStartSetting(option.choice, profile: target.profile)
                if startCatalog?.current != composer.selection.model { refreshStartCatalog() }
            } else {
                model.submit(.updateSettings(option.choice.update))
            }
        case .previousToggle(let provider, _, _):
            if expanded.contains(provider) { expanded.remove(provider) } else { expanded.insert(provider) }
            highlightedID = row.id
        case .section, .outsideCurrent, .notice:
            break
        }
    }

    func highlight(_ id: String) {
        highlightedID = id
    }

    /// ↑·↓: 옮겨 갈 수 있는 줄 사이를 움직인다. 첫 줄·끝 줄에서 멈춘다(돌지 않는다).
    private func move(by step: Int) {
        let focusable = rows.filter(\.isFocusable).map(\.id)
        guard !focusable.isEmpty else { return }
        let index = highlightedRowID.flatMap { focusable.firstIndex(of: $0) } ?? 0
        highlightedID = focusable[min(max(index + step, 0), focusable.count - 1)]
    }
}

// MARK: 선택 창 화면

/// 칩 위로 뜨는 선택 창. 모델만 맨 위에 검색 칸이 있다.
struct ComposerPickerView: View {
    let session: ComposerPickerSession
    let kind: ComposerPickerKind
    let palette: TerminalPalette
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool

    var body: some View {
        let rows = session.rows(for: kind)
        let highlighted = session.highlightedRowID
        VStack(alignment: .leading, spacing: 6) {
            if session.starting || (kind == .permission && session.permissionUnapplied) {
                let chip = kind == .model ? session.modelChip : (kind == .reasoning ? session.reasoningChip : session.permissionChip)
                chip.glyph.titleText(chip.title, palette: palette).font(.system(size: 13, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if kind == .model {
                TextField(ComposerPickerRows.searchPlaceholder, text: Binding(get: { session.query }, set: { session.query = $0 }))
                    .textFieldStyle(.plain).font(.system(size: 13))
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(palette.composerHover, in: RoundedRectangle(cornerRadius: 7))
                    .focused($searchFocused)
                    .onSubmit { session.press(.select) }
                    .accessibilityLabel("모델 검색")
                if let failure = session.reloadFailure {
                    Text(failure).font(.system(size: 11)).foregroundStyle(TerminalPalette.error).lineLimit(1)
                        .accessibilityLabel("모델 목록 \(failure)")
                }
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(rows) { row in rowView(row, highlighted: row.id == highlighted).id(row.id) }
                    }
                }
                .frame(maxHeight: 340)
                .onChange(of: highlighted) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
        .padding(8).frame(width: 300)
        .foregroundStyle(palette.composerInk)
        .background(palette.composerBackground)
        .focusable(kind != .model)
        .focusEffectDisabled()
        .focused($listFocused)
        .onAppear { if kind == .model { searchFocused = true } else { listFocused = true } }
        .onKeyPress(keys: [.upArrow, .downArrow, .return, .escape]) { press in
            switch press.key {
            case .upArrow: return session.press(.up) ? .handled : .ignored
            case .downArrow: return session.press(.down) ? .handled : .ignored
            case .return: return session.press(.select) ? .handled : .ignored
            default: return session.press(.escape) ? .handled : .ignored
            }
        }
    }

    @ViewBuilder private func rowView(_ row: ComposerPickerRow, highlighted: Bool) -> some View {
        switch row.kind {
        case .section(let title):
            Text(title).font(.system(size: 11)).foregroundStyle(palette.composerDim)
                .padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
        case .outsideCurrent(let line):
            Text(line).font(.system(size: 12)).foregroundStyle(palette.composerDim).lineLimit(1)
                .padding(.horizontal, 8).frame(height: 26)
                .accessibilityLabel(line)
        case .notice(let text):
            Text(text).font(.system(size: 12)).foregroundStyle(palette.composerDim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8).padding(.vertical, 6).frame(minHeight: 28)
        case .option(let option):
            // 빨간 글자의 대비를 유지하면서 강조 배경은 행 전체에만 그린다.
            let highlight = option.glyph == .permission(.bypass) && palette.isDark ? palette.cardBackground : palette.composerHover
            Button { session.activate(row) } label: {
                HStack(spacing: 8) {
                    ComposerGlyphView(glyph: option.glyph, size: 13).frame(width: 16)
                    option.glyph.titleText(option.title, palette: palette)
                        .font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if !option.subtitle.isEmpty {
                        Text(option.subtitle).font(.system(size: 11)).foregroundStyle(palette.composerDim).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if option.isCurrent { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
                }
                .padding(.horizontal, 8).frame(height: 28)
                .background(highlighted ? highlight : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.hejo(.row))
            .onHover { if $0 { session.highlight(row.id) } }
            .accessibilityLabel(option.accessibilityLabel)
            .accessibilityAddTraits(option.isCurrent ? .isSelected : [])
        case .previousToggle(_, let title, let expanded):
            Button { session.activate(row) } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                    Text(title).font(.system(size: 12))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(palette.composerDim)
                .padding(.horizontal, 8).frame(height: 26)
                .background(highlighted ? palette.composerHover : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.hejo(.row))
            .onHover { if $0 { session.highlight(row.id) } }
            .accessibilityLabel(title + (expanded ? ", 펼침" : ", 접힘"))
        }
    }
}
