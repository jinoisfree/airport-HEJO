// 설정 저장소·진단 지우기·창 묶음의 보조 시험. 임시 UserDefaults 도메인과 모의만 쓴다.
import Foundation
import HejoCore
import Testing
@testable import HejoApp

@MainActor
@Suite struct SettingsSupportTests {
    // 규칙: 모든 키는 `hejo.settings.` 접두어이고 비밀을 뜻하는 이름이 없다. 값을 바꾸면 새 저장소 인스턴스에서도 같은 값이 읽힌다.
    @Test func storeKeysAreScopedAndPersist() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        #expect(SettingsKeys.all.allSatisfy { $0.hasPrefix("hejo.settings.") })
        #expect(Set(SettingsKeys.all).count == SettingsKeys.all.count)
        for key in SettingsKeys.all {
            for secret in ["token", "password", "secret", "cookie", "credential"] { #expect(!key.lowercased().contains(secret), "\(key)") }
        }
        let store = SettingsStore(defaults: defaults, center: NotificationCenter())
        #expect(store.theme == .system && store.showMenuBarIcon && !store.launchAtLogin && !store.hotKeyEnabled)
        #expect(store.sendKey == .enter && store.defaultSendMode == .queue && store.toolDisplay == .detailed && store.showMessageButtons)
        #expect(NotificationKind.allCases.allSatisfy(store.notifies) && store.notificationSound && store.notificationDisplay == .system)
        store.theme = .dark; store.sendKey = .commandEnter; store.setNotifies(false, for: .question)
        store.hotKeyCombo = HotKeyCombo(keyCode: 49, modifiers: [.control, .command])
        let again = SettingsStore(defaults: defaults, center: NotificationCenter())
        #expect(again.theme == .dark && again.sendKey == .commandEnter && !again.notifies(.question))
        #expect(again.hotKeyCombo == HotKeyCombo(keyCode: 49, modifiers: [.control, .command]))
        // 이상한 저장값은 기본값으로.
        defaults.set("nonsense", forKey: SettingsKeys.theme)
        defaults.set(-4, forKey: SettingsKeys.hotKeyCode)
        #expect(again.theme == .system && again.hotKeyCombo == .default)
        // 저장 키 이름은 모든 도메인 값에 문자열·불리언·정수뿐이다(이 저장소에는 서버 주소 목록 외 자유 글이 없다).
        #expect(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("hejo.settings.") }.allSatisfy(SettingsKeys.all.contains))
    }

    @Test func invalidHotKeyIntegersFallBackToDefault() {
        let (defaults, cleanup) = makeDefaults()
        defer { cleanup() }
        let store = SettingsStore(defaults: defaults, center: NotificationCenter())
        let valid = HotKeyCombo(keyCode: 49, modifiers: [.command])
        for key in [SettingsKeys.hotKeyCode, SettingsKeys.hotKeyModifiers] {
            for invalid in [-1, Int(UInt32.max) + 1, Int.max] {
                store.hotKeyCombo = valid
                defaults.set(invalid, forKey: key)
                #expect(store.hotKeyCombo == .default)
            }
        }
    }

