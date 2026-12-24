import AppKit
import HejoCore
import SwiftUI

/// 확대 창에서 쓰는 중인 것: 표시하려고 멈춘 그림과 헤드에게 보낼 한마디. 창을 닫으면 버린다.
@MainActor @Observable
final class BrowserPreviewDraft {
    static let releaseFailure = "권한을 넘기지 못해 한마디를 보내지 않았습니다."

    @ObservationIgnored private let preview: BrowserPreview
    /// 창을 닫아 쓰던 한마디를 버릴 때 부른다. 다음 한마디는 문구가 같아도 새 말이다.
    @ObservationIgnored private let onNoteGone: (@MainActor () -> Void)?
    @ObservationIgnored private var closed = false
    /// 표시하려고 멈춘 그림.
    private(set) var markup: CGImage? { didSet { updateDrafting() } }
    var note = "" { didSet { updateDrafting() } }
    private(set) var sending = false
    /// 한마디를 보내지 못한 이유.
    private(set) var failure: String?

    init(preview: BrowserPreview, onNoteGone: (@MainActor () -> Void)? = nil) {
        self.preview = preview
        self.onNoteGone = onNoteGone
    }

    var message: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }
    var tooLong: Bool { SkillInputField.overflow(note, limit: ContractConstants.sendTextMaxChars) > 0 }

    /// 조작 중이 아니고 보이는 그림이 있을 때만 표시할 수 있다. 보관한 마지막 화면도 된다.
    var canMark: Bool { preview.control == nil && preview.hasImage }

    func beginMarkup() {
        guard canMark else { return }
        markup = preview.displayedImage
    }

    func cancelMarkup() { markup = nil }

    /// 권한을 돌려주고, 반환이 확인되면 한마디를 보낸다. 이미 돌려줬으면 한마디만 보낸다.
    func handOff(release: @MainActor () async -> Bool, send: (@MainActor (String) async -> String?)?) async {
        guard !sending, !tooLong else { return }
        sending = true
        failure = nil
        defer { sending = false }
        if preview.control != nil {
            guard await release() else {
                if !message.isEmpty { failure = Self.releaseFailure }
                return
            }
        }
        guard !closed, !message.isEmpty, let send else { return }
        failure = await send(message)
        if failure == nil { note = "" }
    }

    func close() {
        markup = nil
        note = ""
        closed = true
        onNoteGone?()
    }

    /// 쓰는 동안에는 새 답의 화면이 나와도 이 화면을 거두지 않는다.
    private func updateDrafting() {
        guard !closed else { return }
        let drafting = markup != nil || !message.isEmpty
        if preview.drafting != drafting { preview.drafting = drafting }
    }
}

/// 고른 주제의 확대 창. 금융·아티팩트 화면은 가려 둔 본 채팅 위에 같은 채팅을 하나 더 그리므로, 채팅이 아니라 전체 화면에 한 번만 붙인다.
struct BrowserPreviewWindowSlot: View {
    let model: TerminalModel

    var body: some View {
        if let entry = model.browserHistory.enlargedEntry, entry.topicID == model.selectedTopic?.id,
           let client = model.pluginClient {
            BrowserPreviewWindowHost(
                client: client, topicID: entry.topicID, deliveryID: entry.deliveryID, preview: entry.preview,
                displayName: { StaffNames.displayName(of: $0, model: model) }, headProfile: model.head?.profile,
                onAttach: { await model.attachBrowserPhoto($0, topicID: entry.topicID) },
                onHandOff: { await model.sendBrowserNote($0, topicID: entry.topicID) },
                onNoteGone: { model.forgetBrowserNote() })
                .id(ObjectIdentifier(entry.preview))
        }
    }
}

/// 확대 창과 창이 열린 동안의 연결을 소유한다. 게으른 목록의 행이 사라져도 남도록 목록 밖에 붙인다.
struct BrowserPreviewWindowHost: View {
    let client: PluginClient
    let topicID: String
    let deliveryID: String
    let preview: BrowserPreview
    var displayName: @MainActor (String) -> String
    /// 화면 주인이 이 프로필이 아니면 위임받은 직원의 화면이다.
    var headProfile: String?
    /// 표시한 그림을 입력칸에 붙인다. 붙였으면 nil, 못 붙였으면 이유.
    var onAttach: (@MainActor (PendingFile) async -> String?)?
    /// 한마디를 헤드에게 보낸다. 보냈으면 nil, 못 보냈으면 이유.
    var onHandOff: (@MainActor (String) async -> String?)?
    /// 쓰던 한마디가 사라졌다.
    var onNoteGone: (@MainActor () -> Void)?
    @Local private var draft: BrowserPreviewDraft

