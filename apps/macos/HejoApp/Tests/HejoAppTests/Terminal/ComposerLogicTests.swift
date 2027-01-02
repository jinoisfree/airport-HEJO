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

    @Test func historyNewerStaysInRangeWhenVisibleHistoryShrinks() {
        var draft = TopicDraft()
        draft.text = "쓰던 글"
        let history = ["하나", "둘", "셋"]
        for _ in history { #expect(draft.historyOlder(history) == true) }
        var cleared = draft
        #expect(cleared.historyNewer([]) == true)
        #expect(cleared.text == "쓰던 글" && !cleared.isBrowsingHistory)
        #expect(draft.historyNewer(["셋"]) == true)
        #expect(draft.text == "셋")
        #expect(draft.historyNewer(["셋"]) == true)
        #expect(draft.text == "쓰던 글" && !draft.isBrowsingHistory)
    }

    @Test func textEditsLoadHistoryOnlyWhileBrowsing() {
        var draft = TopicDraft()
        var loads = 0
        func loadHistory() -> [String] {
            loads += 1
            return ["보낸 글"]
        }

        for text in ["ㅎ", "하", "한", "한글"] {
            draft.edit(text, history: loadHistory())
            #expect(draft.text == text)
        }
        #expect(loads == 0)

        let wentBack = draft.historyOlder(["보낸 글"])
        #expect(wentBack)
        draft.edit("보낸 글", history: loadHistory())
        #expect(loads == 1 && draft.isBrowsingHistory)
        let restored = draft.historyNewer(["보낸 글"])
        #expect(restored)
        #expect(draft.text == "한글")

        let revisited = draft.historyOlder(["보낸 글"])
        #expect(revisited)
        draft.edit("보낸 글을 수정", history: loadHistory())
        #expect(loads == 2 && !draft.isBrowsingHistory)
        draft.edit("보낸 글을 수정 중", history: loadHistory())
        #expect(loads == 2 && draft.text == "보낸 글을 수정 중")
    }

    // 규칙: 같은 내용의 재시도는 같은 ID, 내용이 바뀌면 새 ID, 성공 뒤에는 새 ID.
    @Test func submissionTrackerReusesIDForSameContent() {
        var tracker = SubmissionTracker()
        var counter = 0
        func make() -> String { counter += 1; return "id\(counter)" }
        let a = SubmissionTracker.fingerprint(text: "x", to: ["mira"], attachments: nil)
        let b = SubmissionTracker.fingerprint(text: "x", to: ["mira"], attachments: ["att"])
        #expect(tracker.id(for: a, make: make) == "id1" && tracker.id(for: a, make: make) == "id1")
        #expect(tracker.id(for: b, make: make) == "id2")
        tracker.reset()
        #expect(tracker.id(for: b, make: make) == "id3")
    }

    private func draft(_ text: String, chips: [String] = [], id: String? = nil) -> TopicDraft {
        var draft = TopicDraft()
        draft.text = text
        draft.attachments = chips.map { chip($0) }
        if let id { _ = draft.tracker.id(for: fingerprint(draft)) { id } }
        return draft
    }

    private func chip(_ id: String) -> AttachmentChip {
        AttachmentChip(id: id, name: id, mime: "text/plain", size: 1, kind: .file,
                       state: .uploaded(Attachment(id: "att_\(id)", name: id, mime: "text/plain", size: 1, kind: .file)))
    }

    private func fingerprint(_ draft: TopicDraft) -> String {
        SubmissionTracker.fingerprint(
            text: draft.text.trimmingCharacters(in: .whitespacesAndNewlines), to: nil, attachments: draft.uploadedAttachmentIDs)
    }

    // 규칙: 보내는 순간 글·첨부·재시도 id·지난 메시지 보기를 비우고 전달 상태는 둔다. 같은 글을 이어서 또 보내면 새 id다.
    @Test func didSendClearsDraftAtTheMomentOfSending() {
        var current = draft("", chips: ["a"])
        #expect(current.historyOlder(["지난 글"]) && current.text == "지난 글")
        current.deliveries = [Delivery(id: "d", messageID: "m", recipientProfile: "mira", topicSessionID: "s", state: .running)]
        #expect(current.tracker.id(for: fingerprint(current)) { "c1" } == "c1")
        let snapshot = current
        current.didSend(snapshot)
        #expect(current.text.isEmpty && current.attachments.isEmpty && !current.isBrowsingHistory)
        #expect(current.deliveries == snapshot.deliveries)
        #expect(current.tracker == SubmissionTracker())
        current.text = snapshot.text
        current.attachments = snapshot.attachments
        #expect(current.tracker.id(for: fingerprint(current)) { "c2" } == "c2")
    }

    // 규칙: 되돌린 글을 고치지 않고 다시 보내면 보내는 방식이 달라도 같은 id, 고치면 새 id.
    @Test func restoredDraftReusesIDRegardlessOfMode() {
        var current = draft("안녕", chips: ["a"], id: "c1")
        current.deliveryMode = .steer
        let snapshot = current
        current.didSend(snapshot)
        current.deliveryMode = nil
        current.restore(snapshot)
        #expect(current.text == "안녕" && current.attachments == snapshot.attachments)
        #expect(current.deliveryMode == nil)
        for mode in [SendMode.queue, .steer] {
            current.deliveryMode = mode
            #expect(current.tracker.id(for: fingerprint(current)) { "새 id" } == "c1")
        }
        current.edit("안녕!", history: [])
        #expect(current.tracker.id(for: fingerprint(current)) { "c2" } == "c2")
    }

    // 규칙: 그 사이 쓴 글은 되돌린 글 뒤에 줄바꿈으로 잇는다. 같은 글은 겹치지 않고, 빈 쪽은 줄바꿈을 만들지 않는다.
    @Test func restorePutsFailedTextBeforeNewText() {
        for (written, failed, expected) in [
            ("", "보낸 글", "보낸 글"), ("새 글", "보낸 글", "보낸 글\n새 글"), ("보낸 글", "보낸 글", "보낸 글"),
            (" \n", "보낸 글", "보낸 글"), ("새 글", "", "새 글"),
        ] {
            var current = draft(written)
            current.restore(draft(failed))
            #expect(current.text == expected)
        }
        // 이어 붙은 글은 다른 내용이라 새 id로 나간다.
        var current = draft("새 글")
        current.restore(draft("보낸 글", id: "c1"))
        #expect(current.tracker.id(for: fingerprint(current)) { "c2" } == "c2")
    }

    // 규칙: 여러 건을 뒤에 친 것부터 되돌리면 글과 첨부가 친 순서로 이어진다.
    @Test func restoringSeveralFromLastKeepsTypedOrder() {
        var current = draft("쓰던 글", chips: ["d"])
        for failed in [draft("하나", chips: ["a"], id: "c1"), draft("둘", id: "c2"), draft("셋", chips: ["c"], id: "c3")].reversed() {
            current.restore(failed)
        }
        #expect(current.text == "하나\n둘\n셋\n쓰던 글")
        #expect(current.attachments.map(\.id) == ["a", "c", "d"])
    }

    // 규칙: 서버에 저장된 것으로 드러난 글만 빼고 뒤의 글과 첨부는 둔다. 되돌린 글을 고쳤으면 그대로 둔다.
    @Test func removingStoredTextKeepsWhatFollows() {
        let stored = draft("보낸 글", chips: ["a"], id: "c1")
        for (written, isRemoved, expected) in [
            ("보낸 글", true, ""), ("보낸 글\n둘째\n셋째", true, "둘째\n셋째"), ("보낸 글을 고침", false, "보낸 글을 고침"),
            ("앞에 씀\n보낸 글", false, "앞에 씀\n보낸 글"),
        ] {
            var current = draft(written, chips: ["a", "b"], id: "c1")
            #expect(current.removeStored(stored) == isRemoved)
            #expect(current.text == expected)
            #expect(current.attachments.map(\.id) == (isRemoved ? ["b"] : ["a", "b"]))
            #expect((current.tracker.clientMessageID == nil) == isRemoved)
        }
        // 지난 메시지를 보는 중이면 보던 글은 두고 쓰던 글에서 뺀다.
        var browsing = draft("보낸 글\n둘째")
        _ = browsing.historyOlder(["예전 글"])
        #expect(browsing.removeStored(stored) && browsing.text == "예전 글")
        _ = browsing.historyNewer(["예전 글"])
        #expect(browsing.text == "둘째")
    }

    // 규칙: 한글을 조합하는 중에 앞줄이 바뀌면 치던 글(아직 알리지 않은 글자 포함)을 뒤에 잇는다. 그 밖의 변경에는 끼어들지 않는다.
    @Test func composingTextIsKeptWhenEarlierLinesChange() {
        for (shown, reported, text, expected) in [
            ("가", "", "보낸 글", "보낸 글\n가"), ("가", " ", "보낸 글", "보낸 글\n가"),
            ("안녕하세요", "안녕하세", "보낸 글\n안녕하세", "보낸 글\n안녕하세요"), ("가", "가", "보낸 글\n가", "보낸 글\n가"),
            ("보낸 글\n둘째요", "보낸 글\n둘째", "둘째", "둘째요"),
            ("보낸 글\n가", "보낸 글\n", "", "가"), ("안녕하세요", "안녕하세", "", "요"), ("다른 글", "안녕하세", "", nil),
            ("안녕하세요", "안녕하세", "안녕하세", nil), ("가나", "가", "다른 글", nil),
        ] as [(String, String, String, String?)] {
            #expect(ComposerTextView.keepingTyped(shown, reported: reported, in: text) == expected, "\(shown) / \(reported) / \(text)")
        }
    }

    // 규칙: 첨부는 되돌린 것이 앞이고 같은 id는 한 번만. 지금의 전달 상태는 옛 초안의 것으로 바꾸지 않는다.
    @Test func restoreMergesAttachmentsAndKeepsDeliveries() {
        func delivery(_ id: String) -> Delivery {
            Delivery(id: id, messageID: "m", recipientProfile: "mira", topicSessionID: "s", state: .running)
        }
        var current = draft("", chips: ["b", "c"])
        current.deliveries = [delivery("지금")]
        current.deliveryMode = .queue
        var snapshot = draft("글", chips: ["a", "b"])
        snapshot.deliveries = [delivery("옛")]
        snapshot.deliveryMode = .steer
        current.restore(snapshot)
        #expect(current.attachments.map(\.id) == ["a", "b", "c"])
        #expect(current.deliveries.map(\.id) == ["지금"] && current.deliveryMode == .queue)
    }

    // 규칙: 지난 메시지를 보는 중에 되돌리면 보기를 끝내고 쓰던 글 앞에 잇는다. 보내기 전의 보기 상태는 되살리지 않는다.
    @Test func restoreWhileBrowsingHistoryKeepsWrittenText() {
        let history = ["하나", "둘"]
        var current = draft("쓰던 글")
        #expect(current.historyOlder(history) && current.text == "둘")
        current.restore(draft("보낸 글"))
        #expect(current.text == "보낸 글\n쓰던 글" && !current.isBrowsingHistory)
        var movedDown = current
        #expect(!movedDown.historyNewer(history) && movedDown == current)

        var browsed = TopicDraft()
        #expect(browsed.historyOlder(history) && browsed.isBrowsingHistory)
        var empty = TopicDraft()
        empty.restore(browsed)
        #expect(empty.text == "둘" && !empty.isBrowsingHistory)
    }

    // 규칙: 시간 초과로 되돌린 뒤 서버의 새 글 이벤트가 오면, 고치지 않은 초안은 `didSend`로 비울 수 있다(AC-08).
    @Test func restoredDraftClearsWhenServerTurnsOutToHaveIt() {
        let snapshot = draft("안녕", chips: ["a"], id: "c1")
        var current = TopicDraft()
        current.restore(snapshot)
        #expect(current.tracker.clientMessageID == "c1")
        current.didSend(current)
        #expect(current == TopicDraft())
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

    // 활동 설명에는 도구의 고정 문구와 상태만 쓴다. 사용 요약은 생각을 세지 않고 0인 쪽은 뺀다.
    @Test func activityTexts() {
        func act(_ kind: ActivityKind, _ name: String, _ context: String? = nil, state: ActivityState = .done, end: String? = "2026-01-01T00:00:12Z") -> Activity {
            Activity(id: name, kind: kind, name: name, label: kind == .thinking ? "생각 중" : name, context: context, state: state,
                     startedAt: "2026-01-01T00:00:00Z", endedAt: end)
        }
        #expect(ActivityText.line(for: act(.tool, "web_search", "비교")) == "웹 검색")
        #expect(ActivityText.line(for: act(.tool, "web_search", "비교", state: .running), detail: false) == "웹 검색 중")
        #expect(ActivityText.line(for: act(.skill, "skill_view")) == "스킬 읽기")
        #expect(ActivityText.line(for: act(.skill, "skill_view", "notes", state: .running)) == "스킬 읽기 중")
        #expect(ActivityText.line(for: act(.skill, "skills_list")) == "스킬 목록 확인")
        #expect(ActivityText.line(for: act(.thinking, "thinking", state: .running)) == "생각 중")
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
