import HejoCore
import SwiftUI

/// 변경 기록 한 줄이 보여 주는 값(요약·시각·상태 문구·되돌리기 가능 여부).
struct FinanceChangeLine: Identifiable, Equatable {
    let id: String
    let summary: String
    /// 서버 시각(시간대 포함 ISO 8601)의 날짜와 시·분. 해석할 수 없으면 서버 글자 그대로.
    let stamp: String
    let status: String
    let canUndo: Bool

    init(_ change: FinanceChange) {
        id = change.id
        summary = change.summary.isEmpty ? change.action : change.summary
        stamp = Self.stamp(change.at)
        status = FinanceDeskText.status(change.status)
        canUndo = change.status == .undoable
    }

    /// `2026-01-02T09:05:00+09:00` → `2026-01-02 09:05`(서버가 보낸 시간대의 벽시계 그대로).
    static func stamp(_ at: String) -> String {
        guard at.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}.*/) != nil else { return at }
        return String(at.prefix(10)) + " " + String(at.dropFirst(11).prefix(5))
    }
}

/// 여덟 번째 탭 "변경 기록": 금융 총괄이 도구로 장부를 바꾼 일을 새 것부터 보이고 되돌린다.
struct FinanceChangesView: View {
    let desk: FinanceDesk
    @Environment(\.palette) private var palette

    var body: some View {
        let lines = desk.changes.map(FinanceChangeLine.init)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("금융 총괄이 장부를 바꾼 기록이에요. 화면에서 직접 한 변경은 여기에 남지 않아요.")
                    .font(.callout).foregroundStyle(palette.dim)
                Spacer()
                Button("새로고침", systemImage: "arrow.clockwise") { Task { await desk.reloadChanges() } }
                    .labelStyle(.iconOnly).disabled(desk.undoing != nil)
            }
            if let error = desk.changesError { Text(error).foregroundStyle(.red) }
            if let notice = desk.changesNotice {
                Label(notice, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .accessibilityIdentifier("finance.changes.notice")
            }
            if lines.isEmpty {
                ContentUnavailableView("아직 변경 기록이 없습니다", systemImage: "clock.arrow.circlepath")
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(lines) { line in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(line.summary).bold().lineLimit(2)
                                    Text("\(line.stamp) · \(line.status)").font(.caption.monospacedDigit())
                                        .foregroundStyle(palette.dim)
                                }
                                Spacer()
                                if line.canUndo {
                                    Button("되돌리기") { Task { await desk.undo(line.id) } }
                                        .disabled(desk.undoing != nil)
                                }
                            }
                            .padding(10).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await desk.reloadChanges() }
    }
}
