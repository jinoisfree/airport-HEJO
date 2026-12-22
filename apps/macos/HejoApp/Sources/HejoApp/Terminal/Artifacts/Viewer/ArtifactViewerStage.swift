import AppKit
import HejoCore
import SwiftUI

// 왼쪽 무대의 머리, 띠, 바닥줄(시안의 `.vh`, `.busybar`·`.old`, `.vf`).

// MARK: 머리

struct ArtifactViewerHeader: View {
    @Environment(\.palette) private var palette
    let detail: ArtifactDetail
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let session: ArtifactViewerSession
    let compact: Bool
    let back: () -> Void
    let showVersions: () -> Void

    private var artifact: Artifact { detail.artifact }

    var body: some View {
        HStack(spacing: compact ? 6 : 12) {
            ArtifactViewerAct(
                title: "목록으로", identifier: "artifact.viewer.back", symbol: "chevron.left", compact: true, label: "목록으로 (Esc)",
                enabled: !session.isSaving, action: back)
            titles
            if let draft = model.editing {
                editingButtons(draft)
            } else {
                viewingButtons
            }
        }
        .foregroundStyle(palette.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(ArtifactViewerColors(palette).solid)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.line2).frame(height: 1) }
    }

    private var titles: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(artifact.title).font(.system(size: 15, weight: .semibold)).help(artifact.title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("artifact.viewer.title")
            Text(subtitle).font(.system(size: 12)).foregroundStyle(palette.dim)
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var subtitle: String {
        [artifact.flightCode, artifact.projectName, model.personName(artifact.profile), ArtifactDate.text(artifact.updatedAt)]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // 보는 중

    @ViewBuilder private var viewingButtons: some View {
        let comparing = session.isComparing(model: model, state: state)
        if artifact.version > 1, let shown = model.shownVersion { versions(shown.version) }
        if canEdit, !comparing {
            ArtifactViewerAct(
                title: "직접 고치기", identifier: "artifact.edit.begin", symbol: "pencil", compact: compact,
                label: model.working == nil ? nil : "직원이 고치는 중이라 지금은 고칠 수 없어요", enabled: model.working == nil
            ) { session.beginEditing(model: model, state: state) }
        }
        if model.shownVersion?.kind == .web, !comparing {
            ArtifactViewerAct(
                title: state.showsCode ? "화면 보기" : "코드 보기", identifier: "artifact.code.toggle",
                symbol: state.showsCode ? "globe" : "chevron.left.forwardslash.chevron.right", compact: compact
            ) { state.showsCode.toggle() }
        }
        menu(label: "내보내기", identifier: "artifact.export.menu") {
            ArtifactExportMenu(artifact: artifact, version: model.shownVersion?.version, model: model)
        } title: {
            if compact {
                Image(systemName: "square.and.arrow.up")
            } else {
                HStack(spacing: 6) {
                    Text("내보내기")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
            }
        }
        menu(label: "더 보기", identifier: "artifact.more.menu") {
            ArtifactItemMenu(artifact: artifact, model: model, state: state, inViewer: true)
        } title: {
            Text("···").fontWeight(.bold)
        }
    }

    private var canEdit: Bool {
        guard let shown = model.shownVersion, model.showsLatest, artifact.trashedAt == nil else { return false }
        return shown.kind == .document || shown.kind == .table
    }

    private func versions(_ shown: Int) -> some View {
        HStack(spacing: 0) {
            ArtifactViewerAct(title: "‹", identifier: "artifact.version.previous", label: "이전 판", height: 30, enabled: shown > 1) {
                session.show(shown - 1, model: model, state: state)
            }
            ArtifactViewerAct(title: "\(shown)판", identifier: "artifact.version.current", label: "\(shown)판, 판 기록 보기", height: 30, action: showVersions)
            ArtifactViewerAct(title: "›", identifier: "artifact.version.next", label: "다음 판", height: 30, enabled: shown < artifact.version) {
                session.show(shown + 1, model: model, state: state)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.line, lineWidth: 1))
        .fixedSize()
    }

    private func menu(
        label: String, identifier: String, @ViewBuilder content: () -> some View, @ViewBuilder title: () -> some View
    ) -> some View {
        Menu(content: content) {
            title().font(.system(size: 13)).lineLimit(1).padding(.horizontal, 8).frame(minWidth: 32, minHeight: 32, maxHeight: 32)
        }
        .menuStyle(.button)
        .buttonStyle(.hejo(.row))
        .menuIndicator(.hidden)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .fixedSize()
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    // 고치는 중

    @ViewBuilder private func editingButtons(_ draft: ArtifactEditDraft) -> some View {
        ArtifactViewerAct(title: "취소", identifier: "artifact.edit.cancel", enabled: !session.isSaving) { model.cancelEditing() }
        let enabled = session.canSave(draft)
        Button { session.save(model: model) } label: {
            Text(session.isSaving ? "저장하는 중" : "\(draft.baseVersion + 1)판으로 저장")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(TerminalPalette.amberInk).lineLimit(1)
                .padding(.horizontal, 14).frame(height: 34)
                .background(ArtifactViewerColors.amber, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.hejo)
        .keyboardShortcut("s", modifiers: .command)
        .fixedSize()
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
        .help("저장 (⌘S)")
        .accessibilityIdentifier("artifact.edit.save")
    }
}

// MARK: 띠

struct ArtifactViewerBands: View {
    @Environment(\.palette) private var palette
    let detail: ArtifactDetail
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let session: ArtifactViewerSession
    let pasteboard: NSPasteboard
    @Local private var copied = false

    private var artifact: Artifact { detail.artifact }

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.openError {
                band(TerminalPalette.error) { text(error) }
            }
            if artifact.trashedAt != nil {
                band(palette.accent) {
                    text("지운 결과물이에요")
                    Spacer(minLength: 0)
                    ArtifactViewerLink(title: "되살리기", identifier: "artifact.band.restore") {
                        Task { await model.perform(.restore, ids: [artifact.id]) }
                    }
                }
            }
            if let working = model.working {
                band(palette.ok) {
                    ArtifactWorkingDot()
                    text("\(ArtifactViewerText.subject(model.personName(working.profile))) \(artifact.version + 1)판을 만들고 있어요. 지금 판은 계속 볼 수 있어요.")
                    Spacer(minLength: 0)
                    ArtifactViewerLink(title: "멈추기", identifier: "artifact.band.stop") { Task { await model.stopRevising() } }
                }
            }
            if let draft = model.editing {
                editing(draft)
            } else if session.isComparing(model: model, state: state) {
                comparing
            } else if let shown = model.shownVersion, shown.version < artifact.version {
                old(shown)
            }
        }
    }

    @ViewBuilder private func editing(_ draft: ArtifactEditDraft) -> some View {
        if draft.overLimit > 0 {
            band(TerminalPalette.error) {
                text("\(draft.overLimit.formatted())자 넘었어요. \(ArtifactLimits.content.formatted())자까지 저장할 수 있어요.")
            }
        }
        if let issue = session.saveIssue, let reason = ArtifactViewerText.saveIssue(issue) {
            band(TerminalPalette.error) {
                text(reason)
                Spacer(minLength: 0)
                if session.isConflicted {
                    ArtifactViewerLink(title: copied ? "복사했어요" : "복사", identifier: "artifact.band.copyDraft") {
                        pasteboard.clearContents()
                        copied = pasteboard.setString(draft.text, forType: .string)
                    }
                    .onChange(of: draft.text) { copied = false }
                }
            }
        }
    }

    private var comparing: some View {
        band(palette.accent) {
            text("\((model.shownVersion?.version ?? 1) - 1)판과 비교 중")
            if case .ready(_, _, let count) = session.comparison {
                key("추가 \(count.added)", ArtifactPaper.addedFill)
                key("삭제 \(count.removed)", ArtifactPaper.removedFill)
            }
            Spacer(minLength: 0)
            ArtifactViewerLink(title: "비교 끝내기", identifier: "artifact.band.endCompare") { state.comparing = nil }
        }
    }

    private func old(_ shown: ArtifactContent) -> some View {
        band(palette.accent) {
            text("예전 \(shown.version)판을 보고 있어요.")
            ArtifactViewerLink(title: "최신 \(artifact.version)판 보기", identifier: "artifact.band.latest") {
                session.show(artifact.version, model: model, state: state)
            }
            Spacer(minLength: 0)
            if artifact.canRevert(shown.kind) {
                ArtifactViewerLink(
                    title: "이 판으로 되돌리기", identifier: "artifact.band.revert", enabled: !session.isReverting && model.working == nil
                ) { session.revert(to: shown.version, model: model, state: state) }
            }
        }
    }

    private func band(_ tint: Color, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 10, content: content)
            .font(.system(size: 12.5))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.16))
            .background(ArtifactViewerColors(palette).solid)
    }

    private func text(_ text: String) -> some View {
        Text(text).fixedSize(horizontal: false, vertical: true)
    }

    private func key(_ text: String, _ color: UInt32) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3).fill(Color(hex: color)).frame(width: 10, height: 10)
            Text(text)
        }
        .fixedSize()
    }
}

