// 상세의 단추와 말. 상태마다 무엇을 보이고 누르면 무엇을 넘기는지 창 없이 정한다.
import Foundation
import HejoCore

enum ScheduleDetailPlan {
    struct Control: Equatable {
        let title: String
        /// `nil`이면 진행 중이라 누를 수 없다.
        let action: ScheduleAction?
        /// 연결이 끊기거나 요청이 진행 중이면 잠근다.
        var changes = true
        var prominent = true
    }

    static func primary(_ state: ScheduleDetailState) -> Control? {
        switch state.primary {
        case .run: Control(title: "지금 실행", action: .run(state.id))
        case .rerun: Control(title: "지금 다시 실행", action: .run(state.id))
        case .starting: Control(title: "시작하는 중", action: nil)
        case .stop: Control(title: "실행 멈추기", action: .openStopPane, prominent: false)
        case .stopping: Control(title: "멈추는 중", action: nil)
        case .answer: Control(title: "대화에서 답하기", action: .openTopic(state.id))
        case .onceMore: Control(title: "한 번 더 실행", action: .onceMore(state.id))
        case .openArtifact: Control(title: "아티팩트 열기", action: .openArtifact(state.id), changes: false)
        case .none: nil
        }
    }

    static func secondary(_ state: ScheduleDetailState) -> Control? {
        switch state.secondary {
        case .edit: Control(title: "고치기", action: .edit(state.id, .basic), prominent: false)
        case .reschedule: Control(title: "다시 예약", action: .edit(state.id, .basic), prominent: false)
        case .turnOffDaily: Control(title: "매일 새로 만들기 끄기", action: .turnOffDaily(state.id), prominent: false)
        case .none: nil
        }
    }

    static func menu(_ item: ScheduleDetailState.MenuItem, id: ScheduleID) -> Control {
        switch item {
        case .runWith: Control(title: "이번만 덧붙여 실행", action: .openPane(.runWith))
        case .notes: Control(title: "메모장", action: .openPane(.notes), changes: false)
        case .pause: Control(title: "멈추기", action: .setOn(id, false))
        case .resume: Control(title: "다시 켜기", action: .setOn(id, true))
        case .at: Control(title: "다음 실행 시각 정하기", action: .openPane(.at))
        case .delete: Control(title: "지우기", action: .delete(id))
        }
    }

    /// 탑승권 오른쪽 칸: 윗줄, 아랫줄, VoiceOver가 읽을 말.
    static func stub(_ state: ScheduleDetailState, text: ScheduleText, now: Date) -> (label: String, word: String, spoken: String) {
        switch state.condition {
        case .running: return ("지금", "실행 중", "지금 실행 중")
        case .finished: return ("예약", "끝남", "끝난 예약")
        case .paused: return ("다음", "멈춤", "멈춘 예약")
        case .broken: return ("일정", "오류", "일정 오류")
        case .stalled: return ("실행기", "멈춤", "예약 실행기가 멈췄어요")
        case .scheduled:
            guard let next = state.next else { return ("다음", "–", "다음 실행 시각을 몰라요") }
            let day = text.relativeDay(next, now: now)
            return ("다음 \(day)", text.clock(next), "다음 실행 \(day) \(text.koreanClock(next))")
        }
    }

    static func alertTitle(_ alert: ScheduleDetailState.Alert, text: ScheduleText, now: Date) -> String {
        let when = alert.at.map { "\(text.relativeDay($0, now: now)) \(text.koreanClock($0))" }
        switch alert.mark {
        case .needsAnswer: return "내 답을 기다리고 있어요"
        case .failed: return when.map { "\($0)에 실패했어요" } ?? "실패했어요"
        case .missed: return when.map { "\($0) 실행을 놓쳤어요" } ?? "실행을 놓쳤어요"
        case .undelivered: return when.map { "\($0) 결과를 보내지 못했어요" } ?? "결과를 보내지 못했어요"
        case .next, .running, .ok, .stopped, .sending, .unknown: return [when, alert.mark.label].compactMap(\.self).joined(separator: " ")
        }
    }
}

/// 메모장에 쓰던 글. 저장이 실패하거나 창을 닫았다 열어도 남는다.
struct ScheduleNotesDraft: Equatable {
    /// 고치던 메모(이름 → 쓰던 내용).
    var edits: [String: String] = [:]
    var name = ""
    var value = ""

    static let maxNameLength = 128
    static let maxValueBytes = 16384

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 저장된 것과 같아진 글을 비운다. 끝의 빈칸은 저장하면서 달라질 수 있어 보지 않는다.
    mutating func settle(_ notes: [ScheduleNote]) {
        for note in notes {
            if let edit = edits[note.key], Self.same(edit, note.value) { edits[note.key] = nil }
            if note.key == trimmedName, !Self.isBlank(value), Self.same(value, note.value) { (name, value) = ("", "") }
        }
    }

    static func canStore(_ value: String) -> Bool { !isBlank(value) && !isTooLong(value) }
    static func isTooLong(_ value: String) -> Bool { value.utf8.count > maxValueBytes }
    private static func isBlank(_ value: String) -> Bool { value.allSatisfy(\.isWhitespace) }

    private static func same(_ left: String, _ right: String) -> Bool {
        left.trimmingCharacters(in: .whitespacesAndNewlines) == right.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
