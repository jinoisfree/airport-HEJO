// 설치 안내판. 둘러보기와 설치됨이 함께 쓴다. 출발 안내판과 같은 글자판 부품(`FlapTiles`)으로 그린다.
import SwiftUI

struct SkillJobBoardView: View {
    let jobs: [SkillJob]
    let send: SkillSend

    private static let divider = Color(hex: 0x1B222C)
    private static let subtle = Color(hex: 0x8B93A0)

    var body: some View {
        if !jobs.isEmpty {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(jobs.enumerated()), id: \.element.id) { index, job in
                        row(job).overlay(alignment: .top) {
                            if index > 0 { Rectangle().fill(Self.divider).frame(height: 1) }
                        }
                    }
                }
            }
            .frame(height: SkillJobBoardRules.listHeight(count: jobs.count))
            .padding(.vertical, 8).padding(.leading, 14).padding(.trailing, 8)
            .background(TerminalPalette.boardBackground, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("설치 안내판")
            .accessibilityIdentifier("skill.jobs")
            .onChange(of: jobs) { old, new in announce(old: old, new: new) }
        }
    }

    private func row(_ job: SkillJob) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    Text(job.title).lineLimit(1)
                    Text("→").foregroundStyle(TerminalPalette.boardAmber)
                    Text(job.staffName).lineLimit(1)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(TerminalPalette.boardText)
                Text(job.detail).font(.mono(11, .medium)).foregroundStyle(Self.subtle)
                    .lineLimit(1).truncationMode(.tail).frame(height: 15)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(SkillJobBoardRules.rowLabel(job))
            .accessibilityIdentifier("skill.job.\(job.id.uuidString)")
            FlapTiles(cells: BoardText.statusCells(job.phase.word), ink: Self.ink(job.phase),
                      size: CGSize(width: 11, height: 16), fontSize: 10)
                .accessibilityHidden(true)
            if SkillJobBoardRules.canDismiss(job) {
                Button { send(.dismissJob(job.id)) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Self.subtle)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.hejo)
                .help("끝난 기록을 지워요")
                .accessibilityLabel(SkillJobBoardRules.dismissLabel(job))
                .accessibilityIdentifier("skill.job.dismiss.\(job.id.uuidString)")
            } else {
                // 진행 중인 기록은 지울 수 없다. 글자판 자리가 흔들리지 않게 버튼 너비만 비워 둔다.
                Color.clear.frame(width: 24, height: 24)
            }
        }
        .frame(height: SkillJobBoardRules.rowHeight)
    }

    /// 출발 안내판의 상태 색을 그대로 쓴다(진행 초록, 끝 회색, 실패 빨강).
    static func ink(_ phase: SkillJob.Phase) -> Color {
        switch phase {
        case .boarding, .checking: BoardDisplayKind.boarding.boardInk
        case .departed: BoardDisplayKind.departed.boardInk
        case .delayed: BoardDisplayKind.error.boardInk
        }
    }

    /// 새로 끝난 기록을 VoiceOver로 알린다.
    private func announce(old: [SkillJob], new: [SkillJob]) {
        for job in new where job.phase.finished {
            if old.first(where: { $0.id == job.id })?.phase.finished == true { continue }
            AccessibilityNotification.Announcement(SkillJobBoardRules.rowLabel(job)).post()
        }
    }
}
