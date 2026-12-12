// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 진행 중인 직원 답 아래 작업 줄(H4): 끝난 도구·스킬 단계(최근 3개까지, 흐린 글) 위에 쌓이고, 맨 아래 현재 단계 한 줄
/// (현재 글 · 경과 초. 직원 그림은 두지 않는다). 위에 지나간 단계나 '이전 N단계' 줄이 있으면 현재 글도 그 글과 같은 자리(20pt)에서
/// 시작하고, 없으면 들여쓰지 않는다(`WorkLineMetrics.currentIndent`). 보여 주기만 하고 **중지 버튼은 없다**(10단계 사용자 요청). 중지는 입력창 보내기 자리의 정지(I4)로만 한다.
/// 현재 글은 반짝이고 '동작 줄이기'에서는 멈춘다. 중지를 요청하면(I4) '중지를 요청했어요'로 바뀐다.
/// 글은 설정 창의 도구·스킬 표시(S15: 자세히·요약·끔)를 따른다. 끔이면 지나간 단계 없이 진행 안내만 보인다.
struct WorkLine: View {
    let message: Message
    let name: String
    let stopRequested: Bool
    var preferences = ChatPreferences()
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion

    var body: some View {
        let steps = preferences.workSteps(activities: message.activities)
        VStack(alignment: .leading, spacing: 3) {
            if let earlier = steps.earlierText {
                Text(earlier)
                    .font(.system(size: 10)).foregroundStyle(palette.cardSubtle.opacity(0.8))
                    .padding(.leading, WorkLineMetrics.stepIndent)
                    .accessibilityIdentifier("workline.earlier")
            }
            ForEach(steps.steps) { step in stepRow(step) }
            let indent = WorkLineMetrics.currentIndent(hasRowsAbove: steps.earlierText != nil || !steps.steps.isEmpty)
            Group {
                if reduceMotion {
                    TimelineView(.periodic(from: .now, by: 1)) { current(date: $0.date, shimmerTime: nil) }
                } else {
                    TimelineView(.animation) { current(date: $0.date, shimmerTime: $0.date.timeIntervalSinceReferenceDate) }
                }
            }
            .padding(.leading, indent)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
    }

    /// 끝난 단계 한 줄: 상태 표시 · 글 · 걸린 시간. 실패는 빨간 ✕와 `실패`로 구별한다.
    private func stepRow(_ step: WorkSteps.Step) -> some View {
        let tint = step.failed ? TerminalPalette.error : palette.cardSubtle
        return HStack(spacing: 6) {
            Image(systemName: step.failed ? "xmark" : "checkmark")
                .font(.system(size: 8, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 14)
            TrailingTagLayout {
                Text(step.text).font(.system(size: 11)).foregroundStyle(palette.cardSubtle.opacity(0.85))
                    .lineLimit(1).truncationMode(.tail)
                if !step.trailing.isEmpty {
                    Text(step.trailing).font(.mono(10)).foregroundStyle(step.failed ? tint : palette.cardSubtle.opacity(0.85))
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(step.text + (step.failed ? ", 실패" : ", 완료"))
    }

    private func current(date: Date, shimmerTime: TimeInterval?) -> some View {
        let text = stopRequested
            ? ActivityText.stopRequestedText
            : preferences.workLine(activities: message.activities, hasText: !message.text.isEmpty)
        let seconds = ActivityText.elapsedSeconds(since: message.createdAt, now: date)
        return TrailingTagLayout {
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(style(shimmerTime: stopRequested ? nil : shimmerTime))
                .lineLimit(1).truncationMode(.tail)
            if let seconds {
                Text(ActivityText.elapsedText(seconds: seconds)).font(.mono(10)).foregroundStyle(palette.cardSubtle).lineLimit(1)
            }
        }
    }

    private func style(shimmerTime: TimeInterval?) -> AnyShapeStyle {
        guard let time = shimmerTime else { return AnyShapeStyle(palette.cardSubtle) }
        let phase = (time.truncatingRemainder(dividingBy: 1.6)) / 1.6
        return AnyShapeStyle(LinearGradient(
            stops: [
                .init(color: palette.cardSubtle, location: max(0, phase - 0.3)),
                .init(color: palette.cardInk, location: phase),
                .init(color: palette.cardSubtle, location: min(1, phase + 0.3)),
            ],
            startPoint: .leading, endPoint: .trailing))
    }
}

/// 글(첫 자식) 바로 오른쪽 6pt에 꼬리표(둘째 자식: 경과·걸린 시간)를 붙이는 배치. 줄 폭을 넘으면 글만 줄인다.
/// 줄 폭은 모두 차지하고(남는 곳은 비운다) 계산은 `WorkLineMetrics.frames`가 한다.
struct TrailingTagLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (frames, height) = measure(subviews, available: proposal.width)
        return CGSize(width: proposal.width ?? frames.contentWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (frames, _) = measure(subviews, available: bounds.width)
        guard let text = subviews.first else { return }
        text.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                   proposal: ProposedViewSize(width: frames.textWidth, height: nil))
        if subviews.count > 1 {
            subviews[1].place(at: CGPoint(x: bounds.minX + frames.trailingX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        }
    }

    private func measure(_ subviews: Subviews, available: CGFloat?) -> (WorkLineMetrics.Frames, CGFloat) {
        guard let text = subviews.first else { return (WorkLineMetrics.frames(text: 0, trailing: 0, available: available), 0) }
        let textSize = text.sizeThatFits(.unspecified)
        let tagSize = subviews.count > 1 ? subviews[1].sizeThatFits(.unspecified) : .zero
        let frames = WorkLineMetrics.frames(text: textSize.width, trailing: tagSize.width, available: available)
        return (frames, max(textSize.height, tagSize.height))
    }
}

/// 끝난 답 아래 접힌 '도구 N개 · 스킬 M개 사용'(H5). 펼치면 순서대로 이름·요약·상태·걸린 시간.
/// 설정 창의 도구·스킬 표시(S15)가 끔이면 줄 자체가 없고, 요약이면 이름만(생각·요약 글 제외) 보인다.
struct ActivityListView: View {
    let message: Message
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        let preferences = model.chatPreferences
        if let summary = preferences.usageLine(message.activities) {
            let expanded = model.expandedActivities.contains(message.id)
            VStack(alignment: .leading, spacing: 4) {
                Button { model.submit(.toggleActivityList(messageID: message.id)) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                        Text(summary).font(.system(size: 11))
                    }
                    .foregroundStyle(palette.cardSubtle)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.hejo)
                .accessibilityLabel(summary)
                .accessibilityValue(expanded ? "펼침" : "접힘")
                .accessibilityIdentifier("activity.toggle")
                if expanded {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(preferences.listedActivities(message.activities)) { activity in
                            row(activity, showsContext: preferences.toolDisplay == .detailed)
                        }
                        if message.activitiesTruncated {
                            Text("오래된 활동은 생략됐어요").font(.system(size: 10)).foregroundStyle(palette.cardSubtle)
                        }
                    }
                    .padding(8)
                    .background(palette.cardInk.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func row(_ activity: Activity, showsContext: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon(activity.kind)).font(.system(size: 9)).foregroundStyle(palette.cardSubtle).frame(width: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(activity.kind == .thinking ? ActivityText.line(for: activity) : (activity.label.isEmpty ? activity.name : activity.label))
                    .font(.system(size: 11, weight: .medium))
                if showsContext, activity.kind != .thinking, let context = activity.context, !context.isEmpty {
                    Text(context).font(.system(size: 10)).foregroundStyle(palette.cardSubtle).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            Text([ActivityText.stateLabel(activity.state), ActivityText.duration(of: activity)].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 10)).foregroundStyle(activity.state == .failed ? TerminalPalette.error : palette.cardSubtle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ActivityText.line(for: activity) + ", " + ActivityText.stateLabel(activity.state))
    }

    private func icon(_ kind: ActivityKind) -> String {
        switch kind {
        case .tool: return "wrench.and.screwdriver"
        case .skill: return "book"
        case .thinking: return "brain"
        }
    }
}
