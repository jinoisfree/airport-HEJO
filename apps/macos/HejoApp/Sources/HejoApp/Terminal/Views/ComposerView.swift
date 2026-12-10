// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 입력창: ＋ · 모델 · 추론 · 허용 · (여백) · 컨텍스트 · 음성 자리(마이크 기능 없음).
/// 받는 직원은 본문의 @멘션 → 마지막으로 답한 직원 → 프로젝트 담당 순으로 미리 보여 준다.
struct ComposerView: View {
    let model: TerminalModel
    let topic: Topic
    @Environment(\.palette) private var palette
    @Local private var text = ""
    @Local private var sending = false
    @Local private var showsContext = false
    @FocusState private var focused: Bool

    private var recipient: RecipientDisplay {
        RecipientResolver.resolve(text: text, members: model.crew, defaultRecipient: topic.defaultRecipient)
    }

    private var canSend: Bool {
        recipient.canSend && !sending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !topic.archived
    }

    var body: some View {
        let recipient = recipient
        VStack(alignment: .leading, spacing: 6) {
            recipientLine(recipient)
            TextField(recipient.placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...5)
                .frame(minHeight: 44, alignment: .topLeading)
                .focused($focused)
                .onSubmit(submit)
                .disabled(topic.archived)
            HStack(spacing: 6) {
                chip(icon: "plus", label: nil) {}
                    .disabled(true).help("파일 첨부는 아직 지원하지 않아요").opacity(0.5)
                modelMenu
                effortMenu
                permissionMenu
                Spacer(minLength: 0)
                contextButton
                if canSend {
                    Button(action: submit) {
                        Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold))
                            .foregroundStyle(TerminalPalette.amberInk)
                            .frame(width: 32, height: 32).background(Color(hex: 0xF2A900), in: Circle())
                    }
                    .buttonStyle(.plain).keyboardShortcut(.return, modifiers: [.command]).help("보내기")
                }
                // 음성 버튼 자리: v1에는 마이크 기능이 없다.
                Image(systemName: "waveform").font(.system(size: 14))
                    .foregroundStyle(palette.composerInk)
                    .frame(width: 32, height: 32).background(palette.composerVoice, in: Circle())
                    .opacity(0.5).help("음성 대화는 아직 없어요").accessibilityHidden(true)
            }
        }
        .padding(EdgeInsets(top: 12, leading: 16, bottom: 8, trailing: 12))
        .background(palette.composerBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(palette.composerBorder, lineWidth: 1))
        .foregroundStyle(palette.composerInk)
        .padding(EdgeInsets(top: 0, leading: 12, bottom: 12, trailing: 12))
        .onAppear { model.composerTargetChanged(profile: recipient.primaryProfile) }
        .onChange(of: recipient.primaryProfile) { _, profile in model.composerTargetChanged(profile: profile) }
        .onChange(of: topic.id) { _, _ in model.composerTargetChanged(profile: recipient.primaryProfile) }
    }

    // MARK: 받는 직원

    @ViewBuilder private func recipientLine(_ recipient: RecipientDisplay) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right").font(.system(size: 10))
            if let profile = recipient.primaryProfile {
                AvatarView(profile: profile, name: recipient.title, size: 16)
            }
            if recipient.canSend {
                Text(recipient.title).fontWeight(.medium)
            }
            Text(recipient.canSend ? "· " + recipient.reasonText : recipient.reasonText)
                .foregroundStyle(recipient.canSend ? palette.composerDim : TerminalPalette.error)
        }
        .font(.system(size: 11)).foregroundStyle(palette.composerDim)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("받는 직원 \(recipient.title), \(recipient.reasonText)")
    }

    private func submit() {
        guard canSend else { return }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let to = recipient.explicitRecipients
        sending = true
        Task {
            if await model.send(text: body, to: to) { text = "" }
            sending = false
        }
    }

    // MARK: 칩과 메뉴

    private func chip(icon: String, label: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) { chipLabel(icon: icon, label: label) }.buttonStyle(.plain)
    }

    private func chipLabel(icon: String, label: String?) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 13))
            if let label { Text(label).font(.system(size: 13)).lineLimit(1) }
            if label != nil { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(palette.composerDim) }
        }
        .padding(.horizontal, 6).frame(height: 28).frame(minWidth: 28)
        .contentShape(Rectangle())
    }

    private var settings: AgentSettings? { model.composer.settings }

    private var modelMenu: some View {
        let list = model.composer.models
        let current = settings?.model.value ?? list?.current
        let label = list?.models.first { $0.ref == current }?.label ?? current?.id ?? "모델"
        return Menu {
            Section("AI 모델 · \(recipient.title)") {
                ForEach(list?.models ?? [], id: \.ref) { option in
                    Button { Task { await model.updateSettings(SettingsUpdate(model: option.ref)) } } label: {
                        Label(option.label + (option.providerName.isEmpty ? "" : " · " + option.providerName),
                              systemImage: option.ref == current ? "checkmark" : "")
                    }
                }
            }
        } label: { chipLabel(icon: "sparkles", label: label + unappliedMark(settings?.model.applied)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled((list?.models ?? []).isEmpty)
    }

    private var effortMenu: some View {
        let current = settings?.reasoning.value
        return Menu {
            Section("추론 능력") {
                ForEach(ReasoningLevel.allCases, id: \.self) { level in
                    Button { Task { await model.updateSettings(SettingsUpdate(reasoning: level)) } } label: {
                        Label(level.rawValue + " · " + Self.effortHint(level), systemImage: level == current ? "checkmark" : "")
                    }
                }
            }
        } label: { chipLabel(icon: "brain", label: (current?.rawValue ?? "기본") + unappliedMark(settings?.reasoning.applied)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(model.composer.profile == nil)
    }

    private var permissionMenu: some View {
        let current = settings?.permission.value ?? .ask
        return Menu {
            Section("허용 정도") {
                ForEach(PermissionMode.allCases, id: \.self) { mode in
                    Button { Task { await model.updateSettings(SettingsUpdate(permission: mode)) } } label: {
                        Label(mode.rawValue + " · " + Self.permissionHint(mode), systemImage: mode == current ? "checkmark" : "")
                    }
                }
            }
        } label: { chipLabel(icon: "checkmark.shield", label: current.rawValue + unappliedMark(settings?.permission.applied)) }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(model.composer.profile == nil)
    }

    /// Hermes가 지원하지 않아 적용되지 않은 항목은 칩에 표시한다(저장은 됨).
    private func unappliedMark(_ applied: Bool?) -> String { applied == false ? " (미적용)" : "" }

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
        case .ask: return "명령·파일 쓰기마다 허락 요청"
        case .acceptEdits: return "파일 수정은 자동, 명령은 허락"
        case .plan: return "계획만 세우고 실행 안 함"
        case .bypass: return "허락 없이 모두 실행"
        }
    }

    // MARK: 컨텍스트

    private var contextButton: some View {
        let context = model.composer.context
        let percent = TerminalFormat.contextPercent(used: context?.used, limit: context?.limit, percent: context?.percent)
        return Button { showsContext.toggle() } label: {
            ZStack {
                Circle().stroke(palette.composerTrack, lineWidth: 2.2)
                Circle().trim(from: 0, to: CGFloat(percent ?? 0) / 100)
                    .stroke(palette.composerArc, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 16, height: 16).padding(6)
        }
        .buttonStyle(.plain)
        .help(percent.map { "컨텍스트 \($0)%" } ?? "컨텍스트 사용량을 알 수 없어요")
        .popover(isPresented: $showsContext, arrowEdge: .top) {
            ContextPopover(context: context, percent: percent, flightCode: topic.flightCode, agent: recipient.title)
        }
    }
}

private struct ContextPopover: View {
    let context: AgentContext?
    let percent: Int?
    let flightCode: String
    let agent: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("컨텍스트").font(.system(size: 11)).foregroundStyle(.secondary)
            ProgressView(value: Double(percent ?? 0), total: 100)
            row("사용", usageText)
            row("비율", percent.map { "\($0)%" } ?? "알 수 없음")
            row("이 주제 세션", "\(flightCode) · \(agent)")
            if context?.estimated == true { Text("추정값이에요").font(.system(size: 11)).foregroundStyle(.secondary) }
        }
        .padding(12).frame(width: 240)
    }

    private var usageText: String {
        guard let context, context.used != nil || context.limit != nil else { return "알 수 없음" }
        return "\(TerminalFormat.tokens(context.used)) / \(TerminalFormat.tokens(context.limit)) 토큰"
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack { Text(key).foregroundStyle(.secondary); Spacer(); Text(value).fontWeight(.medium) }.font(.system(size: 12))
    }
}
