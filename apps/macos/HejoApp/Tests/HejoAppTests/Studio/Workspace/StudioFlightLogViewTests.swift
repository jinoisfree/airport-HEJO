import AppKit
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@MainActor @Suite(.serialized, .oneWindow)
struct StudioFlightLogViewTests {
    typealias F = StudioFixture

    @Test(arguments: ["active", "answer", "done", "long", "failure", "light",
                      "check", "all", "resume", "hold", "delayed",
                      "reopened", "cancelled", "paused", "failed", "checking", "manual"])
    func render(_ scene: String) async throws {
        let done = scene == "done" || scene == "check", answer = scene == "answer", dark = scene != "light"
        let pushed = scene == "all"
        let base = F.leadJob("log", title: "목록 검색 개선", completed: pushed, attention: answer ? "question" : nil,
                             topicID: "topic")
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        fields["finished"] = done
        let reopened = scene == "reopened"
        let stopped = ["cancelled", "failed", "paused"].contains(scene)
        fields["pushed"] = pushed || reopened
        if pushed || scene == "manual" {
            fields["state"] = "completed"
            fields["completed"] = true
        }
        if stopped || scene == "checking" || reopened || scene == "manual" {
            fields["session"] = "example"
            if stopped { fields["state"] = scene }
            if reopened {
                fields["busy"] = true
                fields["state"] = "running"
                var flow = F.flowObject(status: "completed", detail: "지난 작업 완료")
                flow["mode"] = "federated"
                flow["progress"] = "pushed"
                fields["flow"] = flow
            }
        }
        if ["active", "light", "answer", "resume", "done", "all"].contains(scene) {
            let ended = scene == "resume" || scene == "done" || pushed
            var flow = F.flowObject(status: ended ? "completed" : "active", detail: ended ? "지난 작업 완료" : "")
            flow["mode"] = "federated"
            flow["method"] = "cross"
            flow["plan_review"] = ["stage": "done", "round": 1, "max_rounds": 3,
                                   "verdict": "APPROVED", "outcome": "passed"] as [String: Any]
            flow["phase"] = pushed ? "review" : "execute"
            flow["progress"] = pushed ? "pushed" : ended ? "no_push" : "active"
            fields["flow"] = flow
            fields["session"] = "example"
            if scene == "resume" {
                fields["busy"] = true
                fields["state"] = "running"
            }
        }
        if answer {
            var question = F.question()
            question["questions"] = [["question": "검색 범위를 어디까지 넓힐까요?", "multi_select": false,
                                       "options": [["label": "이름만"], ["label": "이름과 설명"]]]]
            fields["questions"] = [question]
        }
        let job = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
        let link = DevLink(jobID: job.jobID, topicID: "topic", flight: "HJ042", title: job.title, lead: "dev",
                           attention: answer ? .question : scene == "checking" ? .review : nil, hold: scene == "hold" ? "base_busy" : nil,
                           stage: pushed || reopened ? .landed : done || scene == "resume" ? .done : .build,
                           status: scene == "hold" || scene == "delayed" ? .delayed :
                               done || pushed || reopened ? .departed : answer || scene == "checking" ? .paging : .boarding)
        var items: [StudioDevTimelineItem] = []
        func add(_ kind: String, _ actor: String, _ text: String) {
            let date = Date(timeIntervalSince1970: 1767200400 + Double(items.count * 60))
            items.append(.init(seq: items.count + 1, kind: kind, actor: actor, summary: text,
                               text: text, at: date.ISO8601Format()))
        }
        add("lead_message", "user", "[헤드가 대신 쓴 지시]\n목록에서 이름을 검색할 수 있게 해주세요.")
        add("lead_message", "lead", "검색 칸을 목록 위에 둘게요.")
        add("lead_message", "user", "띄어쓰기가 달라도 찾을 수 있으면 좋겠어요.")
        if scene == "done" || pushed || reopened || stopped || scene == "checking" {
            let report = StudioDevCard(kind: "report", id: "result", data: [
                "status": .string("result"), "summary": .string("이름 검색을 구현했어요.")
            ])
            items.append(.init(seq: 4, kind: "card", actor: "assistant", summary: "구현 결과",
                               card: report, at: Date(timeIntervalSince1970: 1767200580).ISO8601Format()))
        } else if scene != "check" {
            add("relay", "system", "개발팀장이 요청을 보냈어요.")
        }
        if scene == "long" {
            for i in 5...499 {
                if i.isMultiple(of: 5) { add("lead_message", "lead", "검색 예시 \(i)까지 확인했어요.") }
                else { add("relay", "system", "검색 예시 \(i) 확인") }
            }
        }
        if reopened { add("relay", "system", "이전 변경이 원격에 반영됐어요.") }
        add("lead_message", "lead", scene == "check" ? "기존 검색 기능으로 가능해요. 변경 없이 확인을 마쳤어요." :
            reopened ? "추가로 요청하신 검색 필터를 살펴보고 있어요." :
            stopped || scene == "checking" ? "목록에서 이름을 검색하는 기능을 추가했어요." :
            pushed ? "검토를 마치고 원격 저장소에 반영했어요." : done ? "검색을 추가하고 예시를 확인했어요." :
            answer ? "검색 범위를 어디까지 넓힐까요?" : "띄어쓰기를 뺀 이름도 비교하고 있어요.")
        if scene == "active" {
            add("lead_message", "lead", String(repeating: "공백과 줄바꿈이 섞인 경우도 확인할게요. ", count: 10))
        }
        let fake = FakeStudioSessionClient()
        await fake.setJobs([job])
        await fake.scriptStatus(job.jobID, .success(F.richStatus(job, items)))
        if answer {
            fields["revision"] = 1
            fields["attention"] = NSNull()
            fields["questions"] = []
            let answered = try JSONDecoder().decode(StudioDevJob.self, from: JSONSerialization.data(withJSONObject: fields))
            await fake.scriptStatus(job.jobID, .success(F.richStatus(answered, items)))
        }
        if scene == "failure" {
            await fake.scriptStatus(job.jobID, .failure(HejoError.connectionFailed(.timeout)))
        }
        if scene == "long" {
            add("relay", "system", "추가 알림")
            await fake.scriptStatus(job.jobID, .success(F.richStatus(job, items)))
        }
        let harness = await TerminalHarness.make { _ in }
        let (defaults, cleanup) = makeDefaults()
        let settings = navigationFixture(defaults)
        defer {
            withExtendedLifetime(settings) {}
            harness.cleanup()
            cleanup()
        }
        harness.model.navigation.context = settings
        let session = HeadDevSession(client: fake, server: { "server-1" }, roster: {
            [SettingsAgentSummary(profile: "dev", displayName: "개발팀장")]
        })
        await session.attach(link)
        let workspace = session.workspace
        if scene == "failure" { await workspace.refreshStatus() }
        #expect(workspace.timeline.count == (scene == "long" ? 500 : items.count))
        let palette = TerminalPalette.make(isDark: dark)
        let view = VStack(spacing: 0) {
            DevPassHeader(link: link, side: .dev) {}
            DevRoomBackView(session: session, link: link, model: harness.model)
        }
        .modifier(StudioFlightScope(workspace: workspace, link: link))
        .foregroundStyle(palette.cardInk).background(palette.cardBackground)
        .environment(\.palette, palette).environment(\.hejoReduceMotion, true)
        .environment(\.colorScheme, dark ? .dark : .light)
        #expect(ViewProbe.reportedSize(of: view, proposedWidth: 419, height: 900).width <= 419.5)
        if !NSApplication.shared.isRunning { NSApplication.shared.finishLaunching() }
        let host = NSHostingView(rootView: view)
        let rect = CGRect(x: -20000, y: -20000, width: 419, height: 900)
        let window = NSWindow(contentRect: rect, styleMask: .titled, backing: .buffered, defer: false)
        window.title = UUID().uuidString
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setFrameOrigin(rect.origin)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        let marker = answer ? "답 기다림" : "최근"
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            if StudioViewLabels.nodes(window).contains(where: { $0.label.contains(marker) }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let labels = StudioViewLabels.collect(window)
        #expect(labels.contains { $0.contains(marker) }, "\(labels.suffix(16))")
        if answer { #expect(!labels.contains { $0.contains("최근") }) }
        #expect(labels.contains("비행 일지"))
        let ticket = try #require(labels.first { $0.contains("개발 탑승권") })
        if scene == "resume" || reopened {
            #expect(ticket.contains("BOARDING, 진행 중") && !ticket.contains("완료"))
            #expect(!labels.contains { $0.contains("푸시 불필요") || $0.contains("지난 작업 완료") })
        }
        if reopened {
            #expect(labels.contains("지난 단계 접수"))
            #expect(!labels.contains("지난 실행 결과") && !labels.contains("현재 단계 반영"))
        }
        if stopped {
            #expect(ticket.contains("DELAYED") && !ticket.contains("현재 단계 구현"))
            #expect(labels.contains("지난 실행 결과"))
        }
        if scene == "manual" { #expect(ticket.contains("DEPARTED, 완료") && !ticket.contains("현재 단계 반영")) }
        if scene == "checking" {
            #expect(!labels.contains { $0.contains("내가 할 일은 없어요") })
            #expect(ticket.contains("확인 중"))
            for _ in 0..<2 { await workspace.tick() }
            try await Task.sleep(for: .milliseconds(100))
            #expect(await fake.count("status") == 3)
            #expect(!StudioViewLabels.collect(window).contains { $0.contains("내가 할 일은 없어요") })
        }
        if scene == "hold" || scene == "delayed" {
            #expect(ticket.contains("DELAYED, 구현") && ticket.contains("계획 모름"))
            #expect(labels.contains("계획 모름"))
        }
        if scene == "check" || scene == "done" {
            #expect(ticket.contains("DEPARTED, 완료") && ticket.contains("검토 모름"))
            #expect(!labels.contains { $0.contains("지난 단계 검토") })
            if scene == "check" { #expect(!labels.contains { $0.contains("지난 단계 구현") || $0.contains("지난 단계 계획") }) }
        }
        if scene == "done" || pushed {
            #expect(!labels.contains { $0.contains("검토 대기") })
            #expect(labels.contains("지난 실행 결과"))
            #expect(labels.contains("지난 단계 계획"))
            #expect(labels.contains("지난 단계 구현"))
        }
        if pushed {
            #expect(labels.contains("지난 단계 검토"))
            #expect(labels.contains("지난 단계 푸시"))
            #expect(labels.contains("현재 단계 반영"))
        }
        if scene == "hold" { #expect(labels.contains { $0.contains("다른 개발이 쓰는 중") }) }
        if scene == "delayed" { #expect(labels.contains { $0.contains("멈췄") }) }
        if scene == "failure" {
            #expect(workspace.transientStatusFailure != nil)
            #expect(labels.contains("다시 읽기"))
            // 입력창은 남고 보내기만 막는다(쓰는 중인 글을 지킨다).
            workspace.text = "남은 초안"
            #expect(workspace.sendBlocker == workspace.transientStatusFailure && !workspace.canSend)
            #expect(await waitUntil {
                StudioViewLabels.nodes(window).first { $0.identifier == "composer.send" }?.enabled == false
            })
        }
        if scene == "long" {
            func find(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView, (scroll.documentView?.frame.height ?? 0) > 2000 { return scroll }
                for subview in view.subviews {
                    if let found = find(subview) { return found }
                }
                return nil
            }
            let scroll = try #require(find(host))
            let clip = scroll.contentView
            let document = try #require(scroll.documentView)
            // 첫 화면의 접근성 요소는 실제 문서 높이가 정착하기 전에 나타날 수 있다.
            var previous: CGRect?
            for _ in 0..<50 {
                try await Task.sleep(for: .milliseconds(40))
                host.layoutSubtreeIfNeeded()
                if previous == document.frame && document.frame.height - clip.bounds.maxY < 30 { break }
                previous = document.frame
            }
            #expect(document.frame.height - clip.bounds.maxY < 30)
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 1100))
            scroll.reflectScrolledClipView(clip)
            let readingY = clip.bounds.minY
            #expect(document.frame.height - clip.bounds.maxY > 1000)
            await workspace.refreshStatus()
            #expect(workspace.timeline.count == 501)
            for _ in 0..<50 {
                host.layoutSubtreeIfNeeded()
                if document.frame.height - clip.bounds.maxY > 800,
                   StudioViewLabels.nodes(window).contains(where: { $0.identifier == "studio.flight.latest" }) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(document.frame.height - clip.bounds.maxY > 800)
            #expect(abs(clip.bounds.minY - readingY) < 2)
            #expect(StudioViewLabels.nodes(window).contains { $0.identifier == "studio.flight.latest" })
        }
        if let folder = ProcessInfo.processInfo.environment["HEJO_FLIGHT_SHOTS"] {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(scene + ".png"))
        }
        if answer {
            await workspace.refreshStatus()
            #expect(workspace.leadJob?.questions.isEmpty == true)
            for _ in 0..<50 {
                host.layoutSubtreeIfNeeded()
                if StudioViewLabels.collect(window).contains(where: { $0.contains("최근") }) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            let updated = StudioViewLabels.collect(window)
            #expect(updated.contains { $0.contains("최근") })
            #expect(!updated.contains { $0.contains("답 기다림") || $0.contains("질문에 답해주세요") })
            #expect(!updated.contains { $0.contains("내가 할 일은 없어요") })
            #expect(updated.contains { $0.contains("할 일을 새로 확인하는 중이에요") })
            #expect(updated.contains { $0.contains("개발 탑승권") && $0.contains("확인 중") })
            #expect(await fake.count("status") == 2)
        }
    }
}
