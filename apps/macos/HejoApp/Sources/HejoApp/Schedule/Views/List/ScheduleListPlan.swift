// 목록 한 줄에 적을 말과 화살표 키·`아래에 N개 더`의 계산. 창 없이 시험한다.
import SwiftUI

extension ScheduleSection.Kind {
    var title: String {
        switch self {
        case .attention: "확인 필요"
        case .upcoming: "예정"
        case .paused: "멈춤"
        case .finished: "끝남"
        }
    }
}

extension ScheduleMark {
    /// 좁은 자리에 쓰는 말.
    var shortLabel: String { self == .needsAnswer ? "답 필요" : label }

    /// 목록과 주간의 글자 색. 눈에 띌 것만 색을 쓴다.
    func ink(_ palette: TerminalPalette) -> Color {
        isProblem || self == .running || self == .sending ? color(palette) : palette.dim
    }
}

/// 한 줄에 적을 말.
struct ScheduleRowWords: Equatable {
    enum Trailing: Equatable {
        case running, busy
        case quick(ScheduleRow.Quick)
        case last(String)
    }
    /// 왼쪽 시각 칸. 문제가 있으면 그 실행의 시각, 아니면 다음 실행이다.
    let time: String
    let note: String?
    /// 시각 칸이 지난 문제를 말할 때의 결과.
    let alarm: ScheduleMark?
    let dimmed: Bool
    let tag: String?
    /// 문제가 있는 줄에 덧붙이는 다음 실행.
    let nextLine: String?
    let trailing: Trailing
    let spoken: String

    init(_ row: ScheduleRow, now: Date, text: ScheduleText) {
        func moment(_ date: Date) -> String { "\(text.relativeDay(date, now: now)) \(text.clock(date))" }
        dimmed = row.condition == .paused || row.condition == .finished
        if row.problem != nil, let last = row.last, last.isProblem, let at = row.lastAt {
            (time, note, alarm) = (text.clock(at), "\(text.relativeDay(at, now: now)) \(last.shortLabel)", last)
        } else if row.condition == .broken {
            (time, note, alarm) = ("–", "일정 오류", .failed)
        } else if row.condition == .paused {
            (time, note, alarm) = ("멈춤", nil, nil)
        } else if let at = row.next ?? row.lastAt {
            (time, note, alarm) = (text.clock(at), text.relativeDay(at, now: now), nil)
        } else {
            (time, note, alarm) = ("–", nil, nil)
        }
        tag = switch row.source {
        case .user: nil
        case .agent: "직원이 만듦"
        case .artifact: "아티팩트 갱신"
        case .signal: "보기 전용"
        case .hejoInternal: "HEJO 내부용"
        }
        nextLine = alarm != nil ? row.next.map { "다음 \(moment($0))" } : nil

        let last = row.last.map { mark in
            row.lastAt.map { "\(text.relativeDay($0, now: now)) \(mark.label)" } ?? mark.label
        } ?? "기록 없음"
        if row.condition == .running {
            trailing = .running
        } else if row.busy {
            trailing = .busy
        } else if let quick = row.quick {
            trailing = .quick(quick)
        } else {
            trailing = .last(last)
        }

        let condition: String? = switch row.condition {
        case .running: "지금 실행 중"
        case .finished: "끝남"
        case .paused: "멈춤"
        case .broken: "일정 오류"
        case .stalled: "실행기 멈춤"
        case .scheduled: nil
        }
        let next = row.next.map { "다음 실행 \(moment($0))" }
        spoken = [row.name, tag, row.staff.name, row.rhythm, row.place, condition, next, "마지막 결과 \(last)", row.problem]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// 줄과 묶음 제목의 높이가 정해져 있어 스크롤 자리만으로 남은 줄을 센다.
enum ScheduleListPlan {
    static let rowHeight: CGFloat = 56
    static let headerHeight: CGFloat = 28
    /// 아래쪽 `N개 더`가 덮는 높이.
    static let moreHeight: CGFloat = 46

    /// 목록에서 줄 하나의 자리. 예약이 다른 묶음으로 옮겨 가면 다른 자리다. 예약 번호만 쓰면 `LazyVStack`이 옮겨 간 줄을 옛 내용
    /// 그대로 두고 다시 그리지 않는다.
    struct Place: Identifiable {
        struct ID: Hashable { let kind: ScheduleSection.Kind, schedule: ScheduleID }
        let kind: ScheduleSection.Kind
        let row: ScheduleRow
        var id: ID { ID(kind: kind, schedule: row.id) }
    }

    static func places(_ section: ScheduleSection) -> [Place] { section.rows.map { Place(kind: section.kind, row: $0) } }

    /// 고른 줄이 위에 붙은 묶음 제목이나 아래의 `N개 더`에 가려졌으면 옮겨 놓을 자리, 다 보이면 `nil`.
    static func anchor(for id: ScheduleID, in sections: [ScheduleSection], top: CGFloat, height: CGFloat) -> UnitPoint? {
        var y: CGFloat = 0
        for section in sections {
            y += headerHeight
            for row in section.rows {
                if row.id == id {
                    if y < top + headerHeight { return underHeader(height: height) }
                    guard y + rowHeight > top + height - moreHeight else { return nil }
                    return point(height - moreHeight - rowHeight, height: height)
                }
                y += rowHeight
            }
        }
        return nil
    }

    /// 묶음 제목 바로 아래.
    static func underHeader(height: CGFloat) -> UnitPoint { point(headerHeight + 8, height: height) }

    /// 줄의 위 끝이 `offset`에 오는 자리. `scrollTo`는 줄과 칸의 같은 비율 지점을 맞춘다.
    private static func point(_ offset: CGFloat, height: CGFloat) -> UnitPoint {
        UnitPoint(x: 0, y: max(0, offset) / max(1, height - rowHeight))
    }

    /// 보이는 아래 끝이 `bottom`일 때 그 아래에 있는 줄 수. 절반 넘게 보이면 보이는 것으로 친다.
    static func below(_ sections: [ScheduleSection], bottom: CGFloat) -> Int {
        var y: CGFloat = 0, count = 0
        for section in sections {
            y += headerHeight
            for _ in section.rows {
                if y + rowHeight / 2 > bottom - 8 { count += 1 }
                y += rowHeight
            }
        }
        return count
    }

    /// 화살표 키로 옮겨 갈 줄. 고른 줄이 목록에 없으면 첫 줄이고, 끝에서는 움직이지 않는다.
    static func neighbor(of selected: ScheduleID?, step: Int, in sections: [ScheduleSection]) -> ScheduleID? {
        let ids = sections.flatMap(\.rows).map(\.id)
        guard let selected, let index = ids.firstIndex(of: selected) else { return ids.first }
        return ids.indices.contains(index + step) ? ids[index + step] : nil
    }
}
