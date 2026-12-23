// 설정 > 업무 관리 > 관제실의 '음성대화' 카드. 위는 서버 값(헤드 프로필), 아래는 이 Mac의 통화 설정이다.
import AppKit
import HejoCore
import SwiftUI

struct VoiceSettingsView: View {
    @ObservedObject var model: VoiceSettingsModel
    /// 말투 칸이 쓰는 클립보드(시험은 이름 있는 시험용 클립보드를 넣는다).
    var pasteboard: NSPasteboard = .general
    @Environment(\.palette) private var palette

    private typealias Copy = VoiceSettingsText

    /// 값이 오면서 아래 카드가 밀리는 폭을 줄이려고 읽는 동안에도 자리를 잡아 둔다.
    private static let loadingHeight: CGFloat = 220

    var body: some View {
        SettingsCard(Copy.title) {
            Text(Copy.explain).font(.callout)
                .settingsAnchor(.headVoice)
            server
            Divider()
            thisMac
        }
        .task { await model.load() }
        .onDisappear { model.leave() }
    }

    // MARK: 서버 값

    @ViewBuilder private var server: some View {
        noticeLine(.enabling)
        switch model.state {
        case .idle, .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(Copy.loading).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: Self.loadingHeight, alignment: .topLeading)
        case .failed(let error):
            Text(Copy.problem(error)).foregroundStyle(error == .headMissing ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.controlRoom.voice.problem")
            if model.canTurnOff { restoreRow(Copy.restoreMissingNote) }
            noticeLine(.turningOff)
            Button(Copy.reload) { Task { await model.load() } }
                .disabled(model.action != nil)
                .accessibilityIdentifier("settings.controlRoom.voice.reload")
        case .loaded(let voice):
            if voice.ready { values(voice) } else { consent(voice) }
            noticeLine(.turningOff)
        }
    }

    // MARK: 켜기 전

    @ViewBuilder private func consent(_ voice: HeadVoice) -> some View {
        Text(Copy.consentTitle).fontWeight(.semibold)
        VStack(alignment: .leading, spacing: 6) {
            consentLine("person.crop.circle", Copy.consentAuth(voice.auth), strong: true)
            consentLine("waveform", Copy.consentAudio)
            consentLine("creditcard", Copy.consentAccount)
            consentLine("square.stack.3d.up", Copy.consentScope)
            consentLine("arrow.uturn.backward", Copy.consentUndo)
        }
        HStack(spacing: 8) {
            Button(Copy.enable) { Task { await model.enable() } }
                .buttonStyle(.borderedProminent)
                .disabled(model.action != nil)
                .accessibilityIdentifier("settings.controlRoom.voice.enable")
            progress(.enabling, Copy.enabling)
        }
        if voice.restorable {
            Divider()
            restoreRow(Copy.restoreNote)
        }
    }

