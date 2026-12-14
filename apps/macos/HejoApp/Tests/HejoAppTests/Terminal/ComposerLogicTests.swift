// 입력창·작업 줄 순수 규칙 시험(키 해석, @ 조각, 초안·히스토리, 첨부 한도, 설정 순환, 활동 글).
import Foundation
import HejoCore
import Testing

@testable import HejoApp

@Suite struct ComposerLogicTests {
    @MainActor @Test func attachmentRequiresTextAndSurvivesOverlappingSend() async {
        let route = "/topics/topic_a/messages"
        let reply = Fixture.sendResult(
            message: Fixture.message("msg_u9", seq: 9, user: true, text: "읽어 줘"),
            deliveries: [Fixture.delivery("dlv_9", message: "msg_u9", state: "running")])
        let h = await TerminalHarness.make { server in
            server.plugin("POST", "/topics/topic_a/attachments") { request in
                guard case .string(let name)? = request.json["name"] else { return .error(400, code: "invalid_request") }
                return .created(#"{"id":"att_\#(name)","name":"\#(name)","mime":"text/plain","size":1,"kind":"file"}"#)
            }
            server.plugin("POST", route, .created(reply))
        }
        defer { h.cleanup() }
        let model = h.model
        await model.attach([PendingFile(name: "a.txt", mime: "text/plain", data: Data([65]))])
        for body in ["", "  \n"] {
            model.setDraftText(body)
            #expect(!model.canSendDraft && model.draft.attachmentTextHint != nil)
            #expect(await model.sendDraft() == false)
            #expect(h.server.sent("POST", route).isEmpty)
            #expect(model.draft.uploadedAttachmentIDs == ["att_a.txt"])
        }
        model.setDraftText("읽어 줘")
        #expect(model.canSendDraft && model.draft.attachmentTextHint == nil)
        let gate = h.server.gate("POST", route)
        let send = Task { await model.sendDraft() }
        #expect(await waitUntil { !h.server.sent("POST", route).isEmpty })
        await model.attach([PendingFile(name: "b.txt", mime: "text/plain", data: Data([66]))])
        gate.open()
        #expect(await send.value)
        #expect(h.server.sent("POST", route).first?.json["attachments"] == .array([.string("att_a.txt")]))
        #expect(model.draft.uploadedAttachmentIDs == ["att_b.txt"])
    }

    // 규칙: 키 코드는 물리 키로 구별한다(Return 36·키패드 Enter 76, Esc 53, ↑126 ↓125, Tab 48, / 44).
    @Test func keyCodesMapToComposerKeys() {
        #expect([36, 76, 53, 126, 125, 48, 44, 0].map { ComposerKey(keyCode: $0) } == [.returnKey, .returnKey, .escape, .up, .down, .tab, .slash, .other])
    }

    // 규칙: 입력기 조합 중에는 어떤 키도 가로채지 않는다(⌘/·⇧Tab·Esc 포함).
    @Test func composingNeverIntercepts() {
        let context = ComposerKeyContext(mentionOpen: true, running: true, draftIsEmpty: true, browsingHistory: true)
        for key in [ComposerKey.returnKey, .escape, .up, .down, .tab, .slash] {
            for (shift, command) in [(false, false), (true, false), (false, true), (true, true)] {
                let event = ComposerKeyEvent(key: key, shift: shift, command: command, hasMarkedText: true)
                #expect(ComposerKeyPolicy.decide(event, context: context) == .passThrough)
            }
        }
    }

    // 규칙: Esc는 목록이 열려 있으면 닫기, 아니면 진행 중일 때만 정지, 그 밖에는 그대로 둔다. ↓는 히스토리 보는 중에만 가로챈다.
    @Test func escapeAndArrowsDependOnContext() {
        func decide(_ key: ComposerKey, _ context: ComposerKeyContext) -> ComposerKeyAction { ComposerKeyPolicy.decide(ComposerKeyEvent(key: key), context: context) }
        #expect(decide(.escape, ComposerKeyContext(mentionOpen: true, running: true)) == .closeMention)
        #expect(decide(.escape, ComposerKeyContext(running: true)) == .stop)
        #expect(decide(.escape, ComposerKeyContext()) == .passThrough)
        #expect(decide(.down, ComposerKeyContext(browsingHistory: true)) == .historyNewer)
        #expect(decide(.down, ComposerKeyContext()) == .passThrough)
        #expect(decide(.up, ComposerKeyContext(draftIsEmpty: false, browsingHistory: true)) == .historyOlder)
        #expect(ComposerKeyPolicy.decide(ComposerKeyEvent(key: .up, shift: true), context: ComposerKeyContext(draftIsEmpty: true)) == .passThrough)
    }

    // 규칙: @ 조각은 글 맨 앞이나 공백 뒤에서만 시작하고, 커서까지의 글자가 질의다. 후보는 앞글자 일치가 먼저다.
    @Test func mentionDetectionAndSuggestions() {
        #expect(MentionQuery.detect(text: "안녕 @at", caret: 7) == MentionQuery(start: 3, length: 3, query: "at"))
        #expect(MentionQuery.detect(text: "@", caret: 1) == MentionQuery(start: 0, length: 1, query: ""))
        #expect(MentionQuery.detect(text: "안녕 @at 그리고", caret: 12) == nil)        // 커서 앞 단어가 @로 시작하지 않는다
        #expect(MentionQuery.detect(text: "a@b", caret: 3) == nil)
        let members = [Member(profile: "atlas", displayName: "Atlas", role: nil, status: .standby, joinedAt: ""),
                       Member(profile: "nova", displayName: "Natalia", role: nil, status: .standby, joinedAt: "")]
        #expect(MentionQuery.suggestions(for: "at", members: members).map(\.profile) == ["atlas", "nova"])   // 앞글자 일치(Atlas) 먼저, 포함(Natalia) 뒤
        #expect(MentionQuery.suggestions(for: "zz", members: members).isEmpty)
        let query = MentionQuery(start: 3, length: 3, query: "at")
        let applied = query.applying(members[0], to: "안녕 @at 그리고")
        #expect(applied.text == "안녕 @atlas 그리고" && applied.caret == 10)
    }

    // 규칙: 지난 메시지 보기는 최근 것부터, 고치면 끝나고, 끝까지 내려오면 보던 글로 돌아간다. 연속 중복은 한 번만.
    @Test func draftHistoryBrowsing() {
        let messages = [
            Message(id: "1", topicID: "t", seq: 1, authorKind: .user, text: "하나", state: .completed, createdAt: ""),
            Message(id: "2", topicID: "t", seq: 2, authorKind: .agent, authorProfile: "a", text: "답", state: .completed, createdAt: ""),
            Message(id: "3", topicID: "t", seq: 3, authorKind: .user, text: "둘", state: .completed, createdAt: ""),
            Message(id: "4", topicID: "t", seq: 4, authorKind: .user, text: "둘", state: .completed, createdAt: ""),
        ]
        let history = TopicDraft.history(from: messages)
        #expect(history == ["하나", "둘"])
        var draft = TopicDraft()
        draft.text = "쓰던"
        #expect(draft.historyOlder(history) && draft.text == "둘")
        #expect(draft.historyOlder(history) && draft.text == "하나")
        #expect(draft.historyNewer(history) && draft.text == "둘")
        #expect(draft.historyNewer(history) && draft.text == "쓰던" && !draft.isBrowsingHistory)
        _ = draft.historyOlder(history)
        draft.edit("둘!", history: history)
        #expect(!draft.isBrowsingHistory)
        #expect(!TopicDraft().isBrowsingHistory && { var d = TopicDraft(); return !d.historyOlder([]) }())
    }

    // 규칙: 같은 내용의 재시도는 같은 ID, 내용이 바뀌면 새 ID, 성공 뒤에는 새 ID.
    @Test func submissionTrackerReusesIDForSameContent() {
        var tracker = SubmissionTracker()
        var counter = 0
        func make() -> String { counter += 1; return "id\(counter)" }
        let a = SubmissionTracker.fingerprint(text: "x", to: ["mira"], attachments: nil, mode: nil)
        let b = SubmissionTracker.fingerprint(text: "x", to: ["mira"], attachments: ["att"], mode: nil)
        #expect(tracker.id(for: a, make: make) == "id1" && tracker.id(for: a, make: make) == "id1")
        #expect(tracker.id(for: b, make: make) == "id2")
        tracker.reset()
        #expect(tracker.id(for: b, make: make) == "id3")
    }

    // 규칙: 첨부 한도 — 개당 16MB, 이미지 10개, 전체 20개, 빈 파일 거절. 실패한 칩은 세지 않는다.
    @Test func attachmentLimits() {
        func chip(_ n: Int, kind: AttachmentKind, failed: Bool = false) -> AttachmentChip {
            AttachmentChip(id: "\(n)", name: "f\(n)", mime: kind == .image ? "image/png" : "text/plain", size: 1, kind: kind,
                           state: failed ? .failed("x") : .uploading)
        }
        #expect(AttachmentRules.check(name: "a", mime: "text/plain", size: ContractConstants.attachmentMaxBytes, existing: []) == nil)
        #expect(AttachmentRules.check(name: "a", mime: "text/plain", size: ContractConstants.attachmentMaxBytes + 1, existing: []) == .tooLarge(name: "a"))
        #expect(AttachmentRules.check(name: "a", mime: "text/plain", size: 0, existing: []) == .empty(name: "a"))
        let images = (0..<10).map { chip($0, kind: .image) }
        #expect(AttachmentRules.check(name: "a", mime: "image/png", size: 1, existing: images) == .tooManyImages)
        #expect(AttachmentRules.check(name: "a", mime: "text/plain", size: 1, existing: images) == nil)
        #expect(AttachmentRules.check(name: "a", mime: "image/png", size: 1, existing: images + [chip(99, kind: .image, failed: true)]) == .tooManyImages)
        #expect(AttachmentRules.check(name: "a", mime: "image/png", size: 1, existing: Array(images.dropLast()) + [chip(98, kind: .image, failed: true)]) == nil)
        let twenty = (0..<20).map { chip($0, kind: .file) }
        #expect(AttachmentRules.check(name: "a", mime: "text/plain", size: 1, existing: twenty) == .tooMany)
        #expect(AttachmentRules.sizeText(1_572_864) == "1.5MB" && AttachmentRules.sizeText(2048) == "2KB" && AttachmentRules.sizeText(12) == "12B")
    }

    // 규칙: 설정 순환 — 모델은 끝에서 처음으로(둘 미만이면 바꾸지 않음), 추론 Low→…→Max→Low, 허용 Ask→…→Bypass→Ask.
    @Test func settingsCycleWrapsAround() {
        let one = ModelOption(provider: "p", providerName: "P", id: "m1", label: "m1")
        let two = ModelOption(provider: "p", providerName: "P", id: "m2", label: "m2")
        #expect(SettingsCycle.nextModel(current: one.ref, in: [one, two]) == two.ref)
        #expect(SettingsCycle.nextModel(current: two.ref, in: [one, two]) == one.ref)
        #expect(SettingsCycle.nextModel(current: nil, in: [one, two]) == one.ref)
        #expect(SettingsCycle.nextModel(current: one.ref, in: [one]) == nil)
        #expect(SettingsCycle.nextReasoning(current: nil) == .low && SettingsCycle.nextReasoning(current: .max) == .low)
        #expect(SettingsCycle.nextPermission(current: .bypass) == .ask && SettingsCycle.nextPermission(current: nil) == .acceptEdits)
    }

    // 규칙: 활동 글 — 도구는 `도구 사용 중 · 이름 · 요약`, 스킬은 `스킬 읽는 중 · 스킬 이름`(context에서), 생각은 `생각 중`. 사용 요약은 생각을 세지 않고 0인 쪽은 뺀다. 시간 문구.
    @Test func activityTexts() {
        func act(_ kind: ActivityKind, _ name: String, _ context: String? = nil, state: ActivityState = .done, end: String? = "2026-01-01T00:00:12Z") -> Activity {
            Activity(id: name, kind: kind, name: name, label: kind == .thinking ? "생각 중" : name, context: context, state: state,
                     startedAt: "2026-01-01T00:00:00Z", endedAt: end)
        }
        #expect(ActivityText.line(for: act(.tool, "web_search", "비교")) == "도구 사용 중 · web_search · 비교")
        #expect(ActivityText.line(for: act(.tool, "web_search", "비교"), detail: false) == "도구 사용 중 · web_search")
        #expect(ActivityText.line(for: act(.skill, "skill_view")) == "스킬 읽는 중")
        #expect(ActivityText.line(for: act(.skill, "skill_view", "notes")) == "스킬 읽는 중 · notes")
        #expect(ActivityText.line(for: act(.skill, "skills_list")) == "스킬 확인 중 · skills_list")
        #expect(ActivityText.line(for: act(.thinking, "thinking")) == "생각 중")
        #expect(ActivityText.usageSummary([act(.tool, "a"), act(.tool, "b"), act(.skill, "c"), act(.thinking, "thinking")]) == "도구 2개 · 스킬 1개 사용")
        #expect(ActivityText.usageSummary([act(.skill, "c")]) == "스킬 1개 사용")
        #expect(ActivityText.usageSummary([act(.thinking, "thinking")]) == nil)
        #expect(ActivityText.duration(of: act(.tool, "a")) == "12초")
        #expect(ActivityText.duration(of: act(.tool, "a", end: "2026-01-01T00:01:05Z")) == "1분 5초")
        #expect(ActivityText.duration(of: act(.tool, "a", state: .running, end: nil)) == nil)
        #expect(ActivityText.workLine(activities: [act(.tool, "a", state: .done)], hasText: true) == "답변을 작성하고 있습니다")
        #expect(ActivityText.elapsedText(seconds: 65) == "1분 5초" && ActivityText.elapsedText(seconds: 7) == "7초")
        #expect(ActivityText.stateLabel(.running) == "진행" && ActivityText.stateLabel(.failed) == "실패")
    }

    // 규칙: 409 busy·첨부 오류는 무엇을 해야 하는지 알려 주는 문구다.
    @Test func errorTextsForBusyAndAttachments() {
        let m = ServerMessage()
        #expect(TerminalErrorText.text(HejoError.conflict(.memberBusy, m)).contains("뺄 수 없어요"))
        #expect(TerminalErrorText.text(HejoError.conflict(.projectBusy, m)).contains("삭제할 수 없어요"))
        #expect(TerminalErrorText.text(HejoError.conflict(.topicBusy, m)).contains("보관할 수 없어요"))
        #expect(TerminalErrorText.text(HejoError.attachmentTooLarge(m)).contains("16MB"))
        #expect(TerminalErrorText.text(HejoError.conflict(.other, ServerMessage(code: "agent_busy"))).contains("압축할 수 없어요"))
    }
}
