// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 진행 중인 직원 답 아래 한 줄(H4): 아바타 · 최신 활동 문구 · 경과 초 · 그 직원만 중지.
/// 글자는 반짝이고 '동작 줄이기'에서는 멈춘다. 중지를 요청하면 '중지를 요청했어요'로 바뀐다.
/// 줄 글은 설정 창의 도구·스킬 표시(S15: 자세히·요약·끔)를 따른다.
struct WorkLine: View {
    let message: Message
    let name: String
    let stopRequested: Bool
    var preferences = ChatPreferences()
    let onStop: () -> Void
    @Environment(\.palette) private var palette
    @EffectiveReduceMotion private var reduceMotion

    private var profile: String { message.authorProfile ?? "" }

    var body: some View {
        if reduceMotion {
            TimelineView(.periodic(from: .now, by: 1)) { row(date: $0.date, shimmerTime: nil) }
        } else {
            TimelineView(.animation) { row(date: $0.date, shimmerTime: $0.date.timeIntervalSinceReferenceDate) }
        }
    }

    private func row(date: Date, shimmerTime: TimeInterval?) -> some View {
        let text = stopRequested
            ? ActivityText.stopRequestedText
            : preferences.workLine(activities: message.activities, hasText: !message.text.isEmpty)
        let seconds = ActivityText.elapsedSeconds(since: message.createdAt, now: date)
        return HStack(spacing: 6) {
            AvatarView(profile: profile, name: name, size: 14)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(style(shimmerTime: stopRequested ? nil : shimmerTime))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if let seconds { Text(ActivityText.elapsedText(seconds: seconds)).font(.mono(10)).foregroundStyle(palette.cardSubtle) }
            if !stopRequested {
                Button(action: onStop) {
                    Image(systemName: "stop.fill").font(.system(size: 8, weight: .bold))
                        .foregroundStyle(palette.cardInk)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(palette.cardInk.opacity(0.35), lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("\(name)의 답만 멈추기")
                .accessibilityLabel("\(name) 중지")
                .accessibilityIdentifier("workline.stop")
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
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
                .buttonStyle(.plain)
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
