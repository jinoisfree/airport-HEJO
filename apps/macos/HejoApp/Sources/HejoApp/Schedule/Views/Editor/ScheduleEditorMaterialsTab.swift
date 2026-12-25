// `참고할 것` 칸: 스킬, 지난 결과, 다른 예약, 바뀔 때만, 스크립트, 파이썬, 작업 폴더.
import SwiftUI

struct ScheduleEditorMaterialsTab: View {
    @Binding var desk: ScheduleEditorDesk
    let choices: ScheduleChoices

    var body: some View {
        ScheduleEditorRow(label: "스킬", note: desk.draft.skills.count > 1 ? "고른 순서대로 읽어요." : nil) { skills }
        ScheduleEditorRow(label: "지난 결과", note: "전에 알려 준 것은 빼고 새 것만 알려 줄 때 켜요.") {
            ScheduleChoice("기억하고 이어서 하기", selected: desk.draft.remembers, id: "schedule.editor.remembers") { desk.draft.remembers.toggle() }
        }
        ScheduleEditorRow(label: "다른 예약의 결과", note: "그 예약의 가장 최근 결과를 함께 읽어요.") { references }
        ScheduleEditorRow(label: "바뀔 때만 실행",
                          note: desk.draft.scriptOnly ? "AI 없이 실행할 때는 쓸 수 없어요." : "지켜보는 내용이 그대로면 실행하지 않아요.") { monitor }
        ScheduleEditorRow(label: "먼저 돌릴 스크립트", note: scriptNote) {
            ScheduleEditorField(label: "스크립트", text: $desk.draft.script, placeholder: "report.py", width: 190, id: "schedule.editor.script")
            ScheduleChoice("AI 없이 스크립트만", selected: desk.draft.scriptOnly, id: "schedule.editor.scriptOnly") { desk.draft.scriptOnly.toggle() }
                .disabled(desk.draft.monitor != .off && !desk.draft.scriptOnly)
        }
        ScheduleEditorRow(label: "파이썬 위치") {
            ScheduleEditorField(label: "파이썬 위치", text: $desk.draft.interpreter, placeholder: "비우면 Hermes 기본", width: 300,
                                id: "schedule.editor.interpreter")
        }
        ScheduleEditorRow(label: "작업 폴더", note: "서버에 있는 폴더예요.") {
            ScheduleEditorField(label: "작업 폴더", text: $desk.draft.workdir, placeholder: "비우면 직원의 기본 폴더", width: 300,
                                id: "schedule.editor.workdir")
        }
    }

    private var scriptNote: String {
        let place = "서버의 Hermes scripts 폴더에 있는 파일 이름이에요."
        return desk.draft.scriptOnly ? place + " 할 일과 스킬은 쓰지 않고, 스크립트가 내보낸 글을 그대로 보내요." : place
    }

    @ViewBuilder private var skills: some View {
        let picked = desk.draft.skills, left = choices.skills.filter { !picked.contains($0) }
        ForEach(Array(picked.enumerated()), id: \.element) { index, name in
            ScheduleEditorPicked(title: picked.count > 1 ? "\(index + 1). \(name)" : name, id: "schedule.editor.skill.\(name)") {
                desk.draft.skills.removeAll { $0 == name }
            }
        }
        ScheduleEditorMenu(label: "스킬 더하기", value: "스킬 더하기", id: "schedule.editor.skill.add") {
            ForEach(left, id: \.self) { name in ScheduleEditorItem(name) { desk.draft.skills.append(name) } }
        }
        .disabled(left.isEmpty)
    }

    @ViewBuilder private var references: some View {
        let picked = desk.draft.references, left = choices.jobs.filter { !picked.contains($0.id) }
        ForEach(picked, id: \.self) { id in
            let name = choices.jobs.first { $0.id == id }?.name ?? (choices.phase == .ready ? "지워진 예약" : id)
            ScheduleEditorPicked(title: name, id: "schedule.editor.reference.\(id)") { desk.draft.references.removeAll { $0 == id } }
        }
        ScheduleEditorMenu(label: "예약 더하기", value: "예약 더하기", id: "schedule.editor.reference.add") {
            ForEach(left) { job in ScheduleEditorItem(job.name) { desk.draft.references.append(job.id) } }
        }
        .disabled(left.isEmpty)
    }

    @ViewBuilder private var monitor: some View {
        let (now, locked) = (desk.draft.monitor, desk.draft.scriptOnly)
        ScheduleChoice("끄기", selected: now == .off, id: "schedule.editor.monitor.off") { desk.draft.monitor = .off }
        switch now {
        case .off:
            ScheduleChoice("웹 주소", selected: false, id: "schedule.editor.monitor.url") { desk.draft.monitor = .url("") }.disabled(locked)
            ScheduleChoice("스크립트", selected: false, id: "schedule.editor.monitor.script") { desk.draft.monitor = .script("") }.disabled(locked)
        case .url(let value):
            ScheduleChoice("웹 주소", selected: true, id: "schedule.editor.monitor.url") {}
            ScheduleChoice("스크립트", selected: false, id: "schedule.editor.monitor.script") { desk.draft.monitor = .script("") }.disabled(locked)
            ScheduleEditorField(label: "지켜볼 웹 주소", text: Binding(get: { value }, set: { desk.draft.monitor = .url($0) }),
                                placeholder: "https://example.com", width: 300, id: "schedule.editor.monitor.value")
        case .script(let value):
            ScheduleChoice("웹 주소", selected: false, id: "schedule.editor.monitor.url") { desk.draft.monitor = .url("") }.disabled(locked)
            ScheduleChoice("스크립트", selected: true, id: "schedule.editor.monitor.script") {}
            ScheduleEditorField(label: "지켜볼 스크립트", text: Binding(get: { value }, set: { desk.draft.monitor = .script($0) }),
                                placeholder: "watch.py", width: 300, id: "schedule.editor.monitor.value")
        }
    }
}
