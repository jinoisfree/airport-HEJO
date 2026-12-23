import AppKit
import HejoCore
import SwiftUI

/// 결과물 하나를 열어 보는 화면. 오른쪽 '대화' 탭에는 `chat`이 들어간다.
struct ArtifactViewer<Chat: View>: View {
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    /// 저장하지 못한 글을 복사하는 곳.
    var pasteboard = NSPasteboard.general
    @ViewBuilder let chat: () -> Chat

    @Environment(\.palette) private var palette
    @Local private var session = ArtifactViewerSession()
    /// 좁은 창에서 결과물 대신 오른쪽 칸을 보고 있는가.
    @Local private var sideInFront = false
    /// 마지막으로 열려던 것('다시 시도'가 쓴다).
    @Local private var lastOpening: String?

    var body: some View {
        ZStack {
            if let detail = model.opened {
                GeometryReader { proxy in
                    columns(detail, layout: ArtifactViewerLayout(width: proxy.size.width, wide: state.wide, sideInFront: sideInFront))
                }
                .artifactReadable(!model.leavePending)
            } else {
                ArtifactViewerPlaceholder(isOpening: model.openingID != nil, error: model.openError, retry: retry, back: { model.close() })
            }
            if model.leavePending {
                ArtifactLeaveCard(keep: { leave(discard: false) }, discard: { leave(discard: true) })
            }
        }
        .background(ArtifactWindowReader(session: session))
        .onChange(of: model.openingID, initial: true) { _, id in if let id { lastOpening = id } }
        .onChange(of: model.leavePending) { _, pending in
            // 확인하는 동안 글이 더 들어가지 않고 Esc가 확인창으로 가게 한다.
            if pending { session.dropFocus() }
        }
    }

    private func columns(_ detail: ArtifactDetail, layout: ArtifactViewerLayout) -> some View {
        ZStack {
            stage(detail, layout: layout)
                .frame(width: layout.stage)
                .artifactShown(layout.showsStage)
                .frame(maxWidth: .infinity, alignment: .leading)
            // 넓게 보거나 탭을 바꿔도 대화 화면을 없애지 않는다(쓰던 글과 스크롤 자리가 남는다).
            ArtifactViewerSide(
                detail: detail, model: model, state: state, session: session, isShown: layout.showsSide,
                backToStage: layout.isFolded ? { sideInFront = false } : nil, chat: chat)
                .frame(width: layout.side)
                .artifactShown(layout.showsSide)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(maxHeight: .infinity)
    }

    private func stage(_ detail: ArtifactDetail, layout: ArtifactViewerLayout) -> some View {
        let colors = ArtifactViewerColors(palette)
        let isOpening = model.openingID != nil && model.openingID != detail.artifact.id
        return VStack(spacing: 0) {
            ArtifactViewerHeader(
                detail: detail, model: model, state: state, session: session, compact: layout.stage < ArtifactViewerLayout.compactStage,
                back: { model.close() }, showVersions: { showSide(.versions) })
            ArtifactViewerBands(detail: detail, model: model, state: state, session: session, pasteboard: pasteboard)
            Group {
                if let content = model.shownVersion, !isOpening {
                    ArtifactViewerBody(
                        artifact: detail.artifact, content: content, model: model, state: state, session: session,
                        onQuote: canQuote ? { quote($0) } : nil)
                } else {
                    ArtifactViewerWaiting(text: "여는 중이에요")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            ArtifactViewerFooter(
                content: model.shownVersion, model: model, state: state, canQuote: canQuote, isOpening: isOpening,
                showsSide: layout.showsSide, toggleSide: { toggleSide(layout) })
        }
        .background(colors.desk)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.line, lineWidth: 1.5))
        .task(id: session.comparisonKey(model: model, state: state)) { await session.loadComparison(model: model, state: state) }
    }

    /// 고칠 부분을 고를 수 있는가. 직원은 최신 판을 고친다.
    private var canQuote: Bool { model.reviseLock == nil && model.showsLatest && model.editing == nil && !session.isComparing(model: model, state: state) }

    private func quote(_ text: String) {
        model.quote = text
        showSide(.chat)
    }

    private func showSide(_ side: ArtifactScreenState.Side) {
        state.side = side
        state.wide = false
        sideInFront = true
    }

    private func toggleSide(_ layout: ArtifactViewerLayout) {
        if layout.isFolded { sideInFront = true } else { state.wide.toggle() }
    }

    private func retry() {
        guard let lastOpening else { return }
        Task { await model.open(lastOpening) }
    }

    private func leave(discard: Bool) {
        Task { await model.resolveLeave(discard: discard) }
    }
}

/// 두 칸의 폭. 좁으면 한 번에 하나만 보인다. 바깥 여백은 이 화면을 놓는 쪽이 둔다.
struct ArtifactViewerLayout: Equatable {
    static let sideWidth: CGFloat = 448
    static let gap: CGFloat = 16
    /// 이 화면의 폭이 이보다 좁으면 접는다.
    static let foldWidth: CGFloat = 900
    /// 무대가 이보다 좁으면 머리의 글자 단추를 그림으로 줄인다.
    static let compactStage: CGFloat = 560

