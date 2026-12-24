// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// H4와 H5 사이에서 같은 활동 행을 유지한다. 과거 답에는 시계를 만들지 않는다.
struct FlightProgressView: View {
    let message: Message
    let name: String
    let model: TerminalModel
    var clock: Date?
    @EffectiveReduceMotion private var reduceMotion
    @Local private var live = false
    @Local private var finishedAt: Date? = nil

    var body: some View {
        let preferences = model.chatPreferences
        let animate = !reduceMotion && preferences.toolDisplay != .off
        let streaming = message.state == .streaming
        Group {
            if streaming || (live && message.state == .completed && animate) {
                WorkLine(
                    message: message, name: name, stopRequested: streaming && model.isStopRequested(message.authorProfile ?? ""),
                    preferences: preferences, finishedAt: finishedAt, clock: clock,
                    onDepartureEnd: reset)
            } else {
                ActivityListView(message: message, model: model)
            }
        }
        .onChange(of: message.state, initial: true) {
            if streaming {
                live = true
                finishedAt = nil
            } else if live && message.state == .completed && animate {
                finishedAt = clock ?? .now
            } else {
                reset()
            }
        }
        .onChange(of: animate) { if !animate && !streaming { reset() } }
        .onDisappear(perform: reset)
    }

    private func reset() {
        live = false
        finishedAt = nil
    }
}

/// H4. 활동 id별 번호판과 한글 설명, 하단 활주로. 중지는 입력창 I4에서만 한다.
struct WorkLine: View {
    let message: Message
    let name: String
    let stopRequested: Bool
    var preferences = ChatPreferences()
    var finishedAt: Date?
    var clock: Date?
    var onDepartureEnd: () -> Void = {}
    @Environment(\.palette) private var palette
    @Environment(\.isRowVisible) private var isRowVisible
    @EffectiveReduceMotion private var reduceMotion
    @Local private var expanded = true
    @Local private var appeared = Date.now

    /// 행이 보이지 않아 시계를 쉬는가. 끝난 답은 보이지 않아도 출발까지 마쳐야 줄이 접히고 행 높이가 정해진다.
    static func rests(isRowVisible: Bool, finishedAt: Date?) -> Bool { !isRowVisible && finishedAt == nil }

    var body: some View {
        let rows = FlightStep.rows(message: message, preferences: preferences)
        let finished = rows.filter { $0.state != .running }
        let recent = Set(finished.suffix(ActivityText.pastStepLimit).map(\.id))
        let visible = rows.filter { $0.state == .running || recent.contains($0.id) }
        let earlier = finished.count - recent.count
        let active = rows.last { $0.state == .running }
        let hidden = preferences.toolDisplay == .off
        let start = Timestamp.date(from: message.createdAt)
        let status = stopRequested ? ActivityText.stopRequestedText
            : active == nil && (visible.isEmpty || message.activities.contains { $0.kind == .thinking && $0.state == .running })
                ? preferences.workLine(activities: message.activities, hasText: !message.text.isEmpty)
            : "작업 중"

        VStack(alignment: .leading, spacing: 5) {
            if expanded && !visible.isEmpty {
                if earlier > 0 || message.activitiesTruncated {
                    Text(message.activitiesTruncated ? "오래된 활동은 생략됐어요" : "이전 \(earlier)단계")
                        .font(.system(size: 10)).foregroundStyle(palette.cardSubtle)
                        .padding(.leading, 44)
                        .accessibilityIdentifier("workline.earlier")
                }
                ForEach(visible) { step in stepRow(step) }
            }
            TimelineView(.animation(
                minimumInterval: reduceMotion || hidden ? 1 : 1.0 / 30,
                paused: clock != nil || Self.rests(isRowVisible: isRowVisible, finishedAt: finishedAt))) { tick in
                let now = clock ?? tick.date
                let phase = FlightPhase(now: now, finishedAt: finishedAt)
                HStack(spacing: 6) {
                    if visible.isEmpty && finishedAt == nil {
                        Text(status).lineLimit(1).layoutPriority(1)
                    }
                    if !hidden {
                        FlightRunway(elapsed: max(0, now.timeIntervalSince(appeared)),
                                      departureElapsed: phase.departure, reduceMotion: reduceMotion)
                            .accessibilityHidden(true)
                    }
                    if !expanded, let active, !stopRequested, finishedAt == nil {
                        Text(active.text).lineLimit(1)
                    } else if !visible.isEmpty || finishedAt != nil {
                        Text(phase.departure != nil ? "DEPARTED" : finishedAt != nil ? "작업 완료" : status)
                            .lineLimit(1).layoutPriority(1)
                            .frame(minWidth: 62, alignment: .trailing)
                    }
                    if let start {
                        let seconds = max(0, Int((finishedAt ?? now).timeIntervalSince(start)))
                        Text(ActivityText.elapsedText(seconds: seconds)).font(.mono(10)).fixedSize()
                            .frame(minWidth: 38, alignment: .trailing)
                    }
                    if !visible.isEmpty {
                        Button { expanded.toggle() } label: {
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .frame(width: 20, height: 22).contentShape(Rectangle())
                        }
                        .buttonStyle(.hejo)
                        .accessibilityLabel(expanded ? "단계 접기" : "단계 펼치기")
                    }
                }
                .font(.system(size: 11)).foregroundStyle(palette.cardSubtle)
                .onChange(of: phase.ended, initial: true) { if phase.ended { onDepartureEnd() } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
    }

    private func stepRow(_ step: FlightStep) -> some View {
        let tint = step.state == .failed ? TerminalPalette.error
            : step.state == .running ? palette.cardInk : palette.cardSubtle
        return HStack(spacing: 8) {
            // 보이지 않는 행의 번호판은 테두리 빛을 돌리지 않는다.
            FlightGate(number: step.number, state: step.state, reduceMotion: reduceMotion || !isRowVisible)
            TrailingTagLayout {
                Text(step.text).font(.system(size: 12)).lineLimit(1)
                if !step.trailing.isEmpty {
                    Text(step.trailing).font(.mono(10)).lineLimit(1)
                }
            }
            .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(step.number)단계, \(step.text), \(ActivityText.stateLabel(step.state))")
    }
}

@MainActor
struct FlightPhase {
    let departure: TimeInterval?
    let ended: Bool

    init(now: Date, finishedAt: Date?) {
        guard let finishedAt else {
            departure = nil
            ended = false
            return
        }
        let lift = finishedAt.addingTimeInterval(FlightGate.flipDuration)
        departure = now >= lift ? now.timeIntervalSince(lift) : nil
        ended = now >= lift.addingTimeInterval(FlightRunway.departureDuration)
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
        let browser = ActivityText.browserStep(activity)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon(activity.kind)).font(.system(size: 9)).foregroundStyle(palette.cardSubtle).frame(width: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(activity.kind == .thinking ? ActivityText.line(for: activity)
                     : browser?.action ?? (activity.label.isEmpty ? activity.name : activity.label))
                    .font(.system(size: 11, weight: .medium))
                if showsContext, activity.kind != .thinking,
                   let context = browser == nil ? activity.context : browser?.summary, !context.isEmpty {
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