    init(client: PluginClient, topicID: String, deliveryID: String, preview: BrowserPreview,
         displayName: @escaping @MainActor (String) -> String = { $0 }, headProfile: String? = nil,
         onAttach: (@MainActor (PendingFile) async -> String?)? = nil,
         onHandOff: (@MainActor (String) async -> String?)? = nil,
         onNoteGone: (@MainActor () -> Void)? = nil) {
        self.client = client
        self.topicID = topicID
        self.deliveryID = deliveryID
        self.preview = preview
        self.displayName = displayName
        self.headProfile = headProfile
        self.onAttach = onAttach
        self.onHandOff = onHandOff
        self.onNoteGone = onNoteGone
        _draft = Local(wrappedValue: BrowserPreviewDraft(preview: preview, onNoteGone: onNoteGone))
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .browserControlWindow(isPresented: Bindable(preview).enlarged, title: "브라우저 직접 조작") {
                BrowserPreviewWindowContent(client: client, topicID: topicID, deliveryID: deliveryID,
                                            preview: preview, draft: draft, displayName: displayName,
                                            headProfile: headProfile, onAttach: onAttach, onHandOff: onHandOff)
            }
            .task(id: BrowserPreviewView.ReadID(streaming: streaming, version: preview.readVersion)) {
                guard streaming else { return }
                await preview.watch(enlarged: true) { proof, small in
                    try await client.browserPreviewEvents(topicID: topicID, deliveryID: deliveryID,
                                                          control: proof, small: small)
                }
            }
            .onChange(of: preview.enlarged) { _, open in
                if !open { close() }
            }
            .onChange(of: preview.collapsed) { _, collapsed in
                if collapsed { preview.enlarged = false }
            }
            .onDisappear {
                preview.enlarged = false
                close()
            }
    }

    private var streaming: Bool { preview.streaming && preview.enlarged }

    /// 쓰던 것을 버리고 권한을 돌려준다. 이어받을 행이 없으면 화면도 비운다.
    private func close() {
        draft.close()
        draft = BrowserPreviewDraft(preview: preview, onNoteGone: onNoteGone)
        if preview.inRow || preview.finished { preview.endInteraction() } else { preview.clear() }
    }
}

private struct BrowserPreviewWindowContent: View {
    let client: PluginClient
    let topicID: String
    let deliveryID: String
    let preview: BrowserPreview
    let draft: BrowserPreviewDraft
    let displayName: @MainActor (String) -> String
    let headProfile: String?
    let onAttach: (@MainActor (PendingFile) async -> String?)?
    let onHandOff: (@MainActor (String) async -> String?)?
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if let image = draft.markup, let onAttach {
                BrowserMarkupView(image: image, onCancel: { draft.cancelMarkup() }) { png in
                    let reason = await onAttach(PendingFile(name: "브라우저 화면.png", mime: "image/png", data: png))
                    if reason == nil { preview.enlarged = false }
                    return reason
                }
            } else {
                VStack(spacing: 0) {
                    toolbar
                    if let size = preview.imageSize {
                        largeImage(size)
                    } else {
                        Text("화면 없음").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    interactionBar
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.agentBubble)
        .privacySensitive()
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            BrowserPreviewStatus(preview: preview, displayName: displayName, showsSite: true)
            BrowserPreviewIconButton(title: "작게 보기", symbol: "arrow.down.right.and.arrow.up.left") {
                preview.enlarged = false
            }
        }
        .lineLimit(1)
        .foregroundStyle(palette.cardInk)
        .frame(minHeight: 26)
        .padding(6)
    }

    private func largeImage(_ size: CGSize) -> some View {
        let document = preview.documentID
        return BrowserPreviewCanvas(pipeline: preview.pipeline, imageSize: size, documentID: document,
            enabled: preview.control != nil && preview.directTouch && preview.actionsEnabled,
            send: { event in
                guard preview.control != nil else { return false }
                return preview.enqueue(event, documentID: document, sendWheel: { proof, seq, distance, point in
                    guard let control = preview.control else { throw CancellationError() }
                    try await client.inputBrowserPreview(topicID: topicID, deliveryID: deliveryID,
                        scrollID: proof, scrollSeq: seq, scroll: distance, x: point.x, y: point.y, control: control)
                }, send: sendInput)
            }, onBlur: { preview.discardKeys() })
    }