    let isFolded: Bool
    let showsStage: Bool
    let showsSide: Bool
    let stage: CGFloat
    let side: CGFloat

    init(width: CGFloat, wide: Bool, sideInFront: Bool) {
        isFolded = width < Self.foldWidth
        showsSide = isFolded ? sideInFront : !wide
        showsStage = !isFolded || !sideInFront
        side = isFolded ? width : Self.sideWidth
        stage = isFolded || wide ? width : width - Self.sideWidth - Self.gap
    }
}

extension View {
    /// 자리에 둔 채 보이지 않고 눌리지 않게 한다(상태는 남는다).
    func artifactShown(_ shown: Bool) -> some View {
        opacity(shown ? 1 : 0).allowsHitTesting(shown).artifactReadable(shown)
    }

    /// VoiceOver가 안쪽을 읽게 하거나 막는다. `accessibilityHidden`만으로는 안쪽 단추들이 접근성 트리에 남는다.
    func artifactReadable(_ readable: Bool) -> some View {
        accessibilityElement(children: readable ? .contain : .ignore).accessibilityHidden(!readable)
    }
}

// MARK: 상태

/// 열어 보기 화면이 잠깐 들고 있는 것: 저장 결과와 비교할 앞 판.
@MainActor @Observable
final class ArtifactViewerSession {
    enum Comparison: Equatable {
        case loading
        case ready(old: ArtifactContent, kind: ArtifactKind, count: ArtifactDiffCount)
        case failed
    }

    struct ComparisonKey: Equatable {
        var artifactID: String
        var version: Int
        var attempt: Int
    }

    private(set) var isSaving = false
    private(set) var isReverting = false
    /// 마지막 저장이 안 된 까닭. 고치기를 새로 시작하면 비운다.
    private(set) var saveIssue: ArtifactSaveResult?
    private(set) var comparison = Comparison.loading
    private var attempt = 0
    @ObservationIgnored weak var window: NSWindow?

    func dropFocus() { window?.makeFirstResponder(nil) }

    // 고치기

    func beginEditing(model: any ArtifactScreenModel, state: ArtifactScreenState) {
        saveIssue = nil
        state.comparing = nil
        state.showsCode = false
        model.beginEditing()
    }

    /// 새 판이 이미 생겼으면 같은 글을 다시 저장해도 되지 않는다.
    var isConflicted: Bool {
        if case .conflict = saveIssue { return true }
        return false
    }

    func canSave(_ draft: ArtifactEditDraft) -> Bool { !isSaving && !isConflicted && draft.overLimit == 0 }

    func save(model: any ArtifactScreenModel) {
        // 조합 중인 한글을 글에 넣고, 저장하는 동안 글이 더 들어가지 않게 한다.
        dropFocus()
        guard let draft = model.editing, canSave(draft) else { return }
        isSaving = true
        saveIssue = nil
        Task {
            let result = await model.saveEdit()
            isSaving = false
            saveIssue = result == .saved ? nil : result
        }
    }

    // 판

    func show(_ version: Int, model: any ArtifactScreenModel, state: ArtifactScreenState) {
        state.comparing = nil
        state.showsCode = false
        guard version != model.shownVersion?.version else { return }
        Task { await model.show(version: version) }
    }

    func compare(_ version: Int, model: any ArtifactScreenModel, state: ArtifactScreenState) {
        Task {
            if version != model.shownVersion?.version { await model.show(version: version) }
            guard version == model.shownVersion?.version else { return }
            state.showsCode = false
            state.comparing = version
        }
    }

    func revert(to version: Int, model: any ArtifactScreenModel, state: ArtifactScreenState) {
        guard !isReverting else { return }
        isReverting = true
        state.comparing = nil
        state.showsCode = false
        Task {
            await model.revert(to: version)
            isReverting = false
        }
    }

    // 비교

    func isComparing(model: any ArtifactScreenModel, state: ArtifactScreenState) -> Bool {
        guard let version = state.comparing else { return false }
        return version == model.shownVersion?.version && model.editing == nil
    }