    private func consentLine(_ symbol: String, _ text: String, strong: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            Text(text).fontWeight(strong ? .medium : .regular).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    // MARK: 켠 뒤

    @ViewBuilder private func values(_ voice: HeadVoice) -> some View {
        row(Copy.account, Copy.accountNote) {
            Text(Copy.accountValue).fontWeight(.semibold).foregroundStyle(palette.ok)
        }
        Divider()
        modelRow(voice)
        Divider()
        voiceRow(voice)
        Divider()
        instructionsRow
        Divider()
        if voice.restorable {
            row(Copy.turnOff, Copy.turnOffNote) {
                progress(.turningOff, Copy.turningOff)
                Button(Copy.turnOff) { Task { await model.turnOff() } }
                    .disabled(model.action != nil)
                    .accessibilityIdentifier("settings.controlRoom.voice.turnOff")
            }
        } else {
            Text(Copy.nothingToRestore).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func modelRow(_ voice: HeadVoice) -> some View {
        let choice = model.modelChoice
        row(Copy.model, Copy.modelNote) {
            progress(.model)
            Picker(Copy.model, selection: Binding(
                get: { choice.selection },
                set: { tag in
                    guard let tag else { Task { await model.setModel(nil) }; return }
                    guard let ref = choice.reference(for: tag) else { return }
                    Task { await model.setModel(ref) }
                })) {
                Text(Copy.modelNone).tag(nil as AgentModelChoice.Tag?)
                if let line = choice.outsideLine, let tag = choice.outsideTag {
                    Text(line).tag(Optional(tag)).selectionDisabled()
                }
                ForEach(choice.groups) { group in
                    Section(group.title) {
                        ForEach(group.entries) { entry in
                            Text(entry.displayName).tag(Optional(AgentModelChoice.Tag.model(entry.agentRef)))
                        }
                    }
                }
            }
            .labelsHidden().fixedSize()
            .disabled(model.action != nil)
            .accessibilityIdentifier("settings.controlRoom.voice.model")
        }
        if voice.model == nil {
            Text(Copy.modelNoneNote).font(.caption).foregroundStyle(.orange)
        }
        switch model.modelOptionsState {
        case .idle, .loading:
            Text(Copy.modelsLoading).font(.caption).foregroundStyle(.secondary)
        case .failed(let reason):
            modelsProblem(reason)
        case .loaded:
            switch choice.mode {
            case .picker: EmptyView()
            case .notice(let text): modelsProblem(text)
            case .directEntry: modelsProblem(Copy.modelsEmpty)
            }
        }
        noticeLine(.model)
    }

    private func modelsProblem(_ text: String) -> some View {
        HStack(spacing: 8) {
            Text(text).font(.caption).foregroundStyle(.orange)
            Button("모델 목록 다시 불러오기") { Task { await model.loadModels() } }.controlSize(.small)
        }
    }

    @ViewBuilder private func voiceRow(_ voice: HeadVoice) -> some View {
        row(Copy.voice) {
            progress(.voice)
            Picker(Copy.voice, selection: Binding(
                get: { voice.voice },
                set: { name in Task { await model.setVoice(name) } })) {
                Text(Copy.voiceDefault).tag("")
                // 목록 밖의 지금 값은 보이기만 한다.
                if !voice.voice.isEmpty, !voice.voices.contains(voice.voice) {
                    Text(voice.voice).tag(voice.voice).selectionDisabled()
                }
                ForEach(voice.voices, id: \.self) { Text(Copy.voiceName($0)).tag($0) }
            }
            .labelsHidden().fixedSize()
            .disabled(model.action != nil)
            .accessibilityIdentifier("settings.controlRoom.voice.voice")
        }
        noticeLine(.voice)
    }

    @ViewBuilder private var instructionsRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(Copy.instructions)
            Text(Copy.instructionsNote).font(.caption).foregroundStyle(.secondary)
        }
        ComposerTextView(
            text: model.instructions, isEditable: true,
            keyContext: ComposerKeyContext(draftIsEmpty: model.instructions.isEmpty),
            preferences: nil, caretRequest: CaretRequest(),
            font: .systemFont(ofSize: 13), textColor: NSColor(palette.composerInk), maxLines: 6,
            // 창의 실행 취소 기록은 사라진 칸에도 닿는다. 앞서 있던 칸이 알리는 글은 받지 않는다.
            onTextChange: { [revision = model.instructionsRevision] text, _ in
                if revision == model.instructionsRevision { model.editInstructions(text) }
            },
            onCaretChange: { _ in },
            onKeyAction: { action in
                if case .send = action { Task { await model.saveInstructions() } }
            },
            pasteboard: pasteboard,
            accessibilityLabel: Copy.instructions,
            accessibilityIdentifier: "settings.controlRoom.voice.instructions")
            .id(model.instructionsRevision)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.composerBorder, lineWidth: 1))
            .overlay(alignment: .topLeading) {
                if model.instructions.isEmpty {
                    Text(Copy.instructionsPlaceholder)
                        .font(.system(size: 13)).foregroundStyle(palette.composerDim)
                        .padding(.top, ComposerTextView.verticalInset + 4).padding(.leading, 10)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        HStack(spacing: 8) {
            Text(Copy.remaining(model.instructionsRemaining)).font(.caption).monospacedDigit()
                .foregroundStyle(model.instructionsRemaining < 0 ? Color.orange : Color.secondary)
                .accessibilityIdentifier("settings.controlRoom.voice.remaining")
            Spacer()
            progress(.instructions)
            if model.instructionsChanged {
                Button(Copy.discard) { model.discardInstructions() }
                    .disabled(model.action == .instructions)
                    .accessibilityIdentifier("settings.controlRoom.voice.discard")
            }
            Button(Copy.save) { Task { await model.saveInstructions() } }
                .disabled(!model.canSaveInstructions)
                .accessibilityIdentifier("settings.controlRoom.voice.save")
        }
        noticeLine(.instructions)
    }

    private func restoreRow(_ note: String) -> some View {
        row(Copy.restore, note) {
            progress(.turningOff, Copy.turningOff)
            Button(Copy.restoreConfirm) { Task { await model.turnOff() } }
                .disabled(model.action != nil)
                .accessibilityIdentifier("settings.controlRoom.voice.restore")
        }
    }

    // MARK: 이 Mac

    @ViewBuilder private var thisMac: some View {
        let preferences = model.preferences
        Text(Copy.thisMac).font(.caption).foregroundStyle(.secondary)
        row(Copy.greeting) {
            Toggle(Copy.greeting, isOn: Binding(get: { preferences.greeting }, set: { preferences.greeting = $0 }))
                .labelsHidden()
                .accessibilityIdentifier("settings.controlRoom.voice.greeting")
        }
        row(Copy.keepsWhenClosed) {
            Toggle(Copy.keepsWhenClosed, isOn: Binding(
                get: { preferences.keepsWhenClosed }, set: { preferences.keepsWhenClosed = $0 }))
                .labelsHidden()
                .accessibilityIdentifier("settings.controlRoom.voice.keepsWhenClosed")
        }
        row(Copy.idle, Copy.idleNote) {
            Picker(Copy.idle, selection: Binding(get: { preferences.idleMinutes }, set: { preferences.idleMinutes = $0 })) {
                ForEach(VoicePreferences.idleMinuteChoices, id: \.self) { Text("\($0)분").tag($0) }
            }
            .labelsHidden().fixedSize()
            .accessibilityIdentifier("settings.controlRoom.voice.idleMinutes")
        }
    }

    // MARK: 부품

    private func row(_ title: String, _ note: String? = nil, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control()
        }
    }

    @ViewBuilder private func progress(_ action: VoiceSettingsModel.Action, _ text: String = Copy.saving) -> some View {
        if model.action == action {
            ProgressView().controlSize(.small)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func noticeLine(_ place: VoiceSettingsModel.Action) -> some View {
        if let notice = model.notice, notice.place == place {
            Text(notice.text).font(.caption)
                .foregroundStyle(notice.isProblem ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.controlRoom.voice.notice")
        }
    }
}
