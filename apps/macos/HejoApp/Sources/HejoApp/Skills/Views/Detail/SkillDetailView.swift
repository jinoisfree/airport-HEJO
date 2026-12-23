// 오른쪽 상세(시안 design-v3의 `.det`). 너비는 바깥이 정하고 안쪽은 그 너비에 맞춰 늘고 준다.
// 값(State)만 그리고 누른 일은 `send`로 넘긴다. 버튼과 글의 판정은 `SkillDetailPlan`에 있다.
import HejoCore
import SwiftUI

struct SkillDetailView: View {
    let state: SkillDetailState
    let send: SkillSend
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            SkillDetailPass(state: state).padding([.horizontal, .top], 12)
            if let error = state.error, !error.isEmpty { errorBanner(error) }
            // 스킬이나 직원이 바뀌면 펼친 설명서와 스크롤 위치를 처음으로 돌린다.
            SkillDetailBody(state: state, send: send).id(state.item.id + "\u{1F}" + state.staff.profile)
            footer
        }
        .font(.system(size: 13))
        .foregroundStyle(palette.cardInk)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(palette.cardBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 12, y: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("스킬 상세")
        .accessibilityIdentifier("skill.detail")
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).accessibilityHidden(true)
            Text(error).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(palette.skillRed)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(palette.skillRed.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.skillRed.opacity(0.6), lineWidth: 1))
        .padding([.horizontal, .top], 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("오류: " + error)
        .accessibilityIdentifier("skill.detail.error")
    }

    private var footer: some View {
        let primary = SkillDetailPlan.primary(state)
        return VStack(alignment: .leading, spacing: 8) {
            if let tool = SkillDetailPlan.skillTool(state) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(palette.ticketNumber).accessibilityHidden(true)
                    Text(SkillDetailPlan.skillToolNotice).font(.system(size: 12.5, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SkillDetailButton(control: tool, face: .pill, send: send)
                }
            }
            if let note = primary.note {
                Text(note).font(.system(size: 12.5)).foregroundStyle(palette.cardSubtle)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("skill.detail.primary.note")
            }
            HStack(spacing: 8) {
                if let remove = SkillDetailPlan.remove(state) {
                    SkillDetailButton(control: remove, face: .danger, send: send)
                }
                SkillDetailButton(control: primary.control, face: .go, fills: true, send: send)
            }
        }
        .padding(12)
        .overlay(alignment: .top) { Rectangle().fill(palette.cardBorder).frame(height: 1) }
    }
}