    // 규칙: 값이 바뀌면 `hejoSettingsDidChange`가 바뀐 키와 함께 온다(터미널·펫이 다시 그린다).
    @Test func changesPostNotification() throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let center = NotificationCenter()
        let store = SettingsStore(defaults: defaults, center: center)
        var keys: [String] = []
        let token = center.addObserver(forName: .hejoSettingsDidChange, object: nil, queue: nil) { keys.append($0.userInfo?["key"] as? String ?? "") }
        defer { center.removeObserver(token) }
        store.toolDisplay = .off
        store.showMessageButtons = false
        #expect(keys == [ChatPreferences.Keys.toolDisplay, ChatPreferences.Keys.messageButtons])
    }

    // 규칙: 진단 글 지우기는 주소·IP·이메일·키체인 계정·경로·`이름=값` 비밀·긴 토큰을 모두 지운다.
    @Test func diagnosticsScrubRemovesIdentifiers() throws {
        let hostile = [
            "접속 https://example.com:8443/x?a=1 실패", "예 host.example.com:9119", "\(fakeLanIP):9119", "fe80::1", "user@example.com",
            "hermes-connection@host.example.com", "\(fakeOtherHome)/Library/Logs/HEJO/log.txt", "~/Documents/private",
            "password=hunter2", "Cookie: session=abcdef", "ABCDEFGHIJKLMNOPQRSTUVWXYZ012345",
        ]
        for text in hostile {
            let cleaned = DiagnosticsReport.scrub(text)
            for piece in ["example.com", fakeLanIP, "fe80", "@", fakeUsersRoot, "~/", "hunter2", "abcdef", "ABCDEFGHIJKLMNOPQRSTUVWXYZ012345", "Library"] {
                #expect(!cleaned.contains(piece), "'\(text)' → '\(cleaned)'에 '\(piece)'")
            }
        }
        // 자유 글 필드는 허용 문자 밖이 하나라도 있으면 통째로 지운다. 일반 버전 글은 그대로 둔다.
        #expect(DiagnosticsReport.safe("1.2.3 (build 45)") == "1.2.3 (build 45)")
        #expect(DiagnosticsReport.safe("a/b") == DiagnosticsReport.redacted)
        #expect(DiagnosticsReport.safe("x@y") == DiagnosticsReport.redacted)
        #expect(DiagnosticsReport.safe(nil) == "알 수 없음")
        // 버전·날짜 같은 평범한 글은 상하지 않는다.
        #expect(DiagnosticsReport.scrub("Hermes 버전: 0.12.0 (2026.12.11)") == "Hermes 버전: 0.12.0 (2026.12.11)")
    }

    // 규칙: 창 묶음이 모든 모델을 연결해 만들어지고, 창을 열 때 읽는 새로 고침이 서버·권한을 실제로 조회한다.
    @Test func contextWiresModelsAndRefreshesOnOpen() async throws {
        let (defaults, cleanup) = makeDefaults(); defer { cleanup() }
        let rig = SettingsRig(defaults: defaults)
        let pet = PetSettings(defaults: defaults)
        var toggled = 0
        let environment = SettingsEnvironment(
            store: rig.store, services: rig.services, api: rig.api, switching: rig.switching,
            credentialStoreFor: { [credentials = rig.credentials] in credentials.storeFor($0) },
            petSettings: pet, toggleTerminal: { toggled += 1 }, homeDirectory: { fakeHome },
            appInfo: AppInfo(appVersion: "0.0.1", osVersion: "Version 1.0", logFolder: URL(fileURLWithPath: "/tmp/hejo-test-logs")))
        let context = SettingsContext(environment)
        context.general.applyAtLaunch()
        #expect(rig.statusItem.isVisible)
        await context.refreshAll()
        #expect(rig.api.requests(containing: "GET /api/status").count == 1)
        #expect(context.connection.status?.contractVersion == "1.4")
        context.general.setHotKeyEnabled(true)
        rig.hotKey.press()
        #expect(toggled == 1)
        // 알림 연결: 이벤트가 오면 설정대로 게시.
        let route = await context.notificationDispatcher.handle(.questionRequested(QuestionRequestedData(pending: QuestionPending(
            id: "q9", projectID: "p", topicID: "t", flightCode: "HJ-1", profile: "writer", deliveryID: "d",
            questions: [PendingQuestion(qid: "a", question: "?")], createdAt: "2026-01-01T00:00:00Z"))))
        #expect(route == .system(sound: true) && rig.notifications.posted.count == 1)
        // 프로젝트 탭은 이 Mac일 때 홈을 안다.
        await context.projects.load()
        #expect(await context.projects.saveWorkspaceRoot("\(fakeHome)/HEJO"))
        #expect(SettingsTab.allCases.map(\.title) == ["일반", "연결", "알림", "채팅", "펫", "직원", "관제실", "안전", "금고", "프로젝트", "정보", "관제 기록부"])
    }
}