extension Artifact {
    /// 파일과 지운 것은 되돌릴 수 없다.
    func canRevert(_ kind: ArtifactKind) -> Bool { trashedAt == nil && self.kind != .file && kind != .file }
}

private struct ArtifactWorkingDot: View {
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion
    @Local private var dimmed = false

    var body: some View {
        Circle().fill(palette.ok).frame(width: 8, height: 8).opacity(dimmed ? 0.25 : 1).accessibilityHidden(true)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: true)) { dimmed = true }
            }
    }
}

// MARK: 바닥줄

struct ArtifactViewerFooter: View {
    @Environment(\.palette) private var palette
    let content: ArtifactContent?
    let model: any ArtifactScreenModel
    let state: ArtifactScreenState
    let canQuote: Bool
    let isOpening: Bool
    let showsSide: Bool
    let toggleSide: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                zoom("−", "작게", "artifact.zoom.out", by: -10)
                Text("\(state.zoom)%").monospacedDigit().frame(minWidth: 42).accessibilityIdentifier("artifact.zoom.value")
                zoom("+", "크게", "artifact.zoom.in", by: 10)
            }
            .fixedSize()
            if let content {
                Text(ArtifactViewerText.hint(content, isEditing: model.editing != nil, canQuote: canQuote)).lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                step("이전", "artifact.step.previous", by: -1)
                step("다음", "artifact.step.next", by: 1)
                ArtifactViewerAct(title: showsSide ? "넓게 보기" : "대화 보기", identifier: "artifact.wide.toggle", action: toggleSide)
            }
            .foregroundStyle(palette.ink)
            .fixedSize()
        }
        .font(.system(size: 12))
        .foregroundStyle(palette.dim)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(ArtifactViewerColors(palette).solid)
        .overlay(alignment: .top) { Rectangle().fill(palette.line2).frame(height: 1) }
    }

    private func zoom(_ title: String, _ label: String, _ identifier: String, by change: Int) -> some View {
        let next = state.zoom + change
        return ArtifactViewerAct(title: title, identifier: identifier, label: label, enabled: ArtifactPaper.zoomRange.contains(next)) { state.zoom = next }
            .foregroundStyle(palette.ink)
    }

    private func step(_ title: String, _ identifier: String, by offset: Int) -> some View {
        ArtifactViewerAct(title: title, identifier: identifier, enabled: model.editing == nil && !isOpening && model.canStep(offset)) {
            Task { await model.step(offset) }
        }
    }
}
