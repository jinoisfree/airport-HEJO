import AppKit
import HejoCore
import SwiftUI
import Testing

@testable import HejoApp

@MainActor @Suite(.serialized, .oneWindow)
struct PrefixReviewTests {
    @Test func visibleControlsAndLightSendColors() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.switchComposer(toNew: true)
        m.chooseStartSetting(.permission(.bypass), profile: "atlas")
        m.setTopicStartText("질문")
        for width: CGFloat in [390, 448, 460] {
            let card = width == 460
            if card { await m.perform(.showOverlay(.newTopic)) }
            let view = TopicStartCardView(model: m, inline: !card)
                .environment(\.palette, TerminalPalette.make(isDark: false))
                .environment(\.isLightTerminal, width == 390)
                .frame(width: width, height: 320)
            let window = RowInteraction.show(view, size: CGSize(width: width, height: 320))
            defer { RowInteraction.close(window) }
            try #require(await waitUntil { !RowInteraction.find(window, identifier: "topicstart.send").isEmpty })
            let permissions = RowInteraction.find(window, identifier: "composer.permission")
            #expect(permissions.contains { ($0.label ?? $0.title) == "Bypass" && $0.frame.width > 60 })
            if !card {
                let recipient = try #require(RowInteraction.find(window, identifier: "topicstart.recipient.menu").first)
                #expect(recipient.frame.width > 55)
            }
        }
        for side in [ComposerSide.chat, .newTopic] {
            let button = ComposerSendButton(side: side, enabled: true, size: 32) {}
            let host = ViewProbe.host(button, width: 32, dark: false)
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let pixel = try #require(image.colorAt(x: image.pixelsWide / 5, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            let expected = side == .chat ? [137, 80, 0] : [34, 38, 48]
            for (value, component) in zip(expected, [pixel.redComponent, pixel.greenComponent, pixel.blueComponent]) {
                #expect(abs(CGFloat(value) - component * 255) < 6)
            }
        }
    }

    @Test func compactChatDoesNotHideBypass() async throws {
        let h = await TerminalHarness.make {
            $0.plugin("GET", "/topics/topic_a/agents/atlas/settings", .ok(Fixture.settings(permission: "Bypass")))
        }
        defer { h.model.shutdown(); h.cleanup() }
        await h.loadComposer()
        let topic = try #require(h.model.selectedTopic)
        let view = ComposerView(model: h.model, topic: topic).environment(\.isLightTerminal, true)
        let nodes = try await composerNodes(view, width: 340)
        #expect(nodes.contains { $0.identifier == "composer.permission" && $0.label == "Bypass" })
    }

    @Test func secondRecipientPermissionStaysVisible() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        model.switchComposer(toNew: true)
        model.setTopicStartText("@nova 질문")
        model.chooseStartSetting(.permission(.bypass), profile: "nova")
        model.setTopicStartText("@mira @nova 질문")
        let view = TopicStartCardView(model: model, inline: true)
        let window = RowInteraction.show(view, size: CGSize(width: 390, height: 300))
        defer { RowInteraction.close(window) }
        #expect(await waitUntil { !RowInteraction.find(window, identifier: "topicstart.additional.settings").isEmpty })
    }

    @Test func settingsOnlySurviveOverlayAndCanReset() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let m = h.model
        m.switchComposer(toNew: true)
        m.chooseStartSetting(.permission(.bypass), profile: "atlas")
        m.chooseStartSetting(.reasoning(.max), profile: "atlas")
        m.switchComposer(toNew: false)
        await m.perform(.showOverlay(.newTopic))
        await m.perform(.dismissOverlay)
        m.switchComposer(toNew: true)
        let session = ComposerPickerSession(model: m, starting: true)
        #expect(session.permissionChip.title == "Bypass")
        #expect(session.reasoningChip.title == "Max")
        for kind in [ComposerPickerKind.permission, .reasoning] {
            session.open(kind)
            let row = try #require(session.rows.first { $0.option?.title == "직원 기본값으로" })
            session.activate(row)
        }
        #expect(session.permissionChip.title == "Ask (기본)")
        #expect(m.topicStart?.settings.isEmpty == true)
    }

    @Test func rejectedBeforeWritingKeepsEverything() async throws {
        for (status, code) in [(502, "hermes_error"), (503, "hermes_unavailable")] {
            let h = await TerminalHarness.make {
                $0.plugin("POST", StartFixture.path, .error(status, code: code, message: "모델 목록을 확인할 수 없어요"))
            }
            defer { h.model.shutdown(); h.cleanup() }
            let m = h.model
            m.switchComposer(toNew: true)
            m.chooseStartSetting(.model(.init(provider: "example", id: "alpha")), profile: "atlas")
            m.setTopicStartText("질문")
            m.attachToTopicStart([PendingFile(name: "example.txt", mime: "text/plain", data: Data([65]))])
            let before = try #require(m.topicStart)
            _ = await m.perform(.sendTopicStart)
            let after = try #require(m.topicStart)
            #expect(after.isEditable && after.notice != nil && after.notice != TopicStartText.unknownResult)
            #expect(after.text == before.text && after.attachments == before.attachments && after.settings == before.settings)
        }
    }
    @Test func unknownThenPreflightErrorKeepsOriginalRequest() async throws {
        for (status, code) in [(502, "hermes_error"), (503, "hermes_unavailable")] {
            let replies = SequenceResponder([
                .failure(.networkConnectionLost), .error(status, code: code, message: "목록 확인 실패"),
                .created(StartFixture.result())
            ])
            let h = await TerminalHarness.make {
                $0.plugin("POST", StartFixture.path) { replies.next($0) }
                StartFixture.install($0)
            }
            let m = h.model
            defer { m.shutdown(); h.cleanup() }
            m.switchComposer(toNew: true)
            m.chooseStartSetting(.model(.init(provider: "example", id: "alpha")), profile: "atlas")
            m.setTopicStartText("메일 확인해 줘")
            m.attachToTopicStart([PendingFile(name: "example.txt", mime: "text/plain", data: Data([65]))])
            _ = await m.perform(.sendTopicStart)
            let first = try #require(m.topicStart)
            try #require(first.phase == .unknownResult)
            _ = await m.perform(.retryTopicStart)
            let second = try #require(m.topicStart)
            #expect(second.phase == .unknownResult && second.isLocked && second.buttons == [.cancel, .retry])
            #expect(second.sentRequest == first.sentRequest && second.firstSentAt == first.firstSentAt)
            #expect(second.clientMessageID == first.clientMessageID)
            #expect(!m.canSendTopicStart)
            _ = await m.perform(.retryTopicStart)
            let posts = h.server.sent("POST", StartFixture.path)
            #expect(posts.count == 3 && posts.allSatisfy { $0.bodyText == posts[0].bodyText })
            #expect(posts.first?.json["client_message_id"] == .string(first.clientMessageID))
            #expect(m.topicStart == nil)
        }
    }

    @Test func artifactUnknownThenPreflightErrorReusesID() async throws {
        let replies = SequenceResponder([
            .failure(.timedOut), .error(503, code: "hermes_unavailable", message: "목록 확인 실패"),
            .created(StartFixture.result())
        ])
        let h = await TerminalHarness.make { server in
            server.plugin("POST", StartFixture.path) { replies.next($0) }
        }
        defer { h.model.shutdown(); h.cleanup() }
        for _ in 0..<3 {
            _ = await h.model.startArtifactTopic(projectID: "proj_a", profile: "atlas", text: "메일 확인해 줘")
        }
        let posts = h.server.sent("POST", StartFixture.path)
        #expect(posts.count == 3 && posts.allSatisfy { $0.bodyText == posts[0].bodyText })
    }

    @Test func renderActualWindows() async throws {
        guard let png = ProcessInfo.processInfo.environment["HEJO_PREFIX_PNG"] else { return }
        let folder = URL(fileURLWithPath: png).deletingLastPathComponent()
        for compact in [false, true] {
            let profile = compact ? "default" : "atlas"
            let name = "관측 일정과 자료 정리를 맡은 직원"
            let h = await TerminalHarness.make { server in
                ControlRoomScene.install(server)
                let head = ControlRoomScene.project.replacingOccurrences(of: "Hermes", with: name)
                server.plugin("GET", "/projects/\(ControlRoomScene.projectID)", .ok(head))
                let project = Fixture.project("proj_a", "관측 계획", members: [Fixture.member("atlas", name)])
                server.plugin("GET", "/projects", .ok(Fixture.page([project])))
                server.plugin("GET", "/projects/proj_a", .ok(project))
                let config = #"{"profile":"\#(profile)","model":{"provider":"example","id":"example-observatory-research-long-context-model"},"reasoning":"high","approvals":{"mode":"manual","timeout":60},"toolsets":[],"skills":[],"format_guide":true,"format_guide_set":false}"#
                server.plugin("GET", "/agents/\(profile)/config", .ok(config))
            }
            let model = h.model
            defer { model.shutdown(); h.cleanup() }
            if compact {
                model.installPresentation(settings: PetSettings(defaults: h.settings))
                model.presentation.onSwitch = { _ in true }
                try #require(await waitUntil { model.headProject != nil })
                try #require(await model.enterHead())
                try #require(await waitUntil { model.selectedTopic?.id == ControlRoomScene.topicID })
                try #require(model.switchTerminalMode())
                try #require(await waitUntil { model.lightReady && model.selectedTopic?.id == ControlRoomScene.topicID })
            }
            model.switchComposer(toNew: true)
            model.setTopicStartText("다음 달 관측 일정을 정리해 줘.")
            model.chooseStartSetting(.permission(.bypass), profile: profile)
            try #require(model.topicStartRecipient.title == name)
            for dark in [false, true] {
                let size = CGSize(width: compact ? 390 : 1280, height: 768)
                let view = TerminalRootView(model: model).environment(\.colorScheme, dark ? .dark : .light)
                let window = RowInteraction.show(view, size: size)
                defer { RowInteraction.close(window) }
                let root = try #require(window.contentView)
                try #require(await waitUntil {
                    RowInteraction.find(window, identifier: "composer.model").contains {
                        ($0.label ?? $0.title ?? "").contains("long-context-model (기본)")
                    }
                })
                root.layoutSubtreeIfNeeded()
                let bitmap = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
                root.cacheDisplay(in: root.bounds, to: bitmap)
                let data = try #require(bitmap.representation(using: .png, properties: [:]))
                let file = "window-\(Int(size.width))-\(dark ? "dark" : "light").png"
                try data.write(to: folder.appendingPathComponent(file))
                #expect(RowInteraction.find(window, identifier: "composer.permission").contains {
                    ($0.label ?? $0.title) == "Bypass" && $0.frame.width > 60
                })
            }
        }
    }

    private func snapshot(_ window: NSWindow, name: String? = nil) throws -> NSBitmapImageRep {
        let root = try #require(window.contentView)
        root.layoutSubtreeIfNeeded()
        let image = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: image)
        if let name, let path = ProcessInfo.processInfo.environment["HEJO_PERMISSION_PNG"] {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
            let png = try #require(image.representation(using: .png, properties: [:]))
            try png.write(to: folder.appendingPathComponent(name + ".png"))
        }
        return image
    }

    // 가장자리의 안티앨리어싱을 제외하고 글자 안쪽의 빨간 픽셀을 확인한다.
    private func hasReadableRedText(_ image: NSBitmapImageRep, dark: Bool, card: Bool = false) -> Bool {
        func linear(_ sample: Int) -> Double {
            let x = Double(sample) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        func luminance(_ rgb: [Int]) -> Double {
            0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2])
        }
        guard image.bitsPerSample == 8, image.samplesPerPixel >= 3 else { return false }
        var ink = Array(repeating: 0, count: image.samplesPerPixel)
        var background = ink
        var count = 0
        // 같은 높이의 왼쪽 안쪽 여백에서 바탕을 읽어 실제 그려진 sRGB 색끼리 비교한다.
        let inset = Int((card ? 8.0 : 21.0) * Double(image.pixelsWide) / image.size.width)
        for y in 0..<image.pixelsHigh {
            image.getPixel(&background, atX: inset, y: y)
            let base = luminance(background) + 0.05
            for x in 0..<image.pixelsWide {
                image.getPixel(&ink, atX: x, y: y)
                guard ink[0] - max(ink[1], ink[2]) > 84, (ink[2] > 81) == dark else { continue }
                let text = luminance(ink) + 0.05
                guard max(text, base) / min(text, base) >= 4.5 else { continue }
                count += 1
                if count >= 12 { return true }
            }
        }
        return false
    }

    @Test(arguments: [false, true], ["model-example-1", "example-observatory-research-long-context-model"])
    func permissionRowGeometry(applied: Bool, modelName: String) async throws {
        var baseline: [CGFloat: (height: CGFloat, send: CGPoint)] = [:]
        for mode in [PermissionMode.ask, .plan, .acceptEdits, .bypass] {
            let h = await TerminalHarness.make {
                $0.plugin("GET", "/topics/topic_a/agents/atlas/settings",
                          .ok(Fixture.settings(model: modelName, permission: mode.rawValue, permissionApplied: applied)))
            }
            defer { h.model.shutdown(); h.cleanup() }
            await h.loadComposer()
            let topic = try #require(h.model.selectedTopic)
            h.model.setDraftText("글")
            for width: CGFloat in [390, 420, 446, 600] {
                for dark in [true, false] {
                    let view = ChatComposer(model: h.model, topic: topic)
                        .environment(\.isLightTerminal, width == 390)
                        .environment(\.palette, TerminalPalette.make(isDark: dark))
                        .environment(\.colorScheme, dark ? .dark : .light)
                    let height = ViewProbe.fittingHeight(of: view, width: width, dark: dark)
                    let root = view.frame(width: width, height: 200, alignment: .bottom)
                        .background(dark ? Color(hex: 0x202126) : Color(hex: 0xF1F2F4))
                    let window = RowInteraction.show(root, size: CGSize(width: width, height: 200))
                    defer { RowInteraction.close(window) }
                    let send = try #require(RowInteraction.find(window, identifier: "composer.send").first)
                    let frame = window.convertFromScreen(send.frame)
                    let point = CGPoint(x: frame.midX, y: frame.midY)
                    let model = try #require(RowInteraction.find(window, identifier: "composer.model").first)
                    // 기호·펼침 표시·여백을 넉넉히 빼도 이름 앞부분과 말줄임표가 들어가야 한다.
                    let hasMenu = !RowInteraction.find(window, identifier: "composer.settings").isEmpty
                    let dense = hasMenu && (mode != .ask || !applied)
                    let textRoom = model.frame.width - (dense ? 22 : 46)
                    let minimum = ((String(modelName.prefix(6)) + "…") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
                    #expect(textRoom >= minimum, "\(width) \(mode)")
                    #expect(abs(model.frame.midY - send.frame.midY) <= 1)
                    #expect(abs(point.x - (width - 40)) <= 1)
                    #expect(height == (width == 390 ? 96 : 114))
                    if mode == .ask {
                        // 한 줄의 단추 높이는 32pt. 아래 여백은 바깥 12pt와 안쪽 8pt다.
                        #expect(abs(point.y - 36) <= 1)
                        baseline[width] = (height, point)
                    }
                    let expected = try #require(baseline[width])
                    #expect(height == expected.height, "\(width) \(mode)")
                    #expect(point == expected.send, "\(width) \(mode)")
                    if mode != .ask || !applied {
                        guard let chip = RowInteraction.find(window, identifier: "composer.permission").first else {
                            Issue.record("허용 표시 누락: \(width) \(mode)")
                            continue
                        }
                        let title = mode.rawValue + (applied ? "" : " (미적용)")
                        #expect(chip.label == title || chip.title == title)
                        if !applied { #expect(chip.help?.contains("미적용") == true) }
                        #expect(abs(chip.frame.midY - send.frame.midY) <= 1)
                        let textWidth = (mode.rawValue as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
                        #expect(chip.frame.width >= textWidth)
                    }
                    if !applied && mode == .acceptEdits && modelName == "model-example-1" && dark && width < 600 {
                        _ = try snapshot(window, name: "accept-edits-unapplied-\(Int(width))\(width == 390 ? "L" : "F")")
                    }
                    if applied && modelName.hasPrefix("example-") && mode == .bypass && (width == 390 || width == 446) {
                        let image = try snapshot(window, name: "chat-\(Int(width))-\(dark ? "dark" : "light")")
                        #expect(hasReadableRedText(image, dark: dark))
                    }
                }
            }
        }
    }

    @Test func bypassSurfaces() async throws {
        let h = await TerminalHarness.make()
        defer { h.model.shutdown(); h.cleanup() }
        let model = h.model
        let topic = try #require(model.selectedTopic)
        model.switchComposer(toNew: true)
        model.setTopicStartText("@nova 관측 일정을 정리해 줘.")
        model.chooseStartSetting(.permission(.bypass), profile: "nova")
        for step in 0...2 {
            if step == 1 { await model.perform(.showOverlay(.newTopic)) }
            if step == 2 { model.setTopicStartText("@mira @nova 관측 일정을 정리해 줘.") }
            for dark in [true, false] {
                let palette = TerminalPalette.make(isDark: dark)
                let root = Group {
                    if step == 0 { ChatComposer(model: model, topic: topic) }
                    else { TopicStartCardView(model: model).padding(16) }
                }
                .frame(width: 390, height: 300, alignment: .bottom)
                .background(palette.cardBackground)
                .environment(\.isLightTerminal, true)
                .environment(\.palette, palette)
                .environment(\.colorScheme, dark ? .dark : .light)
                let window = RowInteraction.show(root, size: CGSize(width: 390, height: 300))
                defer { RowInteraction.close(window) }
                try #require(await waitUntil { !RowInteraction.find(window, identifier: "composer.permission").isEmpty })
                let surface = ["new", "card", "second"][step]
                let image = try snapshot(window, name: "\(surface)-390-\(dark ? "dark" : "light")")
                #expect(hasReadableRedText(image, dark: dark, card: step != 0), "화면 \(step), 어두운 화면 \(dark)")
            }
        }
    }
}