    private func sendInput(_ id: String, _ event: SecureInputCenter.ScreenInput) async throws {
        guard let control = preview.control else { throw CancellationError() }
        let input: BrowserPreviewInput
        switch event {
        case .click(let p):
            return try await client.clickBrowserPreview(
                topicID: topicID, deliveryID: deliveryID, frameID: id, x: Double(p.x), y: Double(p.y), control: control)
        case let .wheel(delta, p): input = .scroll(delta, x: Double(p.x), y: Double(p.y))
        case .scroll(let delta): input = .scroll(delta, x: 0.5, y: 0.5)
        case .text(let text): input = .text(text)
        case .key(let key): input = .key(key)
        }
        try await client.inputBrowserPreview(topicID: topicID, deliveryID: deliveryID, frameID: id,
                                             input: input, control: control)
    }

    private var interactionBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if onHandOff != nil, preview.control != nil || !draft.note.isEmpty { noteField }
            HStack(spacing: 8) {
                if preview.control != nil {
                    Text("입력칸을 클릭하고 키보드로 입력하세요.").font(.caption)
                }
                Spacer(minLength: 8)
                if onAttach != nil, draft.canMark {
                    // 창을 닫으면 한마디가 사라지므로 남은 글을 먼저 보내거나 지우게 한다.
                    Button("화면에 표시") { draft.beginMarkup() }
                        .buttonStyle(.bordered)
                        .disabled(!draft.message.isEmpty)
                        .accessibilityIdentifier("chat.browserPreview.mark")
                }
                if preview.control != nil {
                    Button("AI에게 권한 넘기기", action: handOff)
                        .disabled(draft.tooLong)
                        .accessibilityIdentifier("chat.browserPreview.release")
                } else {
                    if !draft.message.isEmpty {
                        Button("한마디 보내기", action: handOff)
                            .disabled(draft.tooLong)
                            .accessibilityIdentifier("chat.browserPreview.sendNote")
                    }
                    Button("권한 가져오기", action: takeControl)
                        .disabled(preview.takeUnavailableReason != nil)
                        .accessibilityIdentifier("chat.browserPreview.take")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.accent)
            .controlSize(.regular)
            .frame(minHeight: 32)
            .disabled(preview.busy || draft.sending)
            Text((preview.control == nil ? preview.takeUnavailableReason : nil) ?? preview.notice ?? " ")
                .font(.caption)
                .lineLimit(1)
                .accessibilityIdentifier("chat.browserPreview.notice")
        }
        .foregroundStyle(palette.cardInk)
        .padding(8)
    }

    private var noteField: some View {
        SkillInputField(
            kind: .multiLine(minHeight: 40),
            label: preview.profile == nil || preview.profile == headProfile ? "헤드에게 한마디" : "헤드에게 남길 말",
            text: Bindable(draft).note, placeholder: "권한을 넘길 때 함께 보냅니다 (선택)", error: draft.failure,
            limit: ContractConstants.sendTextMaxChars, accessibilityID: "chat.browserPreview.note")
            .disabled(draft.sending)
    }

    private func takeControl() {
        let document = preview.documentID
        Task {
            guard preview.enlarged, let document, preview.documentID == document else { return }
            let proof = BrowserPreviewControl(topicID: topicID, deliveryID: deliveryID)
            preview.returnControl = { [client, topicID, deliveryID] proof in
                Task { try? await client.releaseBrowserPreviewControl(topicID: topicID, deliveryID: deliveryID, control: proof) }
            }
            await preview.takeControl(proof) { frame, proof in
                try await client.takeBrowserPreviewControl(
                    topicID: topicID, deliveryID: deliveryID, frameID: frame, control: proof)
            }
        }
    }

    private func handOff() {
        // 조합 중인 한글 마지막 글자까지 확정한 뒤 보낸다.
        NSApp.keyWindow?.makeFirstResponder(nil)
        Task {
            await draft.handOff(release: { await preview.releaseControl(release) }, send: onHandOff)
        }
    }

    private func release(_ proof: BrowserPreviewControl) async throws {
        try await client.releaseBrowserPreviewControl(topicID: topicID, deliveryID: deliveryID, control: proof)
    }
}