/// 스크롤되는 가운데: 쉬운 설명, 준비물, 관리, 보안 검사, 설명서, 파일, 출처.
private struct SkillDetailBody: View {
    let state: SkillDetailState
    let send: SkillSend
    @Environment(\.palette) private var palette
    @Local private var expanded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                explanation
                SkillDetailRequirements(state: state, send: send)
                if SkillDetailPlan.showsManage(state) { manage }
                if let scan = state.scan { scanBox(SkillDetailPlan.scan(scan)) }
                document
                if !state.files.isEmpty { files }
                source
            }
            .padding(.horizontal, 20).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }

    // MARK: 쉬운 설명

    @ViewBuilder private var explanation: some View {
        switch state.explanation {
        case .ready(let easy, let byAI):
            easyBox(easy, byAI: byAI)
        case .loading:
            VStack(alignment: .leading, spacing: 10) {
                lead
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(SkillDetailPlan.explanationLoading).foregroundStyle(palette.cardSubtle)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("skill.detail.explanation.loading")
            }
        case .unavailable(let reason, _):
            VStack(alignment: .leading, spacing: 10) {
                lead
                HStack(spacing: 9) {
                    Text(reason).font(.system(size: 12.5)).foregroundStyle(palette.cardSubtle)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("skill.detail.explanation.reason")
                    if let retry = SkillDetailPlan.explanationRetry(state) {
                        SkillDetailButton(control: retry, face: .pill, send: send)
                    }
                }
                .padding(.vertical, 10).padding(.leading, 13).padding(.trailing, 10)
                .skillDetailBox()
            }
        case .none:
            lead
        }
    }

    /// 쉬운 설명이 없을 때의 첫 글: 목록과 같은 요약(영어 원문이면 기기 번역).
    @ViewBuilder private var lead: some View {
        if !state.item.summary.isEmpty {
            SkillTranslatedText(text: state.item.summary,
                                enabled: state.item.needsTranslation && state.language == .korean, showsTag: true)
                .font(.system(size: 14)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func easyBox(_ easy: SkillExplanation, byAI: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                easyLabel("하는 일")
                Spacer(minLength: 0)
                if byAI {
                    SkillDetailTag(text: SkillDetailPlan.byAI).accessibilityIdentifier("skill.detail.explanation.ai")
                }
            }
            easyText(easy.does).padding(.bottom, 13)
            if !easy.uses.isEmpty {
                easyLabel("이럴 때 써요")
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(easy.uses.enumerated()), id: \.offset) { _, use in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Text("•").foregroundStyle(palette.cardSubtle).accessibilityHidden(true)
                            easyText(use)
                        }
                    }
                }
                .padding(.bottom, 13)
            }
            if !easy.say.isEmpty {
                easyLabel("이렇게 말해 보세요")
                easyText(easy.say)
                    .padding(.horizontal, 13).padding(.vertical, 9)
                    .background(palette.accent.opacity(0.2),
                                in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14,
                                                           bottomTrailingRadius: 4, topTrailingRadius: 14))
                    .padding(.top, 2)
            }
            if !easy.needs.isEmpty {
                easyLabel("준비물").padding(.top, 13)
                easyText(easy.needs)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .skillDetailBox(radius: 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("쉬운 설명")
        .accessibilityIdentifier("skill.detail.explanation")
    }

    private func easyLabel(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.cardSubtle)
            .padding(.bottom, 3).accessibilityAddTraits(.isHeader)
    }

    private func easyText(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 관리

    private var manage: some View {
        VStack(alignment: .leading, spacing: 6) {
            SkillDetailHeading(text: "관리")
            VStack(alignment: .leading, spacing: 12) {
                if let plan = SkillDetailPlan.enabledSwitch(state) { SkillDetailSwitchRow(plan: plan, send: send) }
                if let plan = SkillDetailPlan.lockSwitch(state) { SkillDetailSwitchRow(plan: plan, send: send) }
                if let edit = SkillDetailPlan.edit(state) {
                    HStack(spacing: 12) {
                        Text("내용 고치기").font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        SkillDetailButton(control: edit, face: .pill, send: send)
                    }
                }
                if let reason = SkillDetailPlan.removeBlocked(state) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("제거할 수 없어요").font(.system(size: 13, weight: .semibold))
                        Text(reason).font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("skill.detail.remove.reason")
                }
            }
            .padding(.horizontal, 13).padding(.vertical, 12)
            .skillDetailBox()
        }
    }

    // MARK: 보안 검사

    private func scanBox(_ plan: SkillDetailPlan.Scan) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                if plan.busy {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                } else {
                    Image(systemName: scanSymbol(plan.tone)).font(.system(size: 15))
                        .foregroundStyle(plan.tone == .plain ? palette.cardInk : palette.skillTone(plan.tone))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(plan.title).font(.system(size: 13, weight: .semibold))
                    if let detail = plan.detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let control = plan.control { SkillDetailButton(control: control, face: .pill, send: send) }
            }
            .frame(minHeight: 28)
            if !plan.findings.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(plan.findings.enumerated()), id: \.offset) { _, finding in
                        HStack(alignment: .top, spacing: 9) {
                            Text(SkillDetailPlan.severity(finding)).font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(palette.skillRed).fixedSize()
                            VStack(alignment: .leading, spacing: 1) {
                                Text(finding.description).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                                Text(SkillDetailPlan.location(finding)).font(.mono(11)).foregroundStyle(palette.cardSubtle)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .top) { Rectangle().fill(palette.skillBoxBorder).frame(height: 1) }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 8).padding(.trailing, 3)
            }
        }
        .padding(.vertical, 10).padding(.leading, 13).padding(.trailing, 10)
        .skillDetailBox(border: plan.tone == .bad ? palette.skillRed : nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("보안 검사")
        .accessibilityIdentifier("skill.detail.scan.box")
    }

    private func scanSymbol(_ tone: SkillDetailTone) -> String {
        switch tone {
        case .plain: "shield"
        case .ok: "checkmark.shield"
        case .caution, .bad: "exclamationmark.triangle"
        }
    }

    // MARK: 설명서

    @ViewBuilder private var document: some View {
        if SkillDetailPlan.documentCollapsed(state, expanded: expanded) {
            Button { expanded = true } label: {
                Text(SkillDetailPlan.documentOpenTitle).font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(palette.skillBoxBorder, lineWidth: 1))
                    .contentShape(RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.hejo)
            .help("스킬 원문을 펼쳐 보여요")
            .accessibilityLabel(SkillDetailPlan.documentOpenTitle)
            .accessibilityIdentifier(SkillDetailPlan.documentOpenID)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                SkillDetailHeading(text: "설명서")
                switch state.documentPhase {
                case .loading:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                        Text(SkillDetailPlan.documentLoading).foregroundStyle(palette.cardSubtle)
                    }
                case .failed(let reason):
                    HStack(spacing: 9) {
                        Text(reason).font(.system(size: 12.5)).foregroundStyle(palette.skillRed)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("skill.detail.document.error")
                        if let retry = SkillDetailPlan.documentRetry(state) {
                            SkillDetailButton(control: retry, face: .pill, send: send)
                        }
                    }
                    .padding(.vertical, 10).padding(.leading, 13).padding(.trailing, 10)
                    .skillDetailBox()
                case .idle, .ready:
                    if !state.document.isEmpty {
                        // 스크롤과 상자는 이 뷰가 스스로 그린다.
                        SkillDocumentView(markdown: state.document, language: state.language)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("skill.detail.document")
                    } else if state.documentPhase == .ready {
                        Text(SkillDetailPlan.documentEmpty).foregroundStyle(palette.cardSubtle)
                    }
                }
            }
        }
    }

    // MARK: 파일과 출처

    private var files: some View {
        VStack(alignment: .leading, spacing: 6) {
            SkillDetailHeading(text: "파일 \(state.files.count)개")
            Text(state.files.joined(separator: "\n")).font(.mono(11.5)).lineSpacing(5)
                .foregroundStyle(palette.cardSubtle)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("skill.detail.files")
        }
    }

    private var source: some View {
        VStack(alignment: .leading, spacing: 6) {
            SkillDetailHeading(text: "출처")
            VStack(alignment: .leading, spacing: 5) {
                fact("받은 곳", SkillDetailPlan.originLabel(state.item))
                fact("신뢰 등급", state.item.trust.label)
            }
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(name).foregroundStyle(palette.cardSubtle).frame(width: 84, alignment: .leading)
            Text(value).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
