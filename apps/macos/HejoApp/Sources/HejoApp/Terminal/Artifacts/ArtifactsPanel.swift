import AppKit
import HejoCore
import SwiftUI

/// 왼쪽 메뉴의 아티팩트 화면. 목록과 열어 보기를 잇고, 오른쪽 대화 칸에는 실제 채팅을 넣는다.
struct ArtifactsPanel: View {
    let terminal: TerminalModel
    @Environment(\.palette) private var palette

    private var library: ArtifactLibrary { terminal.artifacts }
    private var state: ArtifactScreenState { terminal.artifactScreen }
    private var viewing: Bool { library.opened != nil || library.openingID != nil || library.openError != nil }

    var body: some View {
        ZStack(alignment: .bottom) {
            // 열어 보고 돌아와도 스크롤 자리가 남게 목록을 치우지 않는다.
            HStack(alignment: .top, spacing: 20) {
                ArtifactSidebar(model: library, state: state).frame(width: TerminalColumnLayout.gatesWidth)
                VStack(spacing: 14) {
                    ArtifactToolbar(model: library, state: state)
                    ArtifactGallery(model: library, state: state)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .opacity(viewing ? 0 : 1)
            .disabled(viewing)
            .allowsHitTesting(!viewing)
            .artifactReadable(!viewing)
            if viewing {
                ArtifactViewer(model: library, state: state) { conversation }
                    .task(id: TopicLink(terminal, library)) { await followTopic() }
            } else {
                ArtifactSelectionBar(model: library, state: state).padding(.bottom, 8)
            }
            if let notice = library.notice { ArtifactToast(model: library, notice: notice).id(notice.id).padding(.bottom, 20) }
        }
        .padding(.top, 16)
        .padding(.trailing, TerminalColumnLayout.rightInset)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 창의 어두운 막은 여백까지 덮는다.
        .overlay { ArtifactDialogs(model: library, state: state) }
        .background(ArtifactKeys(handle: handle))
        .onAppear { library.isVisible = true }
        .onDisappear { library.isVisible = false }
        .onChange(of: library.opened?.artifact.id) { _, _ in state.resetViewer() }
        .onChange(of: library.shownVersion?.version) { _, version in
            if let comparing = state.comparing, comparing != version { state.comparing = nil }
        }
    }

    /// 열어 둔 결과물의 대화, 채팅이 고른 대화, 연결. 하나라도 바뀌면 대화 칸을 다시 맞춘다.
    private struct TopicLink: Equatable {
        var wanted: String?
        var selected: String?
        var online: Bool

        @MainActor init(_ terminal: TerminalModel, _ library: ArtifactLibrary) {
            wanted = library.opened?.artifact.topicID
            selected = terminal.selectedTopicID
            online = terminal.phase.isConnected
        }
    }

    private func followTopic() async {
        guard terminal.phase.isConnected, !terminal.showsArtifactTopic, let topicID = library.opened?.artifact.topicID else { return }
        _ = await terminal.showArtifactTopic(topicID)
    }

    /// 고른 대화가 이 결과물의 대화일 때만 채팅을 보인다. 다른 대화를 보이면 글이 엉뚱한 직원에게 간다.
    @ViewBuilder private var conversation: some View {
        if terminal.showsArtifactTopic {
            ChatView(model: terminal, composerSlot: ChatComposerSlot(lock: library.reviseLock, accessory: quoteChip))
        } else if !terminal.phase.isConnected {
            ArtifactViewerMessage(symbol: "wifi.slash", title: "연결이 끊겼어요", detail: "다시 연결하면 이 결과물의 대화가 보여요.") {
                ArtifactViewerLink(title: "다시 연결", identifier: "artifact.chat.reconnect") { terminal.reconnectArtifacts() }
            }
        } else if terminal.artifactTopicFailed {
            ArtifactViewerMessage(symbol: "exclamationmark.triangle", title: "대화를 불러오지 못했어요", detail: "결과물은 계속 볼 수 있어요.") {
                ArtifactViewerLink(title: "다시 불러오기", identifier: "artifact.chat.retry") { Task { await followTopic() } }
            }
        } else {
            ArtifactViewerWaiting(text: "대화를 불러오는 중이에요")
        }
    }

    private var quoteChip: AnyView? {
        guard let quote = library.quote else {
            // 직원은 늘 최신 판을 고친다. 예전 판을 보며 부탁하면 다른 것을 고친 듯 보이므로 미리 알린다.
            guard library.reviseLock == nil, !library.showsLatest, let latest = library.opened?.artifact.version else { return nil }
            return AnyView(Text("예전 판을 보고 있어요. 부탁하면 최신 \(latest)판을 고쳐요.")
                .font(.system(size: 12)).foregroundStyle(palette.cardSubtle).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("artifact.chat.latest"))
        }
        return AnyView(HStack(spacing: 8) {
            Rectangle().fill(palette.accent).frame(width: 2)
            Text(quote).font(.system(size: 12)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Button { library.quote = nil } label: { Image(systemName: "xmark").frame(width: 20, height: 20) }
                .buttonStyle(.hejo)
                .help("고른 부분 빼기")
                .accessibilityLabel("고른 부분 빼기")
                .accessibilityIdentifier("artifact.quote.clear")
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(palette.cardSubtle))
    }

    /// Esc: 비교 → 고치기 → 열어 보기 → 고르기 순서로 하나씩 닫는다. `/`는 검색칸으로 간다. 썼으면 `true`.
    private func handle(_ key: ArtifactKeys.Key) -> Bool {
        guard state.dialog == nil, terminal.overlay == nil, !library.leavePending else { return false }
        switch key {
        case .escape:
            if state.comparing != nil {
                state.comparing = nil
            } else if library.editing != nil {
                library.cancelEditing()
            } else if viewing {
                library.close()
            } else if library.selection != nil {
                library.selection = nil
            } else {
                return false
            }
        case .slash:
            guard !viewing else { return false }
            state.searchFocusRequest += 1
        }
        return true
    }
}

/// 잠깐 뜨는 알림. 되돌리기가 있으면 조금 더 오래 둔다.
private struct ArtifactToast: View {
    let model: ArtifactLibrary
    let notice: ArtifactNotice
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            Text(notice.text)
            if let undo = notice.undo {
                Button("되돌리기") {
                    model.notice = nil
                    Task { await undo() }
                }
                .buttonStyle(.hejo)
                .foregroundStyle(palette.accent)
                .accessibilityIdentifier("artifact.notice.undo")
            }
        }
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(palette.ink)
        .padding(.horizontal, 16)
        .frame(minHeight: 40)
        .background(palette.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artifact.notice")
        .task {
            AccessibilityNotification.Announcement(notice.text).post()
            try? await Task.sleep(for: .seconds(notice.undo == nil ? 4.5 : 8))
            if !Task.isCancelled, model.notice?.id == notice.id { model.notice = nil }
        }
    }
}

/// 글을 쓰는 중이 아닐 때의 Esc와 `/`. 입력칸과 고치는 중인 문단이 먼저 쓴다.
struct ArtifactKeys: NSViewRepresentable {
    enum Key { case escape, slash }
    let handle: @MainActor (Key) -> Bool

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.handle = handle }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var handle: (@MainActor (Key) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window, self.window?.attachedSheet == nil, self.take(event) else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func take(_ event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  (window?.firstResponder as? NSTextView)?.isEditable != true else { return false }
            if event.keyCode == 53 {
                // 고른 글과 칸, 그 위에 뜬 막대가 먼저 닫힌다.
                switch window?.firstResponder {
                case is ArtifactQuoteBarButton, is ArtifactGridBarButton: return false
                case let paper as ArtifactPaperTextView where paper.closeBar?() == true: return true
                case let grid as ArtifactGridView where !(grid is ArtifactGridEditorView) && grid.selection != nil: return false
                default: break
                }
                return handle?(.escape) == true
            }
            if event.charactersIgnoringModifiers == "/" { return handle?(.slash) == true }
            return false
        }
    }
}