    func comparisonKey(model: any ArtifactScreenModel, state: ArtifactScreenState) -> ComparisonKey? {
        guard isComparing(model: model, state: state), let shown = model.shownVersion else { return nil }
        return ComparisonKey(artifactID: shown.artifactID, version: shown.version, attempt: attempt)
    }

    func retryComparison() { attempt += 1 }

    func loadComparison(model: any ArtifactScreenModel, state: ArtifactScreenState) async {
        comparison = .loading
        guard isComparing(model: model, state: state), let new = model.shownVersion else { return }
        do {
            let old = try await model.content(new.artifactID, version: new.version - 1)
            // 종류가 바뀐 판끼리는 코드로 견준다.
            let kind = old.kind == new.kind ? new.kind : .web
            let count = await Task.detached { ArtifactDiff.count(kind: kind, old: old.content, new: new.content) }.value
            if !Task.isCancelled { comparison = .ready(old: old, kind: kind, count: count) }
        } catch {
            if !Task.isCancelled { comparison = .failed }
        }
    }
}

/// 이 화면이 놓인 창을 알려 준다.
private struct ArtifactWindowReader: NSViewRepresentable {
    let session: ArtifactViewerSession

    final class Reader: NSView {
        weak var session: ArtifactViewerSession?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            session?.window = window
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader()
        view.session = session
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {
        view.session = session
        session.window = view.window
    }
}

// MARK: 색과 글

/// 시안에만 있는 바탕색 둘.
struct ArtifactViewerColors {
    /// 결과물이 놓이는 책상(`--desk`).
    let desk: Color
    /// 머리와 바닥줄(`--solid`).
    let solid: Color
    /// 두 화면에서 같은 노란 단추.
    static let amber = Color(hex: 0xF2B01E)

    init(_ palette: TerminalPalette) {
        desk = Color(hex: palette.isDark ? 0x101B2B : 0xE6E0D3)
        solid = Color(hex: palette.isDark ? 0x132034 : 0xFFFDF8)
    }
}

enum ArtifactViewerText {
    /// 이름 뒤에 받침에 맞는 '이'나 '가'를 붙인다.
    static func subject(_ name: String) -> String {
        guard let last = name.unicodeScalars.last else { return name }
        let hasFinal: Bool
        if (0xAC00...0xD7A3).contains(last.value) {
            hasFinal = (last.value - 0xAC00) % 28 != 0
        } else {
            // 숫자와 영문은 읽는 소리로 본다(1 일, 3 삼, l 엘, m 엠, n 엔).
            hasFinal = "013678lmnLMN".unicodeScalars.contains(last)
        }
        return name + (hasFinal ? "이" : "가")
    }

    /// 판 기록의 한 줄 설명.
    static func note(_ version: ArtifactVersion) -> String {
        if version.origin == .user { return "직접 고침" }
        if !version.note.isEmpty { return version.note }
        if version.origin == .revert { return "예전 판으로 되돌림" }
        return version.version == 1 ? "처음 만듦" : "새로 고침"
    }

    /// 바닥줄 안내.
    static func hint(_ content: ArtifactContent, isEditing: Bool, canQuote: Bool) -> String {
        if isEditing { return "글을 눌러 바로 고치세요" }
        switch content.kind {
        case .web: return "격리된 화면, 외부 접속 없음"
        case .file: return content.file.map { "\($0.formatName), \($0.sizeText)" } ?? content.kind.name
        case .document, .table: return canQuote ? "고칠 부분을 끌어서 고르세요" : content.kind.name
        case .image, .unknown: return content.kind.name
        }
    }

    static func saveIssue(_ issue: ArtifactSaveResult) -> String? {
        switch issue {
        case .saved: nil
        case .conflict(let latest): "그 사이 \(latest)판이 생겼어요. 쓰던 글을 복사해 두고 최신 판에서 다시 고쳐 주세요."
        case .busy: "직원이 고치거나 답하는 중이라 저장하지 못했어요. 쓰던 글은 그대로 있어요. 끝나면 다시 저장해 주세요."
        case .failed(let reason): (reason.isEmpty ? "저장하지 못했어요." : reason) + " 쓰던 글은 그대로 있어요."
        }
    }

    /// 매일 새로 만들기를 바꿀 수 없는 까닭.
    static func dailyLock(_ detail: ArtifactDetail, reviseLock: String?) -> String? {
        let artifact = detail.artifact
        if artifact.trashedAt != nil { return "지운 결과물은 새로 만들 수 없어요." }
        // 켜져 있으면 언제든 끌 수 있다.
        if artifact.daily { return nil }
        if artifact.kind == .file { return "파일은 매일 새로 만들 수 없어요." }
        if artifact.topicID == nil { return "대화가 지워져서 새로 만들 수 없어요." }
        return detail.reviseBlock == nil ? nil : reviseLock ?? "지금은 이 직원이 새로 만들 수 없어요."
    }
}

// MARK: 작은 조각

/// 시안의 `.act`: 높이 32의 조용한 단추. `compact`면 그림만 남긴다.
struct ArtifactViewerAct: View {
    let title: String
    let identifier: String
    var symbol: String?
    var compact = false
    /// 글자 대신 늘 그림이나 기호로 보이는 단추의 설명.
    var label: String?
    var weight = Font.Weight.regular
    var height: CGFloat = 32
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let symbol, compact { Image(systemName: symbol) } else { Text(title) }
            }
            .font(.system(size: 13, weight: weight))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(minWidth: 32, minHeight: height, maxHeight: height)
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .fixedSize()
        .opacity(enabled ? 1 : 0.35)
        .disabled(!enabled)
        .help(label ?? title)
        .accessibilityLabel(label ?? title)
        .accessibilityIdentifier(identifier)
    }
}

/// 띠와 정보에 쓰는 밑줄 단추.
struct ArtifactViewerLink: View {
    let title: String
    let identifier: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) { Text(title).fontWeight(.semibold).underline().lineLimit(1) }
            .buttonStyle(.hejo)
            .fixedSize()
            .opacity(enabled ? 1 : 0.35)
            .disabled(!enabled)
            .accessibilityIdentifier(identifier)
    }
}

struct ArtifactViewerWaiting: View {
    @Environment(\.palette) private var palette
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13)).foregroundStyle(palette.dim)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 보여 줄 것이 없을 때의 안내(제목, 설명, 할 일).
struct ArtifactViewerMessage<Actions: View>: View {
    @Environment(\.palette) private var palette
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 26)).foregroundStyle(palette.dim).accessibilityHidden(true)
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.ink)
            Text(detail).font(.system(size: 13)).foregroundStyle(palette.dim)
            HStack(spacing: 14, content: actions).font(.system(size: 13)).foregroundStyle(palette.ink).padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension ArtifactViewerMessage where Actions == EmptyView {
    init(symbol: String, title: String, detail: String) {
        self.init(symbol: symbol, title: title, detail: detail) { EmptyView() }
    }
}

/// 아직 열린 것이 없을 때: 여는 중이거나 열지 못했다.
private struct ArtifactViewerPlaceholder: View {
    let isOpening: Bool
    let error: String?
    let retry: () -> Void
    let back: () -> Void

    var body: some View {
        if isOpening {
            ArtifactViewerWaiting(text: "여는 중이에요")
        } else if let error {
            ArtifactViewerMessage(symbol: "exclamationmark.triangle", title: "결과물을 열지 못했어요", detail: error) {
                ArtifactViewerLink(title: "다시 시도", identifier: "artifact.open.retry", action: retry)
                ArtifactViewerLink(title: "목록으로", identifier: "artifact.open.back", action: back)
            }
        }
    }
}

/// 쓰던 글이 있는데 다른 곳으로 가려 할 때.
private struct ArtifactLeaveCard: View {
    @Environment(\.palette) private var palette
    let keep: () -> Void
    let discard: () -> Void

    var body: some View {
        ZStack {
            Color(hex: 0x060A12, opacity: 0.62).contentShape(Rectangle()).onTapGesture {}
            VStack(alignment: .leading, spacing: 6) {
                Text("쓰던 글을 버릴까요?").font(.system(size: 18, weight: .bold))
                Text("저장하지 않은 글은 되살릴 수 없어요.").font(.system(size: 13)).foregroundStyle(palette.dim)
                HStack(spacing: 8) {
                    Spacer()
                    button("버리기", "artifact.leave.discard", ink: TerminalPalette.error, action: discard)
                    button("계속 쓰기", "artifact.leave.keep", ink: palette.ink, action: keep).keyboardShortcut(.cancelAction)
                }
                .padding(.top, 14)
            }
            .foregroundStyle(palette.ink)
            .padding(EdgeInsets(top: 22, leading: 24, bottom: 22, trailing: 24))
            .frame(maxWidth: 420)
            .background(ArtifactViewerColors(palette).solid, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.line, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.4), radius: 30, y: 16)
            .padding(20)
        }
        .accessibilityAddTraits(.isModal)
    }

    private func button(_ title: String, _ identifier: String, ink: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
                .padding(.horizontal, 14).frame(height: 32)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.line, lineWidth: 1))
        }
        .buttonStyle(.hejo)
        .accessibilityIdentifier(identifier)
    }
}
