import Foundation
import Testing
import CryptoKit

@testable import HejoCore

// 보호하는 계약: docs/api-contract.md 4·5·6·11·12절과 docs/api-examples/ (공용 예시).
// 요청 예시마다 클라이언트 메서드를 실제로 호출해 MockURLProtocol이 잡은 요청을 예시와 대조하고,
// 예시 응답을 디코드→재인코드한 JSON을 예시와 대조하며, 오류 예시는 정해진 타입 오류로 던져지는지 확인한다.
// 확인한 예시 수가 폴더의 파일 수와 다르면 실패한다(조용한 건너뜀 금지).

/// 예시 호출의 성공 결과.
enum ExampleValue {
    /// 모델 값: 재인코드한 JSON이 예시 응답과 같아야 한다.
    case model(any Encodable & Sendable)
    /// 호출 안에서 직접 검증했다(HTML·스트림 등 JSON 모델이 아닌 응답).
    case verified
}

/// 정해진 타입 오류.
enum ExpectedFailure {
    case unauthorized
    case forbidden
    case conflict(ConflictReason)
    case cursorExpired(CursorExpiredReason)
    case noRecipient
    case notAMember
    case unsupportedSetting
    case invalidRequest
    case invalidValue
    case invalidCursor
    case invalidWorkspace
    case attachmentTooLarge
    case tooManyAttachments
    case notFound(NotFoundResource)
    case studioUnavailable
    /// 개발실 404(`not_found`): 없는 작업·없는 탭.
    case studioNotFound
    case hermesUnavailable
    /// 502 `hermes_error`(AI가 답하지 못함 등).
    case hermesError
    case databaseUnavailable
    case pluginNotEnabled
    case noAuthProviders
    /// 오류 응답이지만 클라이언트가 던지지 않고 값으로 돌려준다(사진 없음 → `.noPicture`). 값은 호출 안에서 검증한다.
    case answeredAsValue
    /// 닫힌 분류 표에 없는 코드(V7.5 헤드 등): 409는 `.conflict(.other, _)`, 그 밖은 `.http(status:_, _)`로 읽히고 코드가 그대로 남는다.
    case code(Int, String)
    /// 통화 세션 502 중 ChatGPT 한도 초과(429 표시).
    case voiceQuota

    func matches(_ error: HejoError) -> Bool {
        switch (self, error) {
        case (.unauthorized, .unauthorized), (.forbidden, .forbidden), (.noRecipient, .noRecipient),
             (.notAMember, .notAMember), (.unsupportedSetting, .unsupportedSetting),
             (.invalidRequest, .invalidRequest), (.invalidValue, .invalidValue), (.invalidCursor, .invalidCursor),
             (.invalidWorkspace, .invalidWorkspace),
             (.attachmentTooLarge, .attachmentTooLarge), (.tooManyAttachments, .tooManyAttachments),
             (.hermesUnavailable, .hermesUnavailable), (.databaseUnavailable, .databaseUnavailable),
             (.hermesError, .hermesError),
             (.pluginNotEnabled, .pluginNotEnabled), (.noAuthProviders, .noAuthProviders):
            return true
        case (.voiceQuota, let failure): return VoiceSessionGate.block(for: failure) == .quota
        case (.studioUnavailable, .http(status: 503, let detail)): return detail.code == "studio_unavailable"
        case (.studioNotFound, .http(status: 404, let detail)): return detail.code == "not_found"
        case (.conflict(let a), .conflict(let b, _)): return a == b
        case (.cursorExpired(let a), .cursorExpired(let b, _)): return a == b
        case (.notFound(let a), .notFound(let b, _)): return a == b
        case (.code(409, let code), .conflict(.other, let m)): return m.code == code
        case (.code(let status, let code), .http(let s, let m)): return status != 409 && s == status && m.code == code
        default: return false
        }
    }
}

struct ExampleCase: Sendable {
    let call: @Sendable (HermesClient, PluginClient) async throws -> ExampleValue
    let failure: ExpectedFailure?
    /// Hermes 응답은 앱이 쓰는 키만 모델로 두므로 부분집합 비교, 플러그인 응답은 전체 일치.
    let subsetOnly: Bool

    static func plugin(
        _ failure: ExpectedFailure? = nil,
        _ call: @escaping @Sendable (PluginClient) async throws -> ExampleValue
    ) -> ExampleCase {
        ExampleCase(call: { _, plugin in try await call(plugin) }, failure: failure, subsetOnly: false)
    }

    static func hermes(
        _ failure: ExpectedFailure? = nil,
        _ call: @escaping @Sendable (HermesClient) async throws -> ExampleValue
    ) -> ExampleCase {
        ExampleCase(call: { hermes, _ in try await call(hermes) }, failure: failure, subsetOnly: true)
    }

    /// 스킬 장터 요청(`SkillHubClient`). Hermes 응답과, 앱이 일부만 읽는 플러그인 응답은 부분집합으로 비교한다.
    static func hub(
        _ failure: ExpectedFailure? = nil, subsetOnly: Bool = true,
        _ call: @escaping @Sendable (SkillHubClient) async throws -> ExampleValue
    ) -> ExampleCase {
        ExampleCase(
            call: { hermes, plugin in try await call(SkillHubClient(hermes: hermes, plugin: plugin)) },
            failure: failure, subsetOnly: subsetOnly)
    }
}

// MARK: - 스킬 장터 자료형을 예시와 견줄 JSON으로 바꾸기(자료형은 읽기 전용이라 Encodable이 아니다)

private func hubText(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? .null }
private func hubNumber(_ value: Int?) -> JSONValue { value.map { .number(Double($0)) } ?? .null }
private func hubList(_ values: [String]) -> JSONValue { .array(values.map(JSONValue.string)) }

private func hubJSON(_ skill: HubSkill) -> JSONValue {
    var object: [String: JSONValue] = [
        "identifier": .string(skill.identifier), "name": .string(skill.name), "description": .string(skill.description),
        "source": .string(skill.source), "trust_level": .string(skill.trustLevel), "repo": hubText(skill.repo),
        "tags": hubList(skill.tags),
    ]
    if let category = skill.category { object["category"] = .string(category) }
    return .object(object)
}

private func hubJSON(_ preview: HubPreview) -> JSONValue {
    .object([
        "identifier": .string(preview.identifier), "name": .string(preview.name), "description": .string(preview.description),
        "source": .string(preview.source), "trust_level": .string(preview.trustLevel), "repo": hubText(preview.repo),
        "skill_md": .string(preview.skillMD), "files": hubList(preview.files),
    ])
}

private func hubJSON(_ scan: HubScan) -> JSONValue {
    .object([
        "name": .string(scan.name), "identifier": .string(scan.identifier), "trust_level": .string(scan.trustLevel),
        "verdict": .string(scan.verdict), "policy": .string(scan.policy), "policy_reason": .string(scan.policyReason),
        "findings": .array(scan.findings.map {
            .object([
                "severity": .string($0.severity), "category": .string($0.category), "file": .string($0.file),
                "line": hubNumber($0.line), "description": .string($0.description),
            ])
        }),
    ])
}

private func hubJSON(_ status: HubActionStatus) -> JSONValue {
    .object([
        "name": .string(status.name), "running": .bool(status.running), "exit_code": hubNumber(status.exitCode),
        "pid": hubNumber(status.pid), "lines": hubList(status.lines),
    ])
}

private func hubJSON(_ requirements: SkillRequirements) -> JSONValue {
    .object([
        "keys": .array(requirements.keys.map {
            .object([
                "name": .string($0.name), "prompt": .string($0.prompt), "help": hubText($0.help),
                "optional": .bool($0.optional), "blocked": hubText($0.blocked?.rawValue),
            ])
        }),
        "commands": hubList(requirements.commands),
    ])
}

/// `origin`은 자료형에 없다(앱은 플러그인이 준 설명을 모두 AI가 쓴 글로 다룬다). 그래서 이 응답만 부분집합으로 비교한다.
private func hubJSON(_ reply: SkillExplainReply) throws -> JSONValue {
    .object([
        "explanation": try reply.explanation.map { try encodedJSON($0) } ?? .null,
        "reason": hubText(reply.reason?.rawValue),
    ])
}

/// 전체 목록의 줄에는 `tags`·`category`가 없다. 그래서 `HubSkill`의 공통 변환을 쓰지 않고 여섯 필드만 적는다.
private func hubJSON(_ page: SkillCatalogPage) -> JSONValue {
    .object([
        "state": .string(page.state.rawValue), "refreshing": .bool(page.refreshing), "generated_at": hubText(page.generatedAt),
        "items": .array(page.items.map {
            .object([
                "identifier": .string($0.identifier), "name": .string($0.name), "description": .string($0.description),
                "source": .string($0.source), "trust_level": .string($0.trustLevel), "repo": hubText($0.repo),
            ])
        }),
        "total": hubNumber(page.total), "next": hubText(page.next), "match": hubText(page.match?.rawValue),
        "sources": .array(page.sources.map { .object(["id": .string($0.id), "count": hubNumber($0.count)]) }),
    ])
}

private func hubJSON(_ terms: SkillTerms) -> JSONValue {
    .object([
        "groups": .array(terms.groups.map(hubList)), "origin": .string(terms.origin.rawValue), "complete": .bool(terms.complete),
    ])
}

/// `{items: [...]}` 응답을 배열로 돌려주는 메서드의 재인코드용 상자.
private struct CandidateBox: Encodable { let candidates: [ClaudeMemoryCandidate] }
private let sampleSelection = ClaudeMemorySelection(path: "/example/.claude/projects/-Users-example-app/memory", enabled: true)

private struct ItemsBox<T: Encodable & Sendable>: Encodable, Sendable { let items: [T] }

private func raw(_ pairs: [String: JSONValue]) -> Data { jsonObject(pairs) }

/// 타입 있는 인자로는 만들 수 없는 요청(잘못된 mode·깨진 base64 등)을 예시의 요청 본문 그대로 보낸다.
private func exampleBody(_ name: String) throws -> Data {
    let example = try ExampleFiles.load("plugin", name)
    return try JSONEncoder().encode(try #require(example.body))
}

/// 시작 요청의 확정된 거절(`TopicStartFailure.rejected`)을 안의 `HejoError`로 바꿔 던진다(오류 예시 대조용). 결과 모름이면 그대로 던져 실패시킨다.
private func rejectedAsHejoError<T>(_ call: () async throws -> T) async throws -> T {
    do {
        return try await call()
    } catch TopicStartFailure.rejected(let error) {
        throw error
    }
}

/// 압축 파일 예시를 임시 폴더의 파일로 내려받는다. 예시 본문은 비어 있으므로 성공이면 빈 파일이 남고, 오류면 파일이 없다.
private func downloadExampleArchive(_ client: PluginClient, build: String) async throws -> ExampleValue {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hejo-example-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("archive.zip")
    do {
        let written = try await client.downloadAppRelease(build: build, to: file, maxBytes: 209_715_200)
        guard written == 0, FileManager.default.fileExists(atPath: file.path) else {
            throw HejoError.unexpected("예시 압축 파일 내려받기 결과가 다르다")
        }
        return .verified
    } catch {
        guard !FileManager.default.fileExists(atPath: file.path) else { throw HejoError.unexpected("오류인데 파일이 남았다") }
        throw error
    }
}

// MARK: - 예시 → 호출 표

private struct PackageItems: Encodable { let items: [StudioPackage] }
private let samplePackage = StudioPackage(kind: "tool", name: "daily-report", version: "1.0.0",
    description: "일일 보고", features: ["보고"], dependencies: [], service: "reports", scopes: ["read"],
    sha256: String(repeating: "a", count: 64), commit: String(repeating: "b", count: 40))
private let sampleConsent = StudioConsentProof(device: String(repeating: "d", count: 64), nonce: String(repeating: "e", count: 64),
    expires: 1_767_225_660, signature: "MEUCIQDexampleSignature==")
/// studio-defaults-get-ok.json의 값.
private let sampleDefaults = StudioDevDefaults(values: .init(method: "parallel", build: nil,
    plan: .init(model: "model-example", thinking: "high"),
    implement: StudioDevWorker(provider: "claude", model: "model-example", thinking: "medium"),
    review: StudioDevWorker(provider: "codex", model: "model-example-2", thinking: "high")), revision: 0)

private let photoAccess = Data(repeating: 0x41, count: 32)

private func readPhotoExample(_ client: PluginClient, profile: String) async throws -> ExampleValue {
    let sealed = try await client.readAgentPhoto(profile: profile, access: photoAccess)
    return .model(["sealed": sealed.map { JSONValue.string($0.base64EncodedString()) } ?? .null])
}

/// `plugin/` 안의 HTTP 예시. 이벤트와 `events.sse`는 아래 별도 시험이 다룬다.
let pluginCases: [String: ExampleCase] = baseCases.merging(artifactCases) { base, _ in base }

/// 아티팩트(계약 6절 **아티팩트**) 예시 30개.
private let artifactCases: [String: ExampleCase] = [
    "artifacts-list-ok.json": .plugin { .model(try await $0.artifacts()) },
    "artifacts-list-search.json": .plugin { .model(try await $0.artifacts(ArtifactQuery(search: " 권합 ", profiles: ["atlas"]))) },
    // 모르는 정렬은 타입 있는 인자로 만들 수 없다.
    "artifacts-list-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.core.getJSON(ArtifactPage.self, path: "/artifacts", query: [("sort", "size")]))
    },
    "artifacts-get-ok.json": .plugin { .model(try await $0.artifact(id: "art_example_2")) },
    "artifacts-get-file.json": .plugin { .model(try await $0.artifact(id: "art_example_3")) },
    "artifacts-get-not-found.json": .plugin(.code(404, "artifact_not_found")) { .model(try await $0.artifact(id: "art_missing")) },
    "artifacts-patch-ok.json": .plugin { .model(try await $0.updateArtifact(id: "art_example_2", title: "경쟁 분석 요약")) },
    "artifacts-patch-daily.json": .plugin { .model(try await $0.updateArtifact(id: "art_example_1", daily: true)) },
    "artifacts-patch-invalid.json": .plugin(.invalidRequest) { .model(try await $0.updateArtifact(id: "art_example_1")) },
    "artifacts-version-get-ok.json": .plugin { .model(try await $0.artifactContent(id: "art_example_2", version: 1)) },
    "artifacts-version-get-file.json": .plugin { .model(try await $0.artifactContent(id: "art_example_3", version: 1)) },
    "artifacts-version-not-found.json": .plugin(.code(404, "artifact_version_not_found")) {
        .model(try await $0.artifactContent(id: "art_example_1", version: 9))
    },
    "artifacts-version-add-ok.json": .plugin {
        .model(try await $0.addArtifactVersion(id: "art_example_1", baseVersion: 1, edit: .content("사이트,단 수\n가게 A,2단\n가게 B,3단")))
    },
    "artifacts-version-revert-ok.json": .plugin {
        .model(try await $0.addArtifactVersion(id: "art_example_2", baseVersion: 2, edit: .revert(to: 1)))
    },
    "artifacts-version-conflict.json": .plugin(.code(409, "artifact_version_conflict")) {
        .model(try await $0.addArtifactVersion(id: "art_example_2", baseVersion: 1, edit: .content("# 다른 내용")))
    },
    "artifacts-version-busy.json": .plugin(.code(409, "artifact_busy")) {
        .model(try await $0.addArtifactVersion(id: "art_example_1", baseVersion: 1, edit: .content("사이트,단 수\n가게 A,2단\n가게 B,3단")))
    },
    "artifacts-file-ok.json": .plugin {
        let (file, data) = try await $0.artifactFile(id: "art_example_3", version: 1)
        #expect(data == Data("name,value\r\na,1\r\nb,2\r\n".utf8))
        return .model(["name": .string(file.name), "mime": .string(file.mime), "size": .number(Double(file.size)),
                       "data_base64": .string(data.base64EncodedString())] as [String: JSONValue])
    },
    "artifacts-file-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.artifactFile(id: "art_example_1", version: 1)
        return .verified
    },
    "artifacts-batch-ok.json": .plugin {
        .model(["ids": try await $0.batchArtifacts(.pin, ids: ["art_example_1", "art_example_3", "art_missing"])])
    },
    "artifacts-batch-invalid.json": .plugin(.invalidRequest) {
        .model(["ids": try await $0.batchArtifacts(.collect, ids: ["art_example_1"])])
    },
    "artifacts-collection-create-ok.json": .plugin { .model(try await $0.createArtifactCollection(name: "여행")) },
    "artifacts-collection-create-invalid.json": .plugin(.invalidRequest) { .model(try await $0.createArtifactCollection(name: "  ")) },
    "artifacts-collection-patch-ok.json": .plugin {
        .model(try await $0.renameArtifactCollection(id: "acol_example_1", name: "제안서"))
    },
    "artifacts-collection-patch-not-found.json": .plugin(.code(404, "collection_not_found")) {
        .model(try await $0.renameArtifactCollection(id: "acol_missing", name: "제안서"))
    },
    "artifacts-collection-delete-ok.json": .plugin { .model(try await $0.deleteArtifactCollection(id: "acol_example_1")) },
    "artifacts-collection-delete-not-found.json": .plugin(.code(404, "collection_not_found")) {
        .model(try await $0.deleteArtifactCollection(id: "acol_missing"))
    },
    "messages-list-artifacts.json": .plugin {
        let page = try await $0.messages(topicID: "topic_example_5", limit: 3)
        #expect(page.items.map { $0.artifacts?.map(\.slug) } == [nil, ["layout-table"], nil])
        return .model(page)
    },
    "messages-send-artifact-revise.json": .plugin {
        .model(try await $0.sendMessage(
            topicID: "topic_example_5", text: "이 부분을 더 짧게 써줘", to: ["mira"],
            artifactContext: .revise(artifactID: "art_example_2", version: 2, quote: "2단 레이아웃을 권합니다.")))
    },
    "messages-send-artifact-unavailable.json": .plugin(.code(409, "artifact_unavailable")) {
        .model(try await $0.sendMessage(
            topicID: "topic_example_5", text: "다시 써줘", artifactContext: .revise(artifactID: "art_example_2", version: 2, quote: nil)))
    },
    "topics-start-artifact-create.json": .plugin { client in
        .model(try await rejectedAsHejoError {
            try await client.startTopic(
                projectID: "proj_example_3",
                text: "다음 주 블로그 연재에 쓸 글감 다섯 개를 골라서 각각 한 줄 요약과 참고 자료까지 정리해줘", artifactContext: .create)
        })
    },
]

private let baseCases: [String: ExampleCase] = [
    "device-poll.json": .plugin {
        .model(try await $0.pollDevice(channel: String(repeating: "a", count: 64), profiles: ["atlas"], workspace: "auto"))
    },
    "device-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.sendJSON([String: Bool].self, method: "POST", path: "/device", body: ["action": "close"])
        return .verified
    },
    "mac-preview-get.json": .plugin { .model(["enabled": try await $0.macPreviewEnabled()]) },
    "mac-preview-set.json": .plugin { .model(["enabled": try await $0.setMacPreviewEnabled(false)]) },
    "mac-preview-shield.json": .plugin {
        .model(["manual": try await $0.setMacPreviewShield(
            topicID: "topic_example_1", deliveryID: "dlv_example_31", enabled: false)])
    },
    "mac-preview-idle.json": .plugin {
        let result = try await $0.macPreview(topicID: "topic_example_1", deliveryID: "dlv_example_31")
        #expect(result.state == .idle && result.frame == nil && result.pointer == nil)
        return .verified
    },
    "mac-preview-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.sendJSON([String: Bool].self, method: "POST", path: "/head/mac-preview",
                                       body: ["action": "set", "enabled": "false"])
        return .verified
    },
    "browser-preview-stream.json": .plugin {
        let events = try await $0.browserPreviewEvents(topicID: "topic_example_1", deliveryID: "dlv_example_31")
        var count = 0
        for try await event in events {
            #expect(event == .frame(nil))
            count += 1
        }
        #expect(count == 1)
        return .verified
    },
    "secure-screen-stream.json": .plugin {
        let frames = try await $0.secureScreenStream(id: "sin_example_5", control: .init(id: "sin_example_5"))
        var states: [SecureScreenState] = []
        for try await state in frames { states.append(state) }
        #expect(states == [.waiting])
        return .verified
    },
    "browser-preview-empty.json": .plugin {
        let frame = try await $0.browserPreview(topicID: "topic_example_1", deliveryID: "dlv_example_31")
        #expect(frame == nil)
        return .verified
    },
    "browser-preview-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(
            method: "GET", path: "/topics/topic_example_1/deliveries/dlv_example_31/browser-preview",
            query: [("tab", "other")])
        return .verified
    },
    // 73차 미리보기 화면 직접 누르기·숫자 키패드 입력. 409는 `browserPreviewFailure`로 구별한다.
    "browser-preview-click.json": .plugin {
        try await $0.clickBrowserPreview(
            topicID: "topic_example_1", deliveryID: "dlv_example_31", frameID: "frm_example_1", x: 0.5, y: 0.75)
        return .verified
    },
    "browser-preview-click-stale.json": .plugin(.code(409, "preview_stale")) {
        do {
            try await $0.clickBrowserPreview(
                topicID: "topic_example_1", deliveryID: "dlv_example_31", frameID: "frm_example_0", x: 0.5, y: 0.75)
        } catch let error as HejoError {
            #expect(error.browserPreviewFailure == .stale)
            throw error
        }
        return .verified
    },
    "browser-preview-control.json": .plugin {
        try await $0.takeBrowserPreviewControl(
            topicID: "topic_example_1", deliveryID: "dlv_example_31", frameID: "frm_example_1",
            control: .init(topicID: "topic_example_1", deliveryID: "dlv_example_31"))
        return .verified
    },
    "browser-preview-control-stale.json": .plugin(.code(409, "preview_stale")) {
        try await $0.takeBrowserPreviewControl(
            topicID: "topic_example_1", deliveryID: "dlv_example_31", frameID: "frm_example_0",
            control: .init(topicID: "topic_example_1", deliveryID: "dlv_example_31"))
        return .verified
    },
    "browser-preview-wheel.json": .plugin {
        try await $0.inputBrowserPreview(
            topicID: "topic_example_1", deliveryID: "dlv_example_31", scrollID: String(repeating: "ab", count: 16),
            scrollSeq: 1, scroll: 300, x: 0.5, y: 0.75,
            control: .init(topicID: "topic_example_1", deliveryID: "dlv_example_31"))
        return .verified
    },
    "browser-preview-input.json": .plugin {
        try await $0.inputBrowserPreview(
            topicID: "topic_example_1", deliveryID: "dlv_example_31", frameID: "frm_example_1",
            input: .scroll(300, x: 0.5, y: 0.75))
        return .verified
    },
    "browser-preview-input-stale.json": .plugin(.code(409, "preview_stale")) {
        try await $0.inputBrowserPreview(
            topicID: "topic_example_1", deliveryID: "dlv_example_31", frameID: "frm_example_0", input: .key("Tab"))
        return .verified
    },
    "browser-preview-keypad.json": .plugin {
        let pressed = try await $0.pressBrowserPreviewKeypad(
            topicID: "topic_example_1", deliveryID: "dlv_example_31", frameID: "frm_example_1", digits: "000000")
        #expect(pressed == 6)
        return .verified
    },
    "browser-preview-keypad-not-found.json": .plugin(.code(409, "keypad_not_found")) {
        do {
            _ = try await $0.pressBrowserPreviewKeypad(
                topicID: "topic_example_1", deliveryID: "dlv_example_31", frameID: "frm_example_1", digits: "000000")
        } catch let error as HejoError {
            #expect(error.browserPreviewFailure == .keypadNotFound)
            throw error
        }
        return .verified
    },
    // 75차 보안 입력 카드. 409·404는 `secureInputFailure`로 구별한다.
    "secure-inputs-list.json": .plugin {
        .model(["items": try await $0.secureInputs(topicID: "topic_example_1")])
    },
    "secure-inputs-list-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(
            method: "GET", path: "/topics/topic_example_1/secure-inputs", query: [("all", "1")])
        return .verified
    },
    "secure-input-submit.json": .plugin {
        try await $0.submitSecureInput(id: "sin_example_1", mode: .text, value: "000000")
        return .verified
    },
    "secure-input-stale.json": .plugin(.code(409, "secure_input_stale")) {
        do {
            try await $0.submitSecureInput(id: "sin_example_1", mode: .text, value: "000000")
        } catch let error as HejoError {
            #expect(error.secureInputFailure == .stale)
            throw error
        }
        return .verified
    },
    "secure-input-rejected.json": .plugin(.code(409, "secure_input_rejected")) {
        try await $0.submitSecureInput(id: "sin_example_1", mode: .text, value: "000000")
        return .verified
    },
    "secure-input-unconfirmed.json": .plugin(.code(409, "secure_input_unconfirmed")) {
        try await $0.submitSecureInput(id: "sin_example_1", mode: .text, value: "000000")
        return .verified
    },
    "secure-input-not-found.json": .plugin(.code(404, "secure_input_not_found")) {
        do {
            try await $0.submitSecureInput(id: "sin_example_0", mode: .keypad, value: "000000")
        } catch let error as HejoError {
            #expect(error.secureInputFailure == .notFound)
            throw error
        }
        return .verified
    },
    "secure-input-cancel.json": .plugin {
        try await $0.cancelSecureInput(id: "sin_example_1")
        return .verified
    },
    "secure-input-cancel-not-found.json": .plugin(.code(404, "secure_input_not_found")) {
        do {
            try await $0.cancelSecureInput(id: "sin_example_0")
        } catch let error as HejoError {
            #expect(error.secureInputFailure == .notFound)
            throw error
        }
        return .verified
    },
    // 83·84차 그림 숫자판과 대기 카드. 목록의 image는 wait에서만, 그림 조회는 키 열 개 또는 표시 그림 하나.
    "secure-inputs-list-auth.json": .plugin {
        .model(["items": try await $0.secureInputs(topicID: "topic_example_1")])
    },
    "secure-screen-waiting.json": .plugin {
        let state = try await $0.secureInputScreenState(id: "sin_example_5", control: .init(id: "sin_example_5"))
        #expect(state == .waiting)
        return .verified
    },
    "secure-screen-preview.json": .plugin {
        let state = try await $0.secureInputScreenState(id: "sin_example_5", control: .init(id: "sin_example_5"))
        guard case .preview(let preview) = state else {
            Issue.record("표시 전용 화면이 필요하다")
            return .verified
        }
        #expect(preview.origin == "https://example.com")
        #expect(preview.width == 1 && preview.height == 1)
        return .verified
    },
    "secure-screen-confirm.json": .plugin {
        let state = try await $0.secureInputScreenState(id: "sin_example_5", control: .init(id: "sin_example_5"))
        #expect(state == .confirm(origin: "https://example.com", confirmationID: "confirm_example_1"))
        return .verified
    },
    "secure-screen-approve.json": .plugin {
        try await $0.approveSecureScreen(id: "sin_example_5", confirmationID: "confirm_example_1", control: .init(id: "sin_example_5"))
        return .verified
    },
    "secure-screen-wheel.json": .plugin {
        try await $0.submitSecureScreen(id: "sin_example_5", scrollID: String(repeating: "ab", count: 16),
                                        scrollSeq: 1, scroll: 400, x: 0.25, y: 0.75, control: .init(id: "sin_example_5"))
        return .verified
    },
    "secure-screen-scroll.json": .plugin {
        try await $0.submitSecureScreen(id: "sin_example_5", frameID: "frame_example_1", scroll: 400,
                                        x: 0.25, y: 0.75, control: .init(id: "sin_example_5"))
        return .verified
    },
    "secure-screen.json": .plugin {
        let frame = try await $0.secureInputScreen(id: "sin_example_5", control: .init(id: "sin_example_5"))
        #expect(frame.origin == "https://example.com")
        #expect(frame.frameID == "frame_example_1" && frame.width == 1 && frame.height == 1)
        return .verified
    },
    "secure-screen-click.json": .plugin {
        try await $0.submitSecureScreen(id: "sin_example_5", frameID: "frame_example_1", x: 0.5, y: 0.5, control: .init(id: "sin_example_5"))
        return .verified
    },
    "secure-screen-text.json": .plugin {
        try await $0.submitSecureScreen(id: "sin_example_5", frameID: "frame_example_2", text: "example", control: .init(id: "sin_example_5"))
        return .verified
    },
    "secure-screen-key.json": .plugin {
        try await $0.submitSecureScreen(id: "sin_example_5", frameID: "frame_example_2", key: "Backspace", control: .init(id: "sin_example_5"))
        return .verified
    },
    "secure-screen-missing.json": .plugin(.code(404, "secure_input_not_found")) {
        _ = try await $0.secureInputScreen(id: "sin_example_5", control: .init(id: "sin_example_5"))
        return .verified
    },
    "secure-screen-stale.json": .plugin(.code(409, "secure_input_stale")) {
        try await $0.submitSecureScreen(id: "sin_example_5", frameID: "frame_example_1", x: 0.5, y: 0.5, control: .init(id: "sin_example_5"))
        return .verified
    },
    "secure-input-picture.json": .plugin {
        let picture = try await $0.secureInputPicture(id: "sin_example_2")
        guard case .keys(let keys) = picture else { throw HejoError.decoding("키가 아니다") }
        #expect(keys.map(\.id) == (0..<10).map(PictureFixture.id))
        #expect(keys.map { [$0.row, $0.column] } == PictureFixture.positions.map { [$0.0, $0.1] })
        #expect(keys.allSatisfy { SecureInputPNG.size($0.png).map { $0.width == 1 && $0.height == 1 } == true })
        return .verified
    },
    "secure-input-picture-image.json": .plugin {
        let picture = try await $0.secureInputPicture(id: "sin_example_4")
        guard case .image(let png) = picture else { throw HejoError.decoding("그림이 아니다") }
        #expect(SecureInputPNG.size(png) != nil)
        return .verified
    },
    "secure-input-picture-not-found.json": .plugin(.code(404, "secure_input_not_found")) {
        do {
            _ = try await $0.secureInputPicture(id: "sin_example_0")
        } catch let error as HejoError {
            #expect(error.secureInputFailure == .notFound)
            throw error
        }
        return .verified
    },
    "secure-input-submit-picture.json": .plugin {
        let keys = PictureFixture.keys()
        try await $0.submitSecureInput(id: "sin_example_2", keys: [keys[9], keys[0], keys[0], keys[6], keys[5], keys[3]])
        return .verified
    },
    "secure-input-done.json": .plugin {
        try await $0.finishSecureInput(id: "sin_example_3")
        return .verified
    },
    "secure-input-mode-mismatch.json": .plugin(.invalidRequest) {
        do {
            try await $0.submitSecureInput(id: "sin_example_3", mode: .text, value: "000000")
        } catch let error as HejoError {
            #expect(error.isSecureInputNotDelivered && error.secureInputFailure == nil)
            throw error
        }
        return .verified
    },
    "health-ok.json": .plugin {
        let health = try await $0.health()
        #expect(health.hermes == HermesCompatibility(status: .ok, version: "1.0.2", missing: []), "health-ok: Hermes 호환 확인 ok")
        return .model(health)
    },
    // hejo-v1-5: 필수 표면이 빠진 Hermes. 버전을 모르면 null이다(계약 6절).
    "health-hermes-incompatible.json": .plugin {
        let health = try await $0.health()
        #expect(health.hermes?.status == .incompatible && health.hermes?.version == nil && health.hermes?.missing.count == 3)
        return .model(health)
    },
    "health-db-unavailable.json": .plugin(.databaseUnavailable) { .model(try await $0.health()) },

    "projects-list-ok.json": .plugin { .model(try await $0.projects(limit: 2)) },
    "projects-list-cursor-expired.json": .plugin(.cursorExpired(.ttl)) {
        .model(try await $0.projects(limit: 2, after: "cur_example_old"))
    },
    "projects-create-ok.json": .plugin {
        .model(try await $0.createProject(name: "블로그 연재", members: ["mira", "nova"], lead: "mira"))
    },
    "projects-create-invalid.json": .plugin(.invalidRequest) { .model(try await $0.createProject(name: "  ")) },
    "projects-create-lead-not-member.json": .plugin(.notAMember) {
        .model(try await $0.createProject(name: "블로그 연재", members: ["mira"], lead: "atlas"))
    },
    // 6단계: 프로젝트 작업 폴더.
    "projects-create-with-workspace.json": .plugin {
        .model(try await $0.createProject(
            name: "포트폴리오 사이트", members: ["atlas"], lead: "atlas", workspacePath: "~/Documents/portfolio"))
    },
    "projects-create-invalid-workspace.json": .plugin(.invalidWorkspace) {
        .model(try await $0.createProject(name: "시스템 정리", workspacePath: "/var/example-data"))
    },
    "projects-create-workspace-in-use.json": .plugin(.conflict(.workspaceInUse)) {
        .model(try await $0.createProject(name: "랜딩 페이지 복제", workspacePath: "/srv/example-home/HEJO/랜딩 페이지"))
    },
    "projects-update-workspace-ok.json": .plugin {
        .model(try await $0.updateProject(id: "proj_example_3", workspacePath: "~/Documents/blog"))
    },
    "projects-update-workspace-busy.json": .plugin(.conflict(.projectBusy)) {
        .model(try await $0.updateProject(id: "proj_example_1", workspacePath: "/srv/example-home/Documents/landing"))
    },
    // 10단계: 고객 채널(연결·해제·고객 주제·카드).
    "customer-channel-put-ok.json": .plugin {
        .model(try await $0.connectCustomerChannel(
            projectID: "proj_example_5", profile: "mira", sources: ["instagram", "naver_talk"]))
    },
    // 같은 프로필·출처로 다시 PUT(멱등, 겹친 출처는 하나로): 요청의 중복 `instagram`이 응답에서는 하나로 합쳐지고 `connected_at`은 그대로다.
    "customer-channel-put-replay.json": .plugin {
        .model(try await $0.connectCustomerChannel(
            projectID: "proj_example_5", profile: "mira", sources: ["instagram", "naver_talk", "instagram"]))
    },
    "customer-channel-put-invalid-source.json": .plugin(.invalidValue) {
        .model(try await $0.connectCustomerChannel(projectID: "proj_example_5", profile: "mira", sources: ["kakao"]))
    },
    "customer-channel-put-not-a-member.json": .plugin(.notAMember) {
        .model(try await $0.connectCustomerChannel(projectID: "proj_example_5", profile: "nova", sources: ["instagram"]))
    },
    "customer-channel-put-in-use.json": .plugin(.conflict(.customerChannelInUse)) {
        .model(try await $0.connectCustomerChannel(projectID: "proj_example_1", profile: "mira", sources: ["instagram"]))
    },
    "customer-channel-put-project-not-found.json": .plugin(.notFound(.project)) {
        .model(try await $0.connectCustomerChannel(projectID: "proj_missing", profile: "mira", sources: ["instagram"]))
    },
    "customer-channel-delete-ok.json": .plugin { .model(try await $0.disconnectCustomerChannel(projectID: "proj_example_5")) },
    "customer-channel-delete-project-not-found.json": .plugin(.notFound(.project)) {
        .model(try await $0.disconnectCustomerChannel(projectID: "proj_missing"))
    },
    "projects-get-customer-channel.json": .plugin { .model(try await $0.project(id: "proj_example_5")) },
    "topics-get-customer.json": .plugin { .model(try await $0.topic(id: "topic_example_11")) },
    "topics-list-customer.json": .plugin { .model(try await $0.topics(projectID: "proj_example_5", limit: 30)) },
    "messages-list-card.json": .plugin { .model(try await $0.messages(topicID: "topic_example_11", limit: 30)) },
    "messages-list-card-unreadable.json": .plugin { .model(try await $0.messages(topicID: "topic_example_12", limit: 30)) },
    // 카드 버튼 글자에 원본 메시지 번호를 붙인다(`to` 없음: 서버가 last_responder로 정한다).
    "messages-send-customer-button.json": .plugin {
        .model(try await $0.sendMessage(topicID: "topic_example_11", text: "승인", customerCardID: "msg_example_42"))
    },

    "fs-complete-ok.json": .plugin { .model(try await $0.fsComplete(path: "~/Doc")) },
    "fs-complete-invalid.json": .plugin(.invalidWorkspace) { .model(try await $0.fsComplete(path: "/var/lo")) },

    "projects-usage-ok.json": .plugin {
        .model(try await $0.projectUsage(
            projectID: "proj_example_1", since: Date(timeIntervalSince1970: 1_767_193_200),  // 2026-01-01T00:00:00+09:00
            timeZone: TimeZone(identifier: "Asia/Seoul")!))
    },
    "projects-usage-invalid-since.json": .plugin(.invalidRequest) {
        .model(try await $0.projectUsage(projectID: "proj_example_1", sinceText: "yesterday"))
    },
    "projects-usage-not-found.json": .plugin(.notFound(.project)) {
        .model(try await $0.projectUsage(projectID: "proj_missing", since: Date(timeIntervalSince1970: 1_767_225_600), timeZone: .gmt))
    },
    // 앱 자체 갱신: 빌드 정보와 압축 파일 내려받기(본문은 파일에 쓴다).
    "app-release-ok.json": .plugin { .model(try await $0.appRelease()) },
    "app-release-not-found.json": .plugin(.notFound(.appRelease)) { .model(try await $0.appRelease()) },
    "app-release-archive-ok.json": .plugin { try await downloadExampleArchive($0, build: "202601010000") },
    "app-release-archive-changed.json": .plugin(.conflict(.appReleaseChanged)) {
        try await downloadExampleArchive($0, build: "202512310000")
    },
    "app-release-archive-invalid-build.json": .plugin(.invalidRequest) { try await downloadExampleArchive($0, build: "latest") },
    "app-release-archive-not-found.json": .plugin(.notFound(.appRelease)) {
        try await downloadExampleArchive($0, build: "202601010000")
    },
    "projects-get-ok.json": .plugin { .model(try await $0.project(id: "proj_example_1")) },
    "projects-get-not-found.json": .plugin(.notFound(.project)) { .model(try await $0.project(id: "proj_missing")) },
    "projects-update-ok.json": .plugin {
        .model(try await $0.updateProject(id: "proj_example_1", name: "랜딩 페이지 v2"))
    },
    "projects-update-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.updateProject(id: "proj_example_1"))
    },
    "projects-delete-ok.json": .plugin { .model(try await $0.deleteProject(id: "proj_example_3")) },
    "projects-delete-busy.json": .plugin(.conflict(.projectBusy)) {
        .model(try await $0.deleteProject(id: "proj_example_1"))
    },

    "members-add-ok.json": .plugin {
        .model(try await $0.addMembers(projectID: "proj_example_3", profiles: ["atlas", "mira"]))
    },
    "members-add-profile-not-found.json": .plugin(.notFound(.profile)) {
        .model(try await $0.addMembers(projectID: "proj_example_3", profiles: ["ghost"]))
    },
    "members-remove-ok.json": .plugin {
        .model(try await $0.removeMember(projectID: "proj_example_3", profile: "mira"))
    },
    "members-remove-busy.json": .plugin(.conflict(.memberBusy)) {
        .model(try await $0.removeMember(projectID: "proj_example_1", profile: "atlas"))
    },
    "lead-set-ok.json": .plugin { .model(try await $0.setLead(projectID: "proj_example_1", profile: "mira")) },
    "lead-set-not-a-member.json": .plugin(.notAMember) {
        .model(try await $0.setLead(projectID: "proj_example_1", profile: "ghost"))
    },
    "lead-clear-ok.json": .plugin { .model(try await $0.clearLead(projectID: "proj_example_1")) },
    "lead-clear-project-not-found.json": .plugin(.notFound(.project)) {
        .model(try await $0.clearLead(projectID: "proj_missing"))
    },

    "topics-list-ok.json": .plugin {
        .model(try await $0.topics(projectID: "proj_example_4", limit: 3, filter: .all))
    },
    "topics-list-invalid-cursor.json": .plugin(.invalidCursor) {
        .model(try await $0.topics(projectID: "proj_example_4", limit: 3, after: "not_a_cursor"))
    },
    // 주제 묶음(6절).
    "topic-groups-get-ok.json": .plugin { .model(try await $0.topicGroups(projectID: "proj_example_1")) },
    "topic-groups-get-not-found.json": .plugin(.notFound(.project)) { .model(try await $0.topicGroups(projectID: "proj_missing")) },
    "topic-groups-create-ok.json": .plugin {
        .model(try await $0.changeTopicGroups(projectID: "proj_example_1", revision: 2, .create(name: "이사 준비")))
    },
    "topic-groups-create-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.changeTopicGroups(projectID: "proj_example_1", revision: 2, .create(name: "앱개발")))
    },
    "topic-groups-move-ok.json": .plugin {
        .model(try await $0.changeTopicGroups(
            projectID: "proj_example_1", revision: 2, .move(topicIDs: ["topic_example_1"], groupID: "tgrp_example_2")))
    },
    "topic-groups-move-conflict.json": .plugin(.code(409, "revision_conflict")) {
        .model(try await $0.changeTopicGroups(
            projectID: "proj_example_1", revision: 1, .move(topicIDs: ["topic_example_1"], groupID: "tgrp_example_2")))
    },
    "topic-groups-classify-ok.json": .plugin {
        .model(ClassifyReply(job: try await $0.classifyTopics(projectID: "proj_example_1", revision: 2, requestID: "req_example_1")))
    },
    "topic-groups-classify-busy.json": .plugin(.code(409, "conflict")) {
        .model(ClassifyReply(job: try await $0.classifyTopics(projectID: "proj_example_1", revision: 3, requestID: "req_example_2")))
    },
    "topic-groups-classify-no-head.json": .plugin(.code(409, "head_not_assigned")) {
        .model(ClassifyReply(job: try await $0.classifyTopics(projectID: "proj_example_1", revision: 2, requestID: "req_example_1")))
    },
    "topics-create-ok.json": .plugin { .model(try await $0.createTopic(projectID: "proj_example_3", title: "첫 주제")) },
    // hejo-v1-2 주제와 첫 글 한 번에 만들기(T-03-01). 오류는 `TopicStartFailure.rejected`에 든 기존 분류 오류로 확인한다.
    "topics-start-settings.json": .plugin { client in
        .model(try await client.startTopic(
            projectID: "proj_example_3", text: "다음 주 블로그 연재에 쓸 글감 다섯 개를 골라서 각각 한 줄 요약과 참고 자료까지 정리해줘",
            settings: ["mira": .init(model: .init(provider: "example-provider", id: "model-example-2"),
                                     reasoning: .high, permission: .ask)]
        ))
    },
    "topics-start-ok.json": .plugin { client in
        .model(try await rejectedAsHejoError {
            try await client.startTopic(projectID: "proj_example_3", text: "다음 주 블로그 연재에 쓸 글감 다섯 개를 골라서 각각 한 줄 요약과 참고 자료까지 정리해줘")
        })
    },
    "topics-start-deleted.json": .plugin(.conflict(.topicDeleted)) { client in
        .model(try await rejectedAsHejoError {
            try await client.startTopic(projectID: "proj_example_3",
                text: "다음 주 블로그 연재에 쓸 글감 다섯 개를 골라서 각각 한 줄 요약과 참고 자료까지 정리해줘",
                clientMessageID: "start_example_deleted")
        })
    },
    "topics-start-attachment.json": .plugin { client in
        .model(try await rejectedAsHejoError {
            try await client.startTopic(
                projectID: "proj_example_3", text: "@nova 첨부한 화면을 보고 바뀐 점을 정리해줘\n항목별로 짧게 써 줘", to: ["nova"],
                attachments: [TopicStartAttachment(name: "screenshot.png", mime: "image/png", data: Data(base64Encoded: "iVBORw0KGgo=")!)],
                clientMessageID: "cmid_example_3")
        })
    },
    "topics-start-secret.json": .plugin { client in
        .model(try await rejectedAsHejoError {
            try await client.startTopic(projectID: "proj_example_3", text: "다음 주에 할 이야기를 미리 정리해 보고 싶어", secret: true)
        })
    },
    "topics-start-secret-attachment.json": .plugin(.invalidRequest) { client in
        .model(try await rejectedAsHejoError {
            try await client.startTopic(
                projectID: "proj_example_3", text: "이 화면을 봐 줘",
                attachments: [TopicStartAttachment(name: "a.png", mime: "image/png", data: Data(base64Encoded: "iVBORw0KGgo=")!)], secret: true)
        })
    },
    "topics-start-no-recipient.json": .plugin(.noRecipient) { client in
        .model(try await rejectedAsHejoError { try await client.startTopic(projectID: "proj_example_2", text: "이번 달 지출을 정리해줘") })
    },
    // 글이 빠진 요청은 타입 있는 인자로 만들 수 없어 예시 본문 그대로 보낸다.
    "topics-start-invalid.json": .plugin(.invalidRequest) { client in
        .model(try await rejectedAsHejoError {
            try await client.startTopic(projectID: "proj_example_3", body: try exampleBody("topics-start-invalid.json"))
        })
    },
    "topics-create-hj1000.json": .plugin {
        .model(try await $0.createTopic(projectID: "proj_example_4", title: "새 주제"))
    },
    "topics-create-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.createTopic(projectID: "proj_example_3", title: ""))
    },
    "topics-create-project-not-found.json": .plugin(.notFound(.project)) {
        .model(try await $0.createTopic(projectID: "proj_missing", title: "첫 주제"))
    },
    "topics-get-ok.json": .plugin { .model(try await $0.topic(id: "topic_example_1")) },
    "topics-pin-ok.json": .plugin {
        let topic = try await $0.setTopicPinned(id: "topic_example_1", pinned: true)
        #expect(topic.pinOrder == 1)
        return .model(topic)
    },
    "topics-pin-limit.json": .plugin(.conflict(.topicPinLimit)) {
        .model(try await $0.setTopicPinned(id: "topic_example_1", pinned: true))
    },
    "topics-get-dev.json": .plugin { .model(try await $0.topic(id: "topic_example_30")) },
    "topics-get-waiting.json": .plugin { .model(try await $0.topic(id: "topic_example_32")) },
    "topics-get-setting.json": .plugin {
        let topic = try await $0.topic(id: "topic_example_40")
        #expect(topic.settingWaiting && topic.appRequest, "topics-get-setting: 두 표시")
        return .model(topic)
    },
    "topics-get-push-offer.json": .plugin {
        let topic = try await $0.topic(id: "topic_example_30")
        #expect(topic.offers.map(\.kind) == ["push"] && topic.offers.first?.topicID == topic.id, "topics-get-push-offer: 보여 준 기록")
        #expect(topic.offerMessages == ["apr_example_1": "msg_example_shown"], "topics-get-push-offer: 보여 준 글")
        #expect(topic.signRequest == StudioSignRequest(messageID: "msg_example_40", approvalID: "apr_example_1"),
                "topics-get-push-offer: 서명을 기다리는 글")
        return .model(topic)
    },
    "topics-get-not-found.json": .plugin(.notFound(.topic)) { .model(try await $0.topic(id: "topic_missing")) },
    "topics-delete-ok.json": .plugin { .model(try await $0.deleteTopic(id: "topic_example_2")) },
    "topics-delete-busy.json": .plugin(.conflict(.topicBusy)) { .model(try await $0.deleteTopic(id: "topic_example_1")) },
    "topics-delete-not-found.json": .plugin(.notFound(.topic)) { .model(try await $0.deleteTopic(id: "topic_missing")) },
    "topics-rename-ok.json": .plugin {
        .model(try await $0.renameTopic(id: "topic_example_1", title: "  프리뷰 페이지 최종 점검 "))
    },
    "topics-rename-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.renameTopic(id: "topic_example_1", title: "   "))
    },
    "topics-rename-archived.json": .plugin(.conflict(.topicArchived)) {
        .model(try await $0.renameTopic(id: "topic_example_2", title: "새 제목"))
    },
    "topics-archive-ok.json": .plugin { .model(try await $0.archiveTopic(id: "topic_example_2")) },
    "topics-archive-busy.json": .plugin(.conflict(.topicBusy)) {
        .model(try await $0.archiveTopic(id: "topic_example_1"))
    },

    "messages-list-ok.json": .plugin {
        let page = try await $0.messages(topicID: "topic_example_5", limit: 3, includeQueue: true)
        #expect(page.deliveryQueue == [], "messages-list-ok: 대기열을 확인했고 활성 전달이 없다")
        #expect(page.items.allSatisfy { $0.route == nil }, "messages-list-ok: route 키가 없는 옛 메시지")
        return .model(page)
    },
    // V7.5: 헤드가 연결한 사용자 글에만 route가 있고 직원 답에는 키가 없다(재인코드도 키를 내지 않는다).
    "messages-list-route.json": .plugin {
        let page = try await $0.messages(topicID: "topic_example_21", limit: 2)
        #expect(page.deliveryQueue == nil, "messages-list-route: 대기열 키가 없으면 미확인")
        #expect(page.items.first?.route == MessageRoute(
            headProfile: "default", originTopicID: "topic_example_20", originMessageID: "msg_example_40"), "messages-list-route: 연결 표시")
        #expect(page.items.first?.recipients == ["atlas"] && page.items.last?.route == nil, "messages-list-route: 답에는 route 없음")
        return .model(page)
    },
    // V7.7: 헤드의 답에만 위임 줄이 있다(넘긴 답은 sent, 보고하는 답은 report). 사용자 글에는 키가 없다.
    "messages-list-delegation.json": .plugin {
        let page = try await $0.messages(topicID: "topic_example_20", limit: 3)
        let link = DelegationLink(id: "dlg_example_1", role: "sent", profile: "atlas", projectID: "proj_example_1",
                                  topicID: "topic_example_21", flightCode: "HJ109", title: "랜딩 페이지 2단 시안")
        var report = link
        report.role = "report"
        #expect(page.items.map(\.delegations) == [nil, [link], [report]], "messages-list-delegation: 위임 줄")
        #expect(page.items.last?.delegations?.first?.isReport == true)
        return .model(page)
    },
    // 헤드의 답에만 설정 줄이 있다. 같은 카드의 줄은 card_id가 같다.
    "messages-list-setting.json": .plugin {
        let page = try await $0.messages(topicID: "topic_example_40")
        #expect(page.items.first?.settingChanges == nil)
        #expect(page.items.last?.settingChanges?.map(\.state) == [.applied, .sent, .waiting, .waiting], "messages-list-setting: 상태")
        #expect(page.items.last?.settingChanges?.map(\.cardID) == [nil, nil, "scd_example_1", "scd_example_1"])
        return .model(page)
    },
    // 헤드의 답에만 문자 카드가 있다.
    "messages-list-sms.json": .plugin {
        let page = try await $0.messages(topicID: "topic_example_40")
        #expect(page.items.first?.smsCards == nil)
        #expect(page.items.last?.smsCards?.map(\.state) == [.waiting], "messages-list-sms: 상태")
        return .model(page)
    },
    "messages-list-choice.json": .plugin {
        let page = try await $0.messages(topicID: "topic_example_41")
        #expect(page.items.first?.choiceCards?.map(\.options.count) == [5, 3])
        #expect(page.items.first?.choiceCards?.allSatisfy(\.isActionable) == true)
        return .model(page)
    },
    "choice-respond-ok.json": .plugin {
        .model(try await $0.answerChoiceCard(topicID: "topic_example_41", id: "chc_example_1", optionID: "new_memo"))
    },
    "choice-respond-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.answerChoiceCard(topicID: "topic_example_41", id: "chc_example_1", optionID: "other"))
    },
    "choice-respond-not-found.json": .plugin(.code(404, "not_found")) {
        .model(try await $0.answerChoiceCard(topicID: "topic_example_1", id: "chc_example_1", optionID: "new_memo"))
    },
    "choice-respond-conflict.json": .plugin(.code(409, "conflict")) {
        .model(try await $0.answerChoiceCard(topicID: "topic_example_41", id: "chc_example_1", optionID: "close"))
    },
    "choice-respond-expired.json": .plugin(.code(409, "conflict")) {
        .model(try await $0.answerChoiceCard(topicID: "topic_example_41", id: "chc_example_1", optionID: "new_memo"))
    },
    "choice-retry-refused.json": .plugin(.conflict(.deliveryNotRetryable)) {
        .model(try await $0.retryDelivery(id: "dlv_example_70"))
    },
    "messages-list-search.json": .plugin {
        .model(try await $0.messages(topicID: "topic_example_78", limit: 2))
    },
    "messages-list-cursor-expired.json": .plugin(.cursorExpired(.epoch)) {
        .model(try await $0.messages(topicID: "topic_example_1", limit: 3, before: "cur_example_old"))
    },
    "messages-send-daily.json": .plugin {
        .model(try await $0.sendMessage(
            topicID: "topic_example_1", text: "내일부터 오전9시에 매일 국내스포츠관련기사 검색해서 정보 파악하고 요약해서 나한테 알려줘", to: ["mira"]))
    },
    "messages-send-ok.json": .plugin {
        .model(try await $0.sendMessage(
            topicID: "topic_example_1", text: "@mira @atlas 결과를 서로 비교해줘", to: ["mira", "atlas"]))
    },
    "messages-send-last-responder.json": .plugin {
        .model(try await $0.sendMessage(topicID: "topic_example_1", text: "방금 만든 페이지에 푸터를 추가해줘"))
    },
    "messages-send-no-recipient.json": .plugin(.noRecipient) {
        .model(try await $0.sendMessage(topicID: "topic_example_3", text: "진행 상황 알려줘"))
    },
    "messages-send-not-a-member.json": .plugin(.notAMember) {
        .model(try await $0.sendMessage(topicID: "topic_example_1", text: "@ghost 안녕", to: ["ghost"]))
    },
    "messages-send-topic-archived.json": .plugin(.conflict(.topicArchived)) {
        .model(try await $0.sendMessage(topicID: "topic_example_1", text: "다시 시작하자"))
    },
    "messages-send-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.sendMessage(topicID: "topic_example_1", text: "   "))
    },

    // 6단계: 멱등 키·첨부·전송 방식.
    "messages-send-with-attachments.json": .plugin {
        .model(try await $0.sendMessage(
            topicID: "topic_example_1", text: "@atlas 첨부한 화면과 보고서를 보고 비교해줘", to: ["atlas"],
            clientMessageID: "cmid_example_1", attachments: ["att_example_1", "att_example_2"], mode: .queue))
    },
    "messages-send-steer.json": .plugin {
        .model(try await $0.sendMessage(
            topicID: "topic_example_1", text: "방향을 바꿔서 푸터부터 확인해줘", to: ["atlas"],
            clientMessageID: "cmid_example_2", mode: .steer))
    },
    "messages-send-replay.json": .plugin {
        .model(try await $0.sendMessage(
            topicID: "topic_example_1", text: "@atlas 첨부한 화면과 보고서를 보고 비교해줘", to: ["atlas"],
            clientMessageID: "cmid_example_1", attachments: ["att_example_1", "att_example_2"], mode: .queue))
    },
    // 허용되지 않은 mode는 타입 있는 인자로 만들 수 없어 예시 본문 그대로 보낸다.
    "messages-send-invalid-mode.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(
            method: "POST", path: "/topics/topic_example_1/messages",
            body: try exampleBody("messages-send-invalid-mode.json"))
        return .verified
    },
    "messages-send-attachment-not-found.json": .plugin(.notFound(.attachment)) {
        .model(try await $0.sendMessage(
            topicID: "topic_example_1", text: "첨부를 보고 정리해줘", to: ["atlas"], attachments: ["att_example_missing"]))
    },
    "messages-send-too-many-attachments.json": .plugin(.tooManyAttachments) {
        .model(try await $0.sendMessage(
            topicID: "topic_example_1", text: "이미지를 모두 비교해줘", to: ["atlas"],
            attachments: (11...21).map { "att_example_\($0)" }))
    },
    // 8바이트 PNG 머리말 `89 50 4E 47 0D 0A 1A 0A`의 base64가 예시 본문과 같다.
    "attachments-upload-ok.json": .plugin {
        .model(try await $0.uploadAttachment(
            topicID: "topic_example_1", name: "screenshot.png", mime: "image/png",
            data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
    },
    // 예시 본문의 data_base64는 자리표시이므로 원시 호출로 그대로 보낸다. 실제 16 MiB 초과 업로드는 아래 별도 시험이 다룬다.
    "attachments-upload-too-large.json": .plugin(.attachmentTooLarge) {
        _ = try await $0.core.execute(
            method: "POST", path: "/topics/topic_example_1/attachments",
            body: try exampleBody("attachments-upload-too-large.json"))
        return .verified
    },
    // 깨진 base64는 `Data`로는 만들 수 없어 원시 호출로 보낸다.
    "attachments-upload-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(
            method: "POST", path: "/topics/topic_example_1/attachments",
            body: try exampleBody("attachments-upload-invalid.json"))
        return .verified
    },
    // 보낸 사진 읽기: 예시의 data_base64는 8바이트 PNG 머리말이다. 풀었다가 다시 담은 본문이 예시와 같아야 한다.
    "attachments-get-image-ok.json": .plugin {
        let image = try await $0.attachmentImage(topicID: "topic_example_1", attachmentID: "att_example_1")
        guard image.data == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else {
            throw HejoError.unexpected("사진 바이트가 예시와 다르다")
        }
        return .model(image)
    },
    "attachments-get-not-found.json": .plugin(.notFound(.attachment)) {
        .model(try await $0.attachmentImage(topicID: "topic_example_1", attachmentID: "att_example_missing"))
    },
    "attachments-get-not-image.json": .plugin(.invalidRequest) {
        .model(try await $0.attachmentImage(topicID: "topic_example_1", attachmentID: "att_example_2"))
    },
    "interrupt-ok.json": .plugin { .model(try await $0.interrupt(topicID: "topic_example_1", profiles: ["atlas"])) },
    "interrupt-none.json": .plugin { .model(try await $0.interrupt(topicID: "topic_example_1")) },
    "interrupt-topic-not-found.json": .plugin(.notFound(.topic)) {
        .model(try await $0.interrupt(topicID: "topic_missing"))
    },

    "deliveries-retry-ok.json": .plugin { .model(try await $0.retryDelivery(id: "dlv_example_31")) },
    "deliveries-retry-not-found.json": .plugin(.notFound(.delivery)) {
        .model(try await $0.retryDelivery(id: "dlv_missing"))
    },
    "deliveries-retry-not-retryable.json": .plugin(.conflict(.deliveryNotRetryable)) {
        .model(try await $0.retryDelivery(id: "dlv_example_4"))
    },

    "agents-get-ok.json": .plugin { .model(try await $0.agentInfo(profile: "atlas")) },
    // 직원 사진: 성공 예시는 본문 바이트를 담지 않는다(`response: null`). 받은 바이트를 해석하지 않고 그대로 돌려주는지 본다.
    "agents-avatar-ok.json": .plugin {
        let avatar = try await $0.agentAvatar(profile: "atlas")
        #expect(avatar == .png(Data()), "agents-avatar-ok: 본문 바이트를 그대로 돌려준다")
        return .verified
    },
    // 사진 없음은 오류가 아니라 `.noPicture`다(오류 예시지만 던지지 않는다).
    "agents-avatar-not-found.json": .plugin(.answeredAsValue) {
        let avatar = try await $0.agentAvatar(profile: "nova")
        #expect(avatar == .noPicture, "agents-avatar-not-found: 사진 없음")
        return .verified
    },
    "agents-avatar-profile-not-found.json": .plugin(.notFound(.profile)) {
        _ = try await $0.agentAvatar(profile: "ghost")
        return .verified
    },
    "agents-get-not-found.json": .plugin(.notFound(.profile)) { .model(try await $0.agentInfo(profile: "ghost")) },
    "agent-compress-ok.json": .plugin {
        .model(try await $0.compress(topicID: "topic_example_1", profile: "atlas"))
    },
    "agent-compress-busy.json": .plugin(.conflict(.agentBusy)) {
        .model(try await $0.compress(topicID: "topic_example_1", profile: "atlas"))
    },
    "agent-compress-not-a-member.json": .plugin(.notAMember) {
        .model(try await $0.compress(topicID: "topic_example_1", profile: "ghost"))
    },

    // 7단계: 설정 창(직원 설정·도구·스킬·작업 폴더 루트·보관 해제).
    "agents-list-ok.json": .plugin { .model(ItemsBox(items: try await $0.agents())) },
    "agents-list-hermes-unavailable.json": .plugin(.hermesUnavailable) { .model(ItemsBox(items: try await $0.agents())) },
    "agent-photo-read-ok.json": .plugin { try await readPhotoExample($0, profile: "atlas") },
    "agent-photo-read-empty.json": .plugin { try await readPhotoExample($0, profile: "atlas") },
    "agent-photo-read-not-found.json": .plugin(.notFound(.profile)) { try await readPhotoExample($0, profile: "ghost") },
    "agent-photo-put-ok.json": .plugin {
        try await $0.putAgentPhoto(profile: "atlas", access: photoAccess, sealed: Data(repeating: 0x42, count: 32))
        return .model(["ok": true])
    },
    "agent-photo-put-invalid.json": .plugin(.invalidValue) {
        _ = try await $0.core.execute(
            method: "PUT", path: "/agents/atlas/photo", body: try exampleBody("agent-photo-put-invalid.json"))
        return .verified
    },
    "agent-photo-delete-ok.json": .plugin {
        try await $0.deleteAgentPhoto(profile: "atlas", access: photoAccess)
        return .model(["ok": true])
    },
    "agent-photo-delete-not-found.json": .plugin(.notFound(.profile)) {
        try await $0.deleteAgentPhoto(profile: "ghost", access: photoAccess)
        return .verified
    },
    "agent-config-get-ok.json": .plugin { .model(try await $0.agentConfig(profile: "atlas")) },
    "agent-config-get-not-found.json": .plugin(.notFound(.profile)) {
        .model(try await $0.agentConfig(profile: "ghost"))
    },
    "agent-config-put-ok.json": .plugin {
        .model(try await $0.updateAgentConfig(
            profile: "atlas",
            update: AgentConfigUpdate(
                model: ModelRef(provider: "example-provider", id: "model-example-2"),
                approvals: ApprovalUpdate(mode: .manual, timeout: 600))))
    },
    "agent-config-put-confirmation-required.json": .plugin(.conflict(.confirmationRequired)) {
        .model(try await $0.updateAgentConfig(
            profile: "atlas",
            update: AgentConfigUpdate(model: ModelRef(provider: "example-provider", id: "model-example-premium"))))
    },
    "agent-config-put-question-timeout.json": .plugin {
        .model(try await $0.updateAgentConfig(
            profile: "atlas", update: AgentConfigUpdate(approvals: ApprovalUpdate(questionTimeout: 600))))
    },
    "agent-grants-list-ok.json": .plugin { .model(try await $0.agentGrants(profile: "atlas")) },
    "agent-grants-list-not-found.json": .plugin(.notFound(.profile)) { .model(try await $0.agentGrants(profile: "ghost")) },
    "agent-grants-delete-ok.json": .plugin { .model(try await $0.deleteAgentGrant(profile: "atlas", id: "agr_example_2")) },
    "agent-grants-delete-not-found.json": .plugin(.notFound(.profile)) {
        .model(try await $0.deleteAgentGrant(profile: "ghost", id: "agr_example_1"))
    },
    "agent-config-put-invalid.json": .plugin(.invalidValue) {
        .model(try await $0.updateAgentConfig(
            profile: "atlas", update: AgentConfigUpdate(approvals: ApprovalUpdate(timeout: 0))))
    },
    // 직원(프로필)의 모델은 null로 비울 수 없다(8단계 B1). 타입 있는 인자로 만들 수 없어 예시 본문 그대로 보낸다.
    "agent-config-put-model-null.json": .plugin(.invalidValue) {
        _ = try await $0.core.execute(
            method: "PUT", path: "/agents/atlas/config", body: try exampleBody("agent-config-put-model-null.json"))
        return .verified
    },
    "agent-config-put-format-guide-off.json": .plugin {
        .model(try await $0.updateAgentConfig(profile: "atlas", update: AgentConfigUpdate(formatGuide: false)))
    },
    "agent-config-put-format-guide-null.json": .plugin {
        .model(try await $0.updateAgentConfig(profile: "atlas", update: .followCommonFormatGuide))
    },
    // 불리언도 null도 아닌 값은 타입 있는 인자로 만들 수 없어 예시 본문 그대로 보낸다.
    "agent-config-put-format-guide-invalid.json": .plugin(.invalidValue) {
        _ = try await $0.core.execute(
            method: "PUT", path: "/agents/atlas/config", body: try exampleBody("agent-config-put-format-guide-invalid.json"))
        return .verified
    },
    "agent-config-put-reasoning-none.json": .plugin {
        .model(try await $0.updateAgentConfig(profile: "atlas", update: AgentConfigUpdate(reasoning: "none")))
    },
    "agent-config-put-reasoning-null.json": .plugin {
        .model(try await $0.updateAgentConfig(profile: "atlas", update: .clearReasoning))
    },
    "studio-jobs-post-ok.json": .plugin {
        .model(StudioDevJobBox(job: try await $0.createStudioJob(requestID: "req_example_1", developer: "dev", beneficiary: "helper",
            target: "tool", title: "엑셀 분석 도구", prompt: "엑셀 파일을 분석하는 도구를 만들어 줘", model: "model-example", reasoning: "medium")))
    },
    "studio-jobs-post-create-deleted.json": .plugin(.conflict(.other)) {
        .model(StudioDevJobBox(job: try await $0.createStudioJob(requestID: "req_example_1", developer: "dev", beneficiary: "helper",
            target: "tool", title: "엑셀 분석 도구", prompt: "엑셀 파일을 분석하는 도구를 만들어 줘", model: "model-example", reasoning: "medium")))
    },
    "studio-jobs-post-error.json": .plugin(.studioUnavailable) {
        .model(StudioDevJobBox(job: try await $0.createStudioJob(requestID: "req_example_1", developer: "dev", beneficiary: "helper",
            target: "tool", title: "엑셀 분석 도구", prompt: "엑셀 파일을 분석하는 도구를 만들어 줘", model: "model-example", reasoning: "medium")))
    },
    "studio-jobs-post-list-chat.json": .plugin {
        .model(try await $0.studioJobOverview(developer: "dev").contractValue)
    },
    "studio-jobs-post-create-chat.json": .plugin {
        .model(StudioDevJobBox(job: try await $0.createStudioJob(requestID: "req_example_2", developer: "dev", beneficiary: "helper",
            target: "tool", title: "Paseo 설치 문의", prompt: "Paseo는 어떻게 설치해?", model: nil, reasoning: nil)))
    },
    "studio-jobs-post-not-ready.json": .plugin(.conflict(.other)) {
        .model(try await $0.prepareStudioJobPush(requestID: "req_example_3", jobID: "job_example_2", revision: 1))
    },
    "studio-jobs-post-approve-scope.json": .plugin {
        .model(StudioDevJobBox(job: try await $0.approveStudioJobScope(requestID: "req_example_4", jobID: "job_example_1", revision: 2,
            proposalSHA256: String(repeating: "e", count: 64))))
    },
    "studio-jobs-post-seed.json": .plugin {
        .model(try await $0.studioJobSeed(jobID: "job_example_1", generation: "gen_example_1"))
    },
    "studio-jobs-post-caller.json": .plugin {
        .model(StudioCallerBody(assignment: try await $0.studioJobCaller(jobID: "job_example_1", generation: "gen_example_1",
            session: "session_example_1", toolUseID: "toolu_example_1")))
    },
    "studio-jobs-post-apply.json": .plugin {
        let content = "def analyze(path):\n    return []\n"
        let sha = Data(SHA256.hash(data: Data(content.utf8))).map { String(format: "%02x", $0) }.joined()
        return .model(try await $0.applyStudioJob(requestID: "req_example_5", jobID: "job_example_1", generation: "gen_example_1",
            files: [StudioDevFile(path: "tools/excel/analyze.py", sha256: sha, content: content)]))
    },
    "studio-jobs-post-status-flow.json": .plugin {
        let status = try await $0.studioJobStatus(jobID: "job_example_1")
        #expect(status.job.isPaseo && status.job.flow?.awaitsStart == true, "status-flow: 시작 카드 대기")
        #expect(status.timeline.last?.card?.kind == "mode-picker", "status-flow: 마지막 항목은 개발 시작 카드")
        return .model(status)
    },
    "studio-jobs-post-flow.json": .plugin {
        let a = try await $0.studioJobFlow(requestID: "req_example_3", jobID: "job_example_1", revision: 1, action: "begin_development",
            input: ["method": .string("solo"), "build": .null, "model": .null, "review": .null, "placement": .string("wait"),
                    "scope": .string("엑셀 파일을 분석하는 도구를 만들어 줘")])
        return .model(StudioFlowBody(job: a.job, result: a.result))
    },
    "studio-jobs-post-flow-options.json": .plugin {
        .model(StudioFlowOptionsBody(options: try await $0.studioJobFlowOptions(jobID: "job_example_1", what: "models", provider: "claude")))
    },
    "studio-jobs-post-question.json": .plugin {
        .model(StudioDevJobBox(job: try await $0.answerStudioJobQuestion(requestID: "req_example_4", jobID: "job_example_1", revision: 2,
            questionID: "perm_example_1", answers: ["어느 시트를 분석할까요?": "첫 시트"], actionID: nil)))
    },
    "studio-jobs-post-archive.json": .plugin {
        let job = try await $0.controlStudioJob("archive", requestID: "req_example_10", jobID: "job_example_1", revision: 4)
        #expect(job.isArchived && job.capabilities == ["status", "unarchive", "delete"] && job.tabs == [], "archive: 보관된 작업")
        return .model(StudioDevJobBox(job: job))
    },
    "studio-jobs-post-delete.json": .plugin {
        .model(try await $0.deleteStudioJob(requestID: "req_example_20", jobID: "job_example_1", revision: 5))
    },
    "studio-jobs-post-delete-conflict.json": .plugin(.conflict(.other)) {
        .model(try await $0.deleteStudioJob(requestID: "req_example_20", jobID: "job_example_1", revision: 4))
    },
    "studio-jobs-post-unarchive.json": .plugin {
        let job = try await $0.controlStudioJob("unarchive", requestID: "req_example_11", jobID: "job_example_1", revision: 5)
        #expect(job.archived == false && job.can("archive") && job.tabs?.count == 2, "unarchive: 탭이 돌아온다")
        return .model(StudioDevJobBox(job: job))
    },
    "studio-jobs-post-tab-create.json": .plugin {
        let a = try await $0.createStudioJobTab(requestID: "req_example_8", jobID: "job_example_1", revision: 2,
            prompt: "시험 코드를 따로 검토해 줘", title: "시험 검토")
        #expect(a.tab == "ses_example_2" && a.job.tabs?.map(\.main) == [true, false], "tab-create: 새 탭은 주 세션이 아니다")
        return .model(StudioTabBody(job: a.job, tab: a.tab))
    },
    "studio-jobs-post-tab-stop.json": .plugin {
        .model(StudioDevJobBox(job: try await $0.stopStudioJobTab(requestID: "req_example_9", jobID: "job_example_1", revision: 3,
            tab: "ses_example_2")))
    },
    "studio-jobs-post-status-tab.json": .plugin {
        let status = try await $0.studioJobStatus(jobID: "job_example_1", tab: "ses_example_2")
        #expect(status.tab == "ses_example_2" && status.tabQuestions == [], "status-tab: 조회한 탭과 그 세션의 대기 요청")
        return .model(status)
    },
    "studio-jobs-post-archived-message.json": .plugin(.conflict(.other)) {
        .model(StudioDevJobBox(job: try await $0.sendStudioJobMessage(requestID: "req_example_12", jobID: "job_example_1", revision: 5,
            text: "이어서 해 줘", model: nil, reasoning: nil)))
    },
    "studio-jobs-post-tab-not-found.json": .plugin(.studioNotFound) {
        .model(try await $0.studioJobStatus(jobID: "job_example_1", tab: "ses_example_9"))
    },
    "studio-jobs-post-message-images.json": .plugin {
        .model(StudioDevJobBox(job: try await $0.sendStudioJobMessage(requestID: "req_example_10", jobID: "job_example_1",
            revision: 3, text: "이 화면처럼 버튼을 고쳐 줘", model: nil, reasoning: nil,
            images: [StudioDevImageUpload(mime: "image/png", data: Data(base64Encoded: tinyPNG)!)])))
    },
    "studio-jobs-post-image.json": .plugin {
        let image = try await $0.studioJobImage(jobID: "job_example_1", imageID: "upload_example_1")
        #expect(image.data == Data(base64Encoded: tinyPNG)! && image.size == image.data.count, "image: 바이트와 크기")
        return .model(StudioImageBody(image: image))
    },
    "studio-jobs-post-image-not-found.json": .plugin(.studioNotFound) {
        .model(StudioImageBody(image: try await $0.studioJobImage(jobID: "job_example_1", imageID: "upload_example_9")))
    },
    "studio-jobs-post-lead.json": .plugin {
        .model(StudioLeadBody(lead: try await $0.studioJobLead()))
    },
    "studio-jobs-post-lead-set.json": .plugin {
        .model(StudioLeadBody(lead: try await $0.setStudioJobLead(requestID: "req_example_6", profile: "devlead")))
    },
    "studio-jobs-post-status-lead.json": .plugin {
        let status = try await $0.studioJobStatus(jobID: "job_example_1")
        #expect(status.job.isLead && status.job.lead?.profile == "devlead" && status.job.attention == "start", "status-lead: 팀장 작업")
        #expect(status.timeline.map(\.kind) == ["lead_message", "lead_message", "user_message", "card", "relay", "card",
                                                "user_message", "relay"], "status-lead: 시각순 합친 타임라인")
        #expect(status.timeline.map(\.origin) == [nil, nil, "lead", nil, nil, nil, "paseo", nil], "status-lead: user_message 출처")
        #expect(status.timeline[2].isFromLead, "status-lead: 팀장이 보낸 요청서")
        #expect(status.timeline[6].isFromPaseoApp && !status.timeline[2].isFromPaseoApp, "status-lead: Paseo 앱 직접 지시")
        return .model(status)
    },
    "studio-jobs-post-proposal.json": .plugin {
        .model(StudioDevJobBox(job: try await $0.answerStudioJobProposal(requestID: "req_example_7", jobID: "job_example_1", revision: 2,
            proposalID: "prop_example_1", action: "accept")))
    },
    "studio-jobs-post-prepare-push.json": .plugin {
        let prepared = try await $0.prepareStudioJobPush(requestID: "req_example_3", jobID: "job_example_1", revision: 3)
        #expect(prepared.push.approval?.kind == "push" && prepared.push.reasons.isEmpty, "prepare-push: 서명할 기록이 있음")
        return .model(prepared)
    },
    "studio-jobs-post-prepare-push-blocked.json": .plugin {
        let prepared = try await $0.prepareStudioJobPush(requestID: "req_example_3", jobID: "job_example_1", revision: 3)
        #expect(prepared.push.approval == nil && prepared.push.reasons.map(\.code) == ["remote_moved", "no_device"],
                "prepare-push-blocked: 기록 없이 이유만 있음")
        return .model(prepared)
    },
    "studio-consent-post-ok.json": .plugin {
        .model(try await $0.studioConsent())
    },
    "studio-consent-post-passkey.json": .plugin {
        let ticket = try await $0.studioConsent()
        #expect(ticket.devices.map(\.kind) == ["mac", "passkey"], "consent-passkey: 두 기기")
        #expect(ticket.devices.map(\.credentialID) == [nil, "Y3JlZF9leGFtcGxlXzE"], "consent-passkey: 열쇠 번호")
        #expect(ticket.devices.map(\.origin) == [nil, "https://hejo.example.com"], "consent-passkey: 주소")
        return .model(ticket)
    },
    "studio-consent-post-error.json": .plugin(.studioUnavailable) {
        .model(try await $0.studioConsent())
    },
    "studio-approvals-post-ok.json": .plugin {
        let result = try await $0.approveStudioPush(approvalID: "apr_example_1", consent: sampleConsent)
        #expect(result.push.isPushed && result.job.completed && result.job.pushed, "approvals-ok: 완료")
        return .model(result)
    },
    // passkey의 서명(여섯 키)은 웹앱만 보내므로 타입 있는 인자로 만들 수 없다. 응답은 맥의 승인과 같은 형식이다.
    "studio-approvals-post-said.json": .plugin {
        let result = try await $0.core.sendJSON(StudioDevPushResult.self, method: "POST", path: "/studio/approvals", body: JSONValue.object([
            "approval_id": .string("apr_example_1"), "message_id": .string("msg_example_40"), "consent": .object([
                "device": .string(String(repeating: "c", count: 64)), "nonce": .string(String(repeating: "e", count: 64)),
                "expires": .number(1_767_225_660), "signature": .string("MEUCIQDexampleSignature=="),
                "authenticator_data": .string("YXV0aF9leGFtcGxl"), "client_data": .string("Y2xpZW50X2V4YW1wbGU=")])]))
        #expect(result.push.isPushed && result.job.completed && result.job.pushed, "approvals-said: 완료")
        return .model(result)
    },
    "studio-approvals-post-unknown.json": .plugin {
        let result = try await $0.approveStudioPush(approvalID: "apr_example_1", consent: sampleConsent)
        #expect(!result.push.isPushed && !result.job.completed && !result.job.pushed, "approvals-unknown: 결과를 모름")
        return .model(result)
    },
    "studio-approvals-post-unsigned.json": .plugin(.forbidden) {
        .model(try await $0.approveStudioPush(approvalID: "apr_example_1", consent: sampleConsent))
    },
    "studio-approvals-post-stale.json": .plugin(.conflict(.other)) {
        .model(try await $0.approveStudioPush(approvalID: "apr_example_1", consent: sampleConsent))
    },
    "studio-approvals-post-error.json": .plugin(.studioUnavailable) {
        .model(try await $0.approveStudioPush(approvalID: "apr_example_1", consent: sampleConsent))
    },
    "studio-defaults-get-ok.json": .plugin {
        let defaults = try await $0.studioDefaults()
        #expect(defaults == sampleDefaults, "defaults-get: 다섯 항목과 revision")
        return .model(defaults)
    },
    "studio-defaults-get-choices.json": .plugin {
        let defaults = try await $0.studioDefaults(choices: true)
        #expect(defaults.values == sampleDefaults.values && defaults.choices?.map(\.provider) == ["claude", "codex"])
        #expect(defaults.choices?.first?.models.first?.thinking.map(\.id) == ["medium", "high"] && defaults.choices?.first?.error == nil)
        #expect(defaults.choices?.last?.models == [] && defaults.choices?.last?.error?.isEmpty == false)
        return .model(defaults)
    },
    "studio-defaults-get-error.json": .plugin(.studioUnavailable) {
        .model(try await $0.studioDefaults())
    },
    "studio-defaults-put-ok.json": .plugin {
        var values = sampleDefaults.values
        values.implement = StudioDevWorker(provider: "claude", model: "model-example", thinking: "high")
        let changed = try await $0.changeStudioDefaults(from: sampleDefaults, to: values)
        #expect(changed == StudioDevDefaults(values: values, revision: 1), "defaults-put: 새 전체 값")
        return .model(changed)
    },
    "studio-defaults-put-invalid.json": .plugin(.invalidRequest) {
        var values = sampleDefaults.values
        values.plan = StudioDevDefaults.Plan(model: "model-missing", thinking: "high")
        return .model(try await $0.changeStudioDefaults(from: sampleDefaults, to: values))
    },
    "studio-defaults-put-conflict.json": .plugin(.code(409, "conflict")) {
        var values = sampleDefaults.values
        values.method = "solo"
        return .model(try await $0.changeStudioDefaults(from: sampleDefaults, to: values))
    },
    "studio-packages-get-ok.json": .plugin {
        .model(PackageItems(items: try await $0.studioPackages()))
    },
    "studio-packages-get-error.json": .plugin(.studioUnavailable) {
        .model(PackageItems(items: try await $0.studioPackages()))
    },
    "studio-packages-post-ok.json": .plugin {
        .model(PackageItems(items: try await $0.registerStudioPackage(samplePackage)))
    },
    "studio-packages-post-error.json": .plugin(.studioUnavailable) {
        .model(PackageItems(items: try await $0.registerStudioPackage(samplePackage)))
    },
    "studio-grants-get-ok.json": .plugin {
        .model(try await $0.studioGrants(profile: "atlas"))
    },
    "studio-grants-get-error.json": .plugin(.studioUnavailable) {
        .model(try await $0.studioGrants(profile: "atlas"))
    },
    "studio-grants-put-ok.json": .plugin {
        .model(try await $0.changeStudioGrant(profile: "atlas", package: samplePackage, action: "grant", revision: 0,
                                              consent: sampleConsent))
    },
    "studio-grants-put-error.json": .plugin(.studioUnavailable) {
        .model(try await $0.changeStudioGrant(profile: "atlas", package: samplePackage, action: "grant", revision: 0,
                                              consent: sampleConsent))
    },
    "studio-connections-get-ok.json": .plugin {
        .model(try await $0.studioConnections(profile: "atlas"))
    },
    "studio-connections-get-error.json": .plugin(.studioUnavailable) {
        .model(try await $0.studioConnections(profile: "atlas"))
    },
    "studio-connections-put-ok.json": .plugin {
        .model(try await $0.changeStudioConnection(profile: "atlas", service: "reports", scopes: ["read"], revision: 0,
                                                   consent: sampleConsent))
    },
    "studio-connections-put-error.json": .plugin(.studioUnavailable) {
        .model(try await $0.changeStudioConnection(profile: "atlas", service: "reports", scopes: ["read"], revision: 0,
                                                   consent: sampleConsent))
    },
    "studio-connections-delete-ok.json": .plugin {
        .model(try await $0.changeStudioConnection(profile: "atlas", service: "reports", scopes: nil, revision: 1,
                                                   consent: sampleConsent))
    },
    "studio-connections-delete-error.json": .plugin(.studioUnavailable) {
        .model(try await $0.changeStudioConnection(profile: "atlas", service: "reports", scopes: nil, revision: 1,
                                                   consent: sampleConsent))
    },
    "agent-toolset-put-ok.json": .plugin {
        .model(try await $0.setToolset(profile: "atlas", name: "browser", enabled: false))
    },
    "agent-toolset-put-invalid.json": .plugin(.invalidValue) {
        .model(try await $0.setToolset(profile: "atlas", name: "no-such-toolset", enabled: true))
    },
    "agent-toolset-put-head-tool-required.json": .plugin(.code(409, "head_tool_required")) {
        .model(try await $0.setToolset(profile: "default", name: "hejo_head", enabled: false))
    },
    "agent-skill-put-ok.json": .plugin {
        .model(try await $0.setSkill(profile: "atlas", name: "code-review", enabled: true))
    },
    "agent-skill-put-not-found.json": .plugin(.notFound(.profile)) {
        .model(try await $0.setSkill(profile: "ghost", name: "code-review", enabled: true))
    },
    "workspace-settings-get-ok.json": .plugin { .model(try await $0.workspaceSettings()) },
    "workspace-settings-get-db-unavailable.json": .plugin(.databaseUnavailable) {
        .model(try await $0.workspaceSettings())
    },
    "machines-ok.json": .plugin {
        let list = try await $0.machines()
        #expect(list.items.map(\.reachable) == [true, nil], "machines-ok: 확인하지 못한 컴퓨터는 null")
        return .model(list)
    },
    "machines-db-unavailable.json": .plugin(.databaseUnavailable) { .model(try await $0.machines()) },
    "workspace-settings-put-ok.json": .plugin { .model(try await $0.updateWorkspaceSettings(root: "~/Projects")) },
    "workspace-settings-put-format-guide.json": .plugin { .model(try await $0.updateFormatGuide(false)) },
    // 불리언이 아닌 값은 타입 있는 인자로는 만들 수 없어 내부 원시 호출로 보낸다(예시 본문 {"format_guide": "no"}).
    "workspace-settings-put-format-guide-invalid.json": .plugin(.invalidValue) {
        _ = try await $0.core.execute(
            method: "PUT", path: "/settings", body: try exampleBody("workspace-settings-put-format-guide-invalid.json"))
        return .verified
    },
    "workspace-settings-put-invalid.json": .plugin(.invalidWorkspace) {
        .model(try await $0.updateWorkspaceSettings(root: "/var/lib/projects"))
    },
    "topics-unarchive-ok.json": .plugin { .model(try await $0.unarchiveTopic(id: "topic_example_2")) },
    "topics-unarchive-not-found.json": .plugin(.notFound(.topic)) {
        .model(try await $0.unarchiveTopic(id: "topic_missing"))
    },

    "pending-list-ok.json": .plugin { .model(try await $0.pending()) },
    // 허용되지 않은 kind는 타입 있는 인자로는 만들 수 없어 내부 원시 호출로 보낸다.
    "pending-list-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(method: "GET", path: "/pending", query: [("kind", "other")])
        return .verified
    },
    // REQ-HV15-09: Hermes가 한 번만 허락하게 한 요청은 choices가 두 개다(앱·펫은 이 목록의 버튼만 보인다).
    "pending-list-once-only.json": .plugin {
        let list = try await $0.pending(kind: .approval)
        guard case .approval(let item)? = list.items.first else { Issue.record("허락 항목이 없다"); return .model(list) }
        #expect(item.choices == [.allowOnce, .deny], "pending-list-once-only: 선택지 두 개")
        return .model(list)
    },
    // V7.7: 헤드가 넘긴 글에서 생긴 대기에는 원래 주제가 붙는다.
    "pending-list-origin.json": .plugin {
        let list = try await $0.pending()
        #expect(list.items.first?.origin == PendingOrigin(
            topicID: "topic_example_20", projectID: "proj_example_head", messageID: "msg_example_40"), "pending-list-origin: 원래 주제")
        #expect(PendingBoard(list: list).items(forTopic: "topic_example_20").count == 1, "원래 주제에서도 보인다")
        return .model(list)
    },
    // 6절 직원 단위 허용: 신뢰하지 않는 연결 서버의 도구 요청에만 서버와 도구 이름이 붙는다.
    "pending-list-agent-grant.json": .plugin {
        let list = try await $0.pending(topicID: "topic_example_1", kind: .approval)
        guard case .approval(let item)? = list.items.first else { Issue.record("허락 항목이 없다"); return .model(list) }
        #expect(item.agentGrant == AgentGrantOffer(server: "example-notes", tool: "delete_page"), "직원 단위로 허용할 도구")
        return .model(list)
    },
    "pending-respond-agent-ok.json": .plugin {
        .model(try await $0.respond(pendingID: "pnd_example_1", choice: .allowAlwaysTopic, scope: .agent))
    },
    "pending-respond-agent-not-offered.json": .plugin(.invalidRequest) {
        .model(try await $0.respond(pendingID: "pnd_example_1", choice: .allowAlwaysTopic, scope: .agent))
    },
    "pending-respond-always-not-offered.json": .plugin(.invalidRequest) {
        .model(try await $0.respond(pendingID: "pnd_example_1", choice: .allowAlwaysTopic))
    },
    "pending-respond-approval-ok.json": .plugin {
        .model(try await $0.respond(pendingID: "pnd_example_1", choice: .allowOnce))
    },
    "pending-respond-question-ok.json": .plugin {
        .model(try await $0.respond(pendingID: "pnd_example_2", answers: ["q1": "월별"]))
    },
    "pending-respond-already-resolved.json": .plugin(.conflict(.alreadyResolved)) {
        .model(try await $0.respond(pendingID: "pnd_example_3", choice: .deny))
    },
    "pending-respond-not-found.json": .plugin(.notFound(.pending)) {
        .model(try await $0.respond(pendingID: "pnd_missing", choice: .deny))
    },
    "pending-respond-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(
            method: "POST", path: "/pending/pnd_example_1/respond", body: raw(["choice": .string("maybe")]))
        return .verified
    },

    "settings-get-ok.json": .plugin { .model(try await $0.settings(topicID: "topic_example_1", profile: "atlas")) },
    "settings-get-topic-not-found.json": .plugin(.notFound(.topic)) {
        .model(try await $0.settings(topicID: "topic_missing", profile: "atlas"))
    },
    "settings-put-ok.json": .plugin {
        .model(try await $0.updateSettings(
            topicID: "topic_example_1", profile: "atlas", update: SettingsUpdate(reasoning: .max, permission: .bypass)))
    },
    // [미확인] U5: 명시적 null(프로필 기본으로 되돌림). 요청 본문이 {"model": null, "reasoning": null}로 나가야 한다.
    "settings-put-reset.json": .plugin {
        .model(try await $0.updateSettings(
            topicID: "topic_example_1", profile: "atlas", update: SettingsUpdate(clearModel: true, clearReasoning: true)))
    },
    // [미확인] U1: 유효한 값이지만 Hermes가 지원하지 않아 저장만 되고 applied == false.
    "settings-put-unsupported.json": .plugin {
        .model(try await $0.updateSettings(
            topicID: "topic_example_1", profile: "atlas", update: SettingsUpdate(permission: .plan)))
    },
    "settings-put-invalid-value.json": .plugin(.invalidValue) {
        _ = try await $0.core.execute(
            method: "PUT", path: "/topics/topic_example_1/agents/atlas/settings",
            body: raw(["reasoning": .string("Extreme")]))
        return .verified
    },
    "settings-put-unsupported-field.json": .plugin(.unsupportedSetting) {
        _ = try await $0.core.execute(
            method: "PUT", path: "/topics/topic_example_1/agents/atlas/settings",
            body: raw(["temperature": .number(0.2)]))
        return .verified
    },

    "models-ok.json": .plugin { .model(try await $0.models(agent: "atlas")) },
    "models-agent-not-found.json": .plugin(.notFound(.profile)) { .model(try await $0.models(agent: "ghost")) },
    "models-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(method: "GET", path: "/models")
        return .verified
    },
    "context-ok.json": .plugin { .model(try await $0.context(topicID: "topic_example_1", profile: "atlas")) },
    "context-unknown.json": .plugin { .model(try await $0.context(topicID: "topic_example_1", profile: "mira")) },
    "context-not-a-member.json": .plugin(.notAMember) {
        .model(try await $0.context(topicID: "topic_example_1", profile: "ghost"))
    },

    "hire-templates-ok.json": .plugin { .model(try await $0.hireTemplates()) },
    "hire-templates-hermes-unavailable.json": .plugin(.hermesUnavailable) { .model(try await $0.hireTemplates()) },
    "hire-ok.json": .plugin {
        .model(try await $0.hire(
            template: "developer", name: "atlas2", displayName: "Atlas2", projectID: "proj_example_1"))
    },
    "hire-profile-exists.json": .plugin(.conflict(.profileExists)) {
        .model(try await $0.hire(template: "developer", name: "atlas"))
    },
    "hire-template-not-found.json": .plugin(.notFound(.template)) {
        .model(try await $0.hire(template: "pilot", name: "pilot1"))
    },
    "hire-invalid-name.json": .plugin(.invalidRequest) {
        .model(try await $0.hire(template: "developer", name: "Atlas Two"))
    },
    // V7.5 고용 템플릿(새 직원의 복제 원본 프로필). 새 409 코드는 `.conflict(.other, _)`에 코드 그대로 남는다.
    "hire-template-missing.json": .plugin(.code(409, "hire_template_missing")) {
        .model(try await $0.hire(template: "writer", name: "luna"))
    },
    "hire-template-get-ok.json": .plugin {
        let template = try await $0.hireTemplateProfile()
        #expect(template.isAssigned && template.profile == "blank", "hire-template-get-ok: 지정된 고용 템플릿")
        return .model(template)
    },
    "hire-template-get-db-unavailable.json": .plugin(.databaseUnavailable) { .model(try await $0.hireTemplateProfile()) },
    "hire-template-put-ok.json": .plugin { .model(try await $0.setHireTemplateProfile("blank")) },
    "hire-template-put-clear.json": .plugin {
        let template = try await $0.setHireTemplateProfile("")
        #expect(!template.isAssigned, "hire-template-put-clear: 해제")
        return .model(template)
    },
    "hire-template-put-profile-not-found.json": .plugin(.notFound(.profile)) {
        .model(try await $0.setHireTemplateProfile("ghost"))
    },
    "hire-template-put-role-conflict.json": .plugin(.code(409, "role_conflict")) {
        .model(try await $0.setHireTemplateProfile("atlas"))
    },

    "head-recall-status.json": .plugin { .model(try await $0.recall(RecallRequest(op: "status"))) },
    "head-recall-ingest.json": .plugin { client in
        let sample = #"[{"uuid":"c","chat_messages":[{"uuid":"m","sender":"human","content":[{"type":"text","text":"example"},{"type":"text","text":" "},{"type":"image"}]}]},{"uuid":"d","chat_messages":[]}]"#
        return .model(try await client.recall(RecallRequest(
            op: "ingest", revision: 1, source: "first", device: "local", format: "json",
            data: Data(sample.utf8).base64EncodedString(), confirmed: true)))
    },
    "head-recall-invalid.json": .plugin(.invalidRequest) { .model(try await $0.recall(RecallRequest(op: "unknown"))) },
    "head-claude-memory-get-ok.json": .plugin { .model(try await $0.claudeMemorySettings()) },
    "head-claude-memory-get-empty.json": .plugin { .model(try await $0.claudeMemorySettings()) },
    "head-claude-memory-get-db-unavailable.json": .plugin(.databaseUnavailable) {
        .model(try await $0.claudeMemorySettings())
    },
    "head-claude-memory-put-ok.json": .plugin {
        .model(try await $0.saveClaudeMemorySettings(revision: 0, folders: [sampleSelection]))
    },
    "head-claude-memory-put-revision-conflict.json": .plugin(.code(409, "revision_conflict")) {
        .model(try await $0.saveClaudeMemorySettings(revision: 0, folders: [sampleSelection]))
    },
    "head-claude-memory-put-invalid.json": .plugin(.code(400, "invalid")) {
        .model(try await $0.saveClaudeMemorySettings(revision: 0, folders: [.init(path: "relative", enabled: true)]))
    },
    "head-claude-memory-discover-ok.json": .plugin {
        .model(CandidateBox(candidates: try await $0.discoverClaudeMemory(root: "/example/.claude")))
    },
    "head-claude-memory-discover-invalid.json": .plugin(.code(400, "invalid")) {
        .model(CandidateBox(candidates: try await $0.discoverClaudeMemory(root: "relative")))
    },
    "head-claude-memory-items-list-ok.json": .plugin { .model(try await $0.claudeMemoryItems()) },
    "head-claude-memory-items-list-invalid-cursor.json": .plugin(.invalidCursor) {
        .model(try await $0.claudeMemoryItems(cursor: "x"))
    },
    "head-claude-memory-item-get-ok.json": .plugin { .model(try await $0.claudeMemoryItem(id: "cm_2ddb48215e62")) },
    "head-claude-memory-item-get-not-found.json": .plugin(.code(404, "not_found")) {
        .model(try await $0.claudeMemoryItem(id: "cm_2ddb48215e62"))
    },
    // V7.5 헤드 지정.
    "head-get-ok.json": .plugin {
        let head = try await $0.head()
        #expect(head.isAssigned && head.profile == "default" && head.memoryProfile.isEmpty && head.revision == 3 && head.tool == "ready")
        #expect(head.memory.items == 42 && head.memory.queued == 1 && !head.memory.paused && head.memory.pauseReason == nil)
        #expect(head.projectID == "proj_example_head", "head-get-ok: 관제실 id(V7.6)")
        return .model(head)
    },
    "head-get-unassigned.json": .plugin {
        let head = try await $0.head()
        #expect(!head.isAssigned && head.revision == 0 && head.memory.lastSummaryAt == nil && head.projectID == nil, "head-get-unassigned: 미지정")
        return .model(head)
    },
    "head-get-db-unavailable.json": .plugin(.databaseUnavailable) { .model(try await $0.head()) },
    // `memoryProfile`이 nil이면 본문에 키가 없다(지금 값 유지).
    "head-put-ok.json": .plugin { .model(try await $0.setHead(profile: "default", revision: 2)) },
    "head-put-memory-profile.json": .plugin {
        .model(try await $0.setHead(profile: "default", revision: 3, memoryProfile: "scribe"))
    },
    "head-put-clear.json": .plugin {
        let head = try await $0.setHead(profile: "", revision: 4, memoryProfile: "")
        #expect(!head.isAssigned && head.revision == 5 && head.memory.items == 42, "head-put-clear: 해제해도 기억은 그대로")
        return .model(head)
    },
    "head-put-profile-not-found.json": .plugin(.notFound(.profile)) {
        .model(try await $0.setHead(profile: "ghost", revision: 3))
    },
    "head-put-revision-conflict.json": .plugin(.code(409, "revision_conflict")) {
        .model(try await $0.setHead(profile: "atlas", revision: 1))
    },
    "head-put-role-conflict.json": .plugin(.code(409, "role_conflict")) {
        .model(try await $0.setHead(profile: "blank", revision: 3))
    },
    // `revision`이 빠진 본문은 타입 있는 인자로 만들 수 없어 예시 본문 그대로 보낸다.
    "head-put-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(method: "PUT", path: "/head", body: try exampleBody("head-put-invalid.json"))
        return .verified
    },

    // V7.8 먼저 말 걸기 설정. nil인 값은 본문에 키가 없다(지금 값 유지).
    "head-proactive-get-ok.json": .plugin {
        let settings = try await $0.headProactive()
        #expect(settings.revision == 0 && settings.enabled && settings.dailyLimit == 3 && settings.hold == nil && !settings.isHeld,
                "head-proactive-get-ok: 기본값")
        return .model(settings)
    },
    "head-proactive-get-db-unavailable.json": .plugin(.databaseUnavailable) { .model(try await $0.headProactive()) },
    "head-voice-get-ok.json": .plugin {
        let voice = try await $0.headVoice()
        #expect(!voice.ready && voice.auth == "auto" && voice.model == nil, "head-voice-get-ok: 켜지 않은 상태")
        return .model(voice)
    },
    "head-voice-get-not-assigned.json": .plugin(.code(409, "head_not_assigned")) { .model(try await $0.headVoice()) },
    "head-voice-put-ok.json": .plugin {
        let voice = try await $0.setHeadVoice(HeadVoiceChange(
            model: .set(ModelRef(provider: "example-provider", id: "model-example-fast")), voice: "maple",
            instructions: "편하고 짧게 말해 주세요."))
        #expect(voice.ready && voice.restorable, "head-voice-put-ok")
        return .model(voice)
    },
    "head-voice-put-invalid.json": .plugin(.invalidRequest) { .model(try await $0.setHeadVoice(HeadVoiceChange(voice: "unknown"))) },
    "head-voice-delete-ok.json": .plugin { .model(try await $0.resetHeadVoice()) },
    "head-voice-delete-db-unavailable.json": .plugin(.databaseUnavailable) { .model(try await $0.resetHeadVoice()) },
    "messages-send-voice.json": .plugin {
        let sent = try await $0.sendMessage(
            topicID: "topic_example_voice", text: "오늘 뭐부터 하면 좋을까?", to: ["default"], clientMessageID: "voice-example-1",
            voice: VoiceSend(route: .fast, context: "사용자: 좋은 아침\n음성: 좋은 아침이에요."))
        #expect(sent.message.voice?.route == .fast, "messages-send-voice")
        return .model(sent)
    },
    "messages-send-voice-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.sendMessage(topicID: "topic_example_1", text: "안녕", voice: VoiceSend(route: .fast)))
    },
    "messages-send-voice-artifact-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.sendMessage(
            topicID: "topic_example_voice", text: "이 부분을 더 짧게 써줘", to: ["default"], voice: VoiceSend(route: .fast),
            artifactContext: .revise(artifactID: "art_example_v1", version: 1, quote: nil)))
    },
    "head-proactive-put-ok.json": .plugin {
        let settings = try await $0.updateHeadProactive(revision: 0, dailyLimit: 5, quietStart: "23:00", quietEnd: "07:30")
        #expect(settings.revision == 1 && settings.quietStart == "23:00" && settings.quietEnd == "07:30", "head-proactive-put-ok")
        return .model(settings)
    },
    "head-proactive-put-conflict.json": .plugin(.code(409, "revision_conflict")) {
        .model(try await $0.updateHeadProactive(revision: 0, enabled: false))
    },
    "head-proactive-put-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.updateHeadProactive(revision: 0, dailyLimit: 21))
    },

    // 헤드가 바꾸는 설정과 맥 앱 설정.
    "head-setting-card-apply-ok.json": .plugin {
        let result = try await $0.answerSettingCard(id: "scd_example_1", action: .apply, only: ["set_example_3"])
        #expect(result.changes.map(\.state) == [.applied, .denied] && result.topic?.id == "topic_example_40")
        return .model(result)
    },
    "head-setting-card-deny-ok.json": .plugin { .model(try await $0.answerSettingCard(id: "scd_example_1", action: .deny)) },
    "head-setting-card-not-found.json": .plugin(.code(404, "setting_not_found")) {
        .model(try await $0.answerSettingCard(id: "scd_example_9", action: .apply))
    },
    "head-setting-card-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.answerSettingCard(id: "scd_example_1", action: .apply, only: ["set_example_9"]))
    },
    "head-setting-change-undo-ok.json": .plugin {
        let result = try await $0.undoSettingChange(id: "set_example_1")
        #expect(result.changes.map(\.state) == [.undone] && result.changes.allSatisfy { !$0.canUndo })
        return .model(result)
    },
    "head-setting-change-not-found.json": .plugin(.code(404, "setting_not_found")) {
        .model(try await $0.undoSettingChange(id: "set_example_9"))
    },
    "head-setting-change-conflict.json": .plugin(.code(409, "setting_conflict")) {
        .model(try await $0.undoSettingChange(id: "set_example_3"))
    },
    // 헤드가 보낼 문자의 확인 카드.
    "head-sms-card-send-ok.json": .plugin {
        let result = try await $0.answerSmsCard(id: "smc_example_1", action: .send)
        #expect(result.card.state == .sent && result.topic?.id == "topic_example_40")
        return .model(result)
    },
    "head-sms-card-deny-ok.json": .plugin {
        let result = try await $0.answerSmsCard(id: "smc_example_1", action: .deny)
        #expect(result.card.state == .denied)
        return .model(result)
    },
    "head-sms-card-not-found.json": .plugin(.code(404, "sms_card_not_found")) {
        .model(try await $0.answerSmsCard(id: "smc_example_9", action: .send))
    },
    // 모르는 action은 `SmsCardAction`으로 만들 수 없어 원시 호출로 보낸다.
    "head-sms-card-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(
            method: "POST", path: "/head/sms-cards/smc_example_1", body: try exampleBody("head-sms-card-invalid.json"))
        return .verified
    },
    "app-settings-get-ok.json": .plugin {
        let settings = try await $0.appSettings(deviceID: "mac-example-1")
        #expect(settings.values == ["app.theme": .init(value: .string("dark"), revision: 1)] && settings.open == nil)
        return .model(settings)
    },
    "app-settings-get-invalid.json": .plugin(.invalidRequest) { .model(try await $0.appSettings(deviceID: "")) },
    "app-settings-put-ok.json": .plugin {
        .model(try await $0.reportAppSettings(AppSettingsReport(
            deviceID: "mac-example-1", activeAt: "2026-01-02T11:05:00Z", seenRevision: 1,
            values: ["app.theme": .string("dark"), "app.pet_size": .number(100)],
            results: [.init(key: "app.theme", revision: 1, ok: true)])))
    },
    "app-settings-put-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.reportAppSettings(AppSettingsReport(
            deviceID: "", activeAt: "2026-01-02T11:05:00Z", seenRevision: 1, values: [:])))
    },

    // V7.5 헤드 관리 범위.
    "head-scope-get-ok.json": .plugin {
        let agents = try await $0.headScope()
        #expect(agents.map(\.profile) == ["default", "atlas", "mira", "nova"], "head-scope-get-ok: 직원 목록 순서")
        let heads = agents.filter { $0.head }.map(\.profile)
        let unmanaged = agents.filter { !$0.managed }.map(\.profile)
        #expect(heads == ["default"] && unmanaged == ["mira"], "head-scope-get-ok: 헤드와 관리 끈 직원")
        return .model(HeadScopeList(agents: agents))
    },
    "head-scope-get-hermes-unavailable.json": .plugin(.hermesUnavailable) {
        .model(HeadScopeList(agents: try await $0.headScope()))
    },
    "head-scope-put-ok.json": .plugin { .model(try await $0.setHeadScope(profile: "mira", managed: false)) },
    "head-scope-put-head-conflict.json": .plugin(.code(409, "head_scope_conflict")) {
        .model(try await $0.setHeadScope(profile: "default", managed: false))
    },
    "head-scope-put-profile-not-found.json": .plugin(.notFound(.profile)) {
        .model(try await $0.setHeadScope(profile: "ghost", managed: true))
    },

    // V7.5 헤드 기억.
    "head-memory-list-ok.json": .plugin {
        let list = try await $0.headMemories(limit: 2)
        #expect(list.items.map(\.id) == ["mem_example_1", "mem_example_2"] && list.total == 42, "head-memory-list-ok: 첫 쪽")
        #expect(list.items.allSatisfy { $0.isCurrent })
        return .model(list)
    },
    "head-memory-list-search.json": .plugin {
        let list = try await $0.headMemories(query: "정산", status: "all")
        #expect(list.items.map(\.status) == ["active", "superseded"] && list.items.allSatisfy { $0.sensitive }, "head-memory-list-search")
        #expect(list.items[1].validTo != nil && list.items[1].supersededBy == nil, "head-memory-list-search: 닫힌 남은 일")
        return .model(list)
    },
    "head-memory-list-invalid.json": .plugin(.invalidRequest) { .model(try await $0.headMemories(status: "removed")) },
    "head-memory-get-ok.json": .plugin {
        let detail = try await $0.headMemory(id: "mem_example_1")
        #expect(detail.memory.kind == "topic_summary" && detail.sources.first?.profiles == ["atlas", "mira"])
        #expect(detail.links.map(\.relation) == ["related"] && detail.history.map(\.version) == [1, 2, 3], "head-memory-get-ok: 이력 3판")
        return .model(detail)
    },
    "head-memory-get-not-found.json": .plugin(.code(404, "memory_not_found")) {
        .model(try await $0.headMemory(id: "mem_example_404"))
    },
    "head-memory-patch-ok.json": .plugin {
        let detail = try await $0.updateHeadMemory(
            id: "mem_example_2", line: "랜딩 페이지는 2단 레이아웃, 모바일은 1단", keywords: ["랜딩", "레이아웃", "2단", "모바일", "1단"])
        #expect(detail.memory.userConfirmed && detail.memory.version == 2 && detail.history.map(\.reason) == ["user_edit"])
        return .model(detail)
    },
    // 고칠 수 없는 필드는 타입 있는 인자로 만들 수 없어 예시 본문 그대로 보낸다(422 invalid_memory).
    "head-memory-patch-invalid.json": .plugin(.code(422, "invalid_memory")) {
        _ = try await $0.core.execute(
            method: "PATCH", path: "/head/memory/mem_example_2", body: try exampleBody("head-memory-patch-invalid.json"))
        return .verified
    },
    "head-memory-patch-not-found.json": .plugin(.code(404, "memory_not_found")) {
        .model(try await $0.updateHeadMemory(id: "mem_example_404", body: "고친 본문"))
    },
    // V7.8 능동 헤드: 기록 종류와 다시 볼 날짜.
    "head-memory-list-record.json": .plugin {
        let list = try await $0.headMemories(kind: "record", limit: 2)
        #expect(list.items.map(\.kind) == ["record"] && list.total == 1, "head-memory-list-record: 기록 한 건")
        #expect(list.items[0].remindAt == nil && !list.items[0].userConfirmed, "head-memory-list-record: 날짜 없는 자동 기록")
        return .model(list)
    },
    // 날짜만 정한다: 본문에는 `remind_at` 키 하나만 실리고 `version`은 그대로다.
    "head-memory-patch-remind.json": .plugin {
        let detail = try await $0.updateHeadMemory(id: "mem_example_2", remindAt: .some("2026-01-09T00:00:00Z"))
        #expect(detail.memory.remindAt == "2026-01-09T00:00:00Z" && detail.memory.userConfirmed && detail.memory.version == 2,
                "head-memory-patch-remind")
        return .model(detail)
    },
    "head-memory-delete-ok.json": .plugin { .model(try await $0.deleteHeadMemory(id: "mem_example_3")) },
    "head-memory-delete-not-found.json": .plugin(.code(404, "memory_not_found")) {
        .model(try await $0.deleteHeadMemory(id: "mem_example_404"))
    },
    "head-memory-rebuild-ok.json": .plugin {
        let job = try await $0.rebuildHeadMemory(scope: .all, requestID: "req_example_1")
        #expect(job.kind == "rebuild" && job.target == "all" && job.state == "queued", "head-memory-rebuild-ok: 202 접수")
        return .model(HeadRebuildResult(job: job))
    },
    "head-memory-rebuild-topic.json": .plugin {
        .model(HeadRebuildResult(job: try await $0.rebuildHeadMemory(scope: .topic("topic_example_5"), requestID: "req_example_2")))
    },
    "head-memory-rebuild-request-conflict.json": .plugin(.code(409, "request_conflict")) {
        .model(HeadRebuildResult(job: try await $0.rebuildHeadMemory(scope: .outdated, requestID: "req_example_1")))
    },
    "head-memory-rebuild-not-assigned.json": .plugin(.code(409, "head_not_assigned")) {
        .model(HeadRebuildResult(job: try await $0.rebuildHeadMemory(scope: .all, requestID: "req_example_3")))
    },
    "head-memory-rebuild-topic-not-found.json": .plugin(.notFound(.topic)) {
        .model(HeadRebuildResult(job: try await $0.rebuildHeadMemory(scope: .topic("topic_example_404"), requestID: "req_example_4")))
    },
    // dryRun이 nil이면 본문 `{}`.
    "head-consolidations-run-ok.json": .plugin {
        let report = try await $0.runHeadConsolidation()
        #expect(!report.dryRun && report.changes.map(\.action) == ["stale", "merge", "project_summary"])
        return .model(report)
    },
    "head-consolidations-dry-run.json": .plugin {
        let report = try await $0.runHeadConsolidation(dryRun: true)
        #expect(report.dryRun && report.changes.map(\.memoryID) == ["mem_example_4", nil], "dry-run: id 없는 변경은 nil")
        return .model(report)
    },
    // 불리언이 아닌 dry_run은 타입 있는 인자로 만들 수 없어 예시 본문 그대로 보낸다.
    "head-consolidations-run-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(
            method: "POST", path: "/head/memory/consolidations", body: try exampleBody("head-consolidations-run-invalid.json"))
        return .verified
    },
    "head-consolidations-revert-ok.json": .plugin { .model(try await $0.revertHeadConsolidation(runID: "c_example_1")) },
    "head-consolidations-revert-not-found.json": .plugin(.code(404, "consolidation_not_found")) {
        .model(try await $0.revertHeadConsolidation(runID: "c_example_404"))
    },

    // V7.4 금융 총괄 대화: 지정 명령 둘만 남고 옛 금융 채팅 명령은 400이다.
    "finance-chat-state-ok.json": .plugin {
        let response = try await $0.financeChat(.state)
        let state = try #require(response.chatState, "finance-chat-state-ok: chat_state 행 해석")
        #expect(state.profile.isEmpty && state.revision == "0" && state.projectID == "proj_example_fin" && state.tool == .ready)
        #expect(state.agents.map(\.profile) == ["nova"] && state.agents.map(\.name) == ["Nova"])
        return .model(response)
    },
    "finance-chat-assign-ok.json": .plugin { .model(try await $0.financeChat(.assign(revision: "0", profile: "nova"))) },
    // 없어진 명령은 타입 있는 인자로 만들 수 없어 예시의 필드를 그대로 보낸다.
    "finance-chat-removed.json": .plugin(.invalidRequest) {
        .model(try await $0.finance(["action": "chat_ask", "revision": "1", "request_id": "demo-1", "month": "2026-01", "text": "이번 달 현금흐름은?"]))
    },
    "finance-changes-ok.json": .plugin {
        let response = try await $0.finance(.changes)
        #expect(response.changes.map(\.id) == ["chg_example_2", "chg_example_1"], "finance-changes-ok: 새 것부터")
        #expect(response.changes.map(\.status) == [.undoable, .undone])
        return .model(response)
    },
    "finance-change-undo-ok.json": .plugin { .model(try await $0.finance(.changeUndo(id: "chg_example_2"))) },
    "finance-change-undo-invalid.json": .plugin(.invalidRequest) { .model(try await $0.finance(.changeUndo(id: "chg_example_0"))) },
    "projects-get-finance.json": .plugin {
        let project = try await $0.project(id: "proj_example_fin")
        #expect(project.kind == .finance, "projects-get-finance: kind")
        return .model(project)
    },
    "projects-delete-finance.json": .plugin(.invalidRequest) { .model(try await $0.deleteProject(id: "proj_example_fin")) },
    "projects-get-head.json": .plugin {
        let project = try await $0.project(id: "proj_example_head")
        #expect(project.kind == .head && project.kind.isBuiltIn && project.leadProfile == "default", "projects-get-head: kind(V7.6)")
        return .model(project)
    },
    "projects-delete-head.json": .plugin(.invalidRequest) { .model(try await $0.deleteProject(id: "proj_example_head")) },
    "messages-send-finance-context.json": .plugin {
        .model(try await $0.sendMessage(
            topicID: "topic_example_fin", text: "이 거래 분류가 맞아?",
            financeContext: FinanceContext(month: "2026-01", page: .ledger, focus: .init(kind: .transaction, id: "demo-1"))))
    },
    "messages-send-finance-context-invalid.json": .plugin(.invalidRequest) {
        .model(try await $0.sendMessage(
            topicID: "topic_example_1", text: "이번 달 어때?", financeContext: FinanceContext(month: "2026-01", page: .home)))
    },
    "finance-allocation-ok.json": .plugin { .model(try await $0.finance(["action":"allocation","month":"2026-01","salary":"3000000","allowance":"300000","living":"1000000","fixed":"700000","investment":"1000000"])) },
    "finance-questions-ok.json": .plugin { .model(try await $0.finance(["action":"question_count"])) },
    "finance-account-ok.json": .plugin { .model(try await $0.finance(["action":"account", "name":"생활비", "kind":"bank", "source":"가상은행", "opening":"120000", "opened_at":"2026-01-01T00:00:00+09:00"])) },
    "finance-ok.json": .plugin { .model(try await $0.finance(["action":"snapshot", "month":"2026-01"])) },
    "finance-income-invalid.json": .plugin(.invalidRequest) { .model(try await $0.finance(["action":"income","id":"demo-deposit","income_kind":"salary"])) },
    "finance-transfer-invalid.json": .plugin(.invalidRequest) { .model(try await $0.finance(.depositTransfer(id: "demo-deposit", account: "demo-bank"))) },
    "finance-invalid.json": .plugin(.invalidRequest) { .model(try await $0.finance(["action":"unknown"])) },
    "summary-ok.json": .plugin { .model(try await $0.summary(utcOffsetMinutes: 0)) },
    "summary-invalid-offset.json": .plugin(.invalidRequest) { .model(try await $0.summary(utcOffsetMinutes: 9999)) },

    // 스킬 장터(6절 **스킬 준비물과 쉬운 설명**): `SkillHubClient`가 플러그인으로 보내는 요청.
    "skills-requirements-ok.json": .hub(subsetOnly: false) {
        let requirements = try await $0.requirements(
            agent: "atlas",
            skillMD: "---\nname: gif-search\ndescription: Search GIFs.\nrequired_environment_variables:\n  - name: EXAMPLE_API_KEY\n    prompt: Example API key\n    help: https://example.com/keys\nprerequisites:\n  commands: [curl, jq]\n---\n\n# GIF Search\n")
        #expect(requirements.keys.first?.blocked == nil, "skills-requirements-ok: 막힌 이유가 없다")
        return .model(hubJSON(requirements))
    },
    "skills-requirements-empty.json": .hub(subsetOnly: false) {
        .model(hubJSON(try await $0.requirements(agent: "atlas", skillMD: "# Notes\n")))
    },
    // 글이 아닌 `skill_md`는 타입 있는 인자로 만들 수 없어 예시 본문 그대로 보낸다.
    "skills-requirements-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(
            method: "POST", path: "/skills/requirements", body: try exampleBody("skills-requirements-invalid.json"))
        return .verified
    },
    "skills-explain-ok.json": .hub {
        let reply = try await $0.explain(identifier: "skills-sh/example/skills/meeting-notes", name: "meeting-notes", generate: true)
        #expect(reply.explanation?.uses == ["회의가 끝나고 할 일을 모을 때"] && reply.reason == nil)
        return .model(try hubJSON(reply))
    },
    "skills-explain-cached.json": .hub {
        .model(try hubJSON(try await $0.explain(
            identifier: "skills-sh/example/skills/meeting-notes", name: "meeting-notes", generate: false)))
    },
    "skills-explain-not-public.json": .hub {
        let reply = try await $0.explain(identifier: "clawhub/meeting-notes", name: "meeting-notes", generate: true)
        #expect(reply.explanation == nil && reply.reason == .notPublic)
        return .model(try hubJSON(reply))
    },
    // `SkillHubClient.explain`에는 본문을 보낼 칸이 없다. 거절 예시는 본문을 그대로 보내 분류만 확인한다.
    "skills-explain-invalid.json": .plugin(.invalidRequest) {
        _ = try await $0.core.execute(
            method: "POST", path: "/skills/explain", body: try exampleBody("skills-explain-invalid.json"))
        return .verified
    },
    "skills-explain-failed.json": .hub(.hermesError) {
        .model(try hubJSON(try await $0.explain(
            identifier: "skills-sh/example/skills/meeting-notes", name: "meeting-notes", generate: true)))
    },

    // 스킬 장터(6절 **스킬 전체 목록과 한글 검색**). 앱이 모든 필드를 읽으므로 전체 일치로 견준다.
    "skills-catalog-browse.json": .hub(subsetOnly: false) {
        let page = try await $0.catalog(groups: [], source: nil, cursor: nil, limit: 2)
        #expect(page.state == .ready && page.match == nil && page.next == "cur_example_skills_2", "skills-catalog-browse")
        return .model(hubJSON(page))
    },
    "skills-catalog-search.json": .hub(subsetOnly: false) {
        let page = try await $0.catalog(groups: [["유튜브", "youtube"]], source: nil, cursor: nil, limit: 100)
        #expect(page.match == .all && page.next == nil, "skills-catalog-search")
        return .model(hubJSON(page))
    },
    "skills-catalog-preparing.json": .hub(subsetOnly: false) {
        let page = try await $0.catalog(groups: [], source: nil, cursor: nil, limit: 100)
        #expect(page == SkillCatalogPage(state: .preparing, refreshing: true), "skills-catalog-preparing")
        return .model(hubJSON(page))
    },
    "skills-catalog-invalid-cursor.json": .hub(.invalidCursor) {
        .model(hubJSON(try await $0.catalog(groups: [["youtube"]], source: nil, cursor: "cur_example_skills_2", limit: 100)))
    },
    "skills-catalog-invalid.json": .hub(.invalidRequest) {
        .model(hubJSON(try await $0.catalog(
            groups: [["video"], ["notes"], ["report"], ["trip"], ["music"], ["photo"], ["mail"]],
            source: nil, cursor: nil, limit: 100)))
    },
    "skills-terms-words.json": .hub(subsetOnly: false) {
        .model(hubJSON(try await $0.terms(query: "유튜브 관련된 스킬", generate: false)))
    },
    "skills-terms-saved.json": .hub(subsetOnly: false) {
        .model(hubJSON(try await $0.terms(query: "블렌더 강좌", generate: false)))
    },
    "skills-terms-partial.json": .hub(subsetOnly: false) {
        .model(hubJSON(try await $0.terms(query: "블렌더 강좌", generate: false)))
    },
    "skills-terms-ai.json": .hub(subsetOnly: false) {
        .model(hubJSON(try await $0.terms(query: "블렌더 강좌", generate: true)))
    },
    "skills-terms-failed.json": .hub(.hermesError) {
        .model(hubJSON(try await $0.terms(query: "블렌더 강좌", generate: true)))
    },
    "skills-terms-invalid.json": .hub(.invalidRequest) {
        .model(hubJSON(try await $0.terms(query: "  ", generate: false)))
    },

    // events: 열 때의 오류와 요청 모양. 본문(.sse)은 아래 SSEParser 시험이 따로 다룬다.
    "events-subscribe.json": .plugin {
        var received: [StreamedEvent] = []
        for try await event in try await $0.events(since: "a1b2-100") { received.append(event) }
        #expect(received.count == 11, "events-subscribe: 스트림에서 11종이 모두 나와야 한다")
        return .verified
    },
    "events-since-expired.json": .plugin(.cursorExpired(.retention)) {
        for try await _ in try await $0.events(since: "a1b2-1") {}
        return .verified
    },
    "events-since-invalid.json": .plugin(.invalidCursor) {
        for try await _ in try await $0.events(since: "oops") {}
        return .verified
    },
]

/// `hermes/` 안에서 HermesClient·PluginClient·SkillHubClient가 호출하는 예시(30개: 이 표 28(스킬 장터 14 포함) + 아래 특수 2).
let hermesCases: [String: ExampleCase] = [
    "status-ok.json": .hermes { .model(try await $0.status()) },
    "status-gated.json": .hermes {
        let status = try await $0.status()
        #expect(status.authRequired, "status-gated: auth_required가 참이면 게이트 로그인 모드")
        return .model(status)
    },
    "auth-providers-ok.json": .hermes { .model(["providers": try await $0.authProviders()]) },
    "auth-providers-none-503.json": .hermes(.noAuthProviders) { .model(["providers": try await $0.authProviders()]) },
    "auth-password-login-ok.json": .hermes {
        let result = try await $0.passwordLogin(provider: "example-password", username: "user@example.com", password: "pw_example_1")
        #expect(result.next == "/")
        #expect(
            result.credential == .sessionCookie("hermes_session_at=tok_example_1; hermes_session_provider=example-password"),
            "auth-password-login-ok: Set-Cookie 두 개가 Cookie 헤더 값으로 모여야 한다")
        return .verified
    },
    "auth-password-login-401.json": .hermes(.unauthorized) {
        _ = try await $0.passwordLogin(provider: "example-password", username: "user@example.com", password: "pw_wrong_1")
        return .verified
    },
    "auth-me-ok.json": .hermes { .model(try await $0.currentUser()) },
    "auth-me-gated-401.json": .hermes(.unauthorized) { .model(try await $0.currentUser()) },
    "profiles-list-ok.json": .hermes { .model(["profiles": try await $0.profiles()]) },
    "profiles-list-unauthorized-401.json": .hermes(.unauthorized) { .model(["profiles": try await $0.profiles()]) },
    // 통화 경로의 답은 판정 전 값이라 모델로 다시 내지 않는다(판정은 `VoiceClientTests`).
    "voice-live-status-ok.json": .hermes {
        let engine = try await $0.voiceLiveStatus(profile: "default").gptLive
        #expect(engine == .init(available: true, auth: "subscription"), "voice-live-status-ok")
        return .verified
    },
    "voice-live-session-ok.json": .hermes {
        let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n"
        let reply = try await $0.openVoiceLiveSession(profile: "default", sdp: sdp, history: [])
        #expect(reply.protocol == "frameless_bidi" && !reply.movedAccount && reply.transport?.sdp == sdp, "voice-live-session-ok")
        return .verified
    },
    "voice-live-session-quota-502.json": .hermes(.voiceQuota) {
        let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n"
        _ = try await $0.openVoiceLiveSession(profile: "default", sdp: sdp, history: [])
        return .verified
    },
    // 403은 HEJO 정상 경로에서 나오지 않는 분류용 예시다. 같은 전송·분류 계층에 예시 요청을 그대로 보낸다.
    "forbidden-403.json": .hermes(.forbidden) {
        _ = try await $0.core.execute(method: "GET", path: "/api/files/read", query: [("path", "/example/outside")])
        return .verified
    },

    // 스킬 장터(계약 1.1절의 선택 표면): `SkillHubClient`가 Hermes 표준 경로로 보내는 요청.
    "skills-official-ok.json": .hub {
        .model(JSONValue.object(["skills": .array(try await $0.officialSkills(profile: "atlas").map(hubJSON))]))
    },
    // 장터 경로가 없는 Hermes: `HejoError`가 아니라 `SkillHubError.marketUnavailable`로 구별된다.
    "skills-official-404.json": .hub(.answeredAsValue) {
        do {
            _ = try await $0.officialSkills(profile: "atlas")
        } catch SkillHubError.marketUnavailable {
            return .verified
        }
        throw HejoError.unexpected("skills-official-404: 장터 없음으로 구별되지 않았다")
    },
    "skills-sources-ok.json": .hub {
        let state = try await $0.sources(profile: "atlas")
        #expect(state.sources.map(\.searchable) == [true, false] && state.sources.map(\.rateLimited) == [false, false])
        return .model(JSONValue.object([
            "sources": .array(state.sources.map { .object(["id": .string($0.id), "label": .string($0.label), "searchable": .bool($0.searchable)]) }),
            "installed": .object(state.installed.mapValues { .object(["name": hubText($0.name)]) }),
        ]))
    },
    "skills-search-ok.json": .hub {
        let found = try await $0.search(query: "meeting", source: "all", profile: "atlas")
        return .model(JSONValue.object(["results": .array(found.results.map(hubJSON)), "timed_out": hubList(found.timedOut)]))
    },
    "skills-preview-ok.json": .hub { .model(hubJSON(try await $0.preview(identifier: "official/finance/stocks", profile: "atlas"))) },
    "skills-scan-ok.json": .hub {
        let scan = try await $0.scan(identifier: "official/finance/stocks", profile: "atlas")
        #expect(scan.isAllowed, "skills-scan-ok: policy allow만 설치할 수 있다")
        return .model(hubJSON(scan))
    },
    "skills-scan-blocked.json": .hub {
        let scan = try await $0.scan(identifier: "example/skills/inbox-helper", profile: "atlas")
        #expect(!scan.isAllowed, "skills-scan-blocked: policy block은 설치할 수 없다")
        return .model(hubJSON(scan))
    },
    "skills-install-ok.json": .hub {
        let action = try await $0.install(identifier: "official/finance/stocks", profile: "atlas")
        return .model(JSONValue.object(["name": .string(action.name), "pid": hubNumber(action.pid)]))
    },
    "skills-action-status-running.json": .hub {
        let status = try await $0.actionStatus(name: "skills-install-official-finance-stocks-0a1b2c3d")
        #expect(status.running && status.exitCode == nil)
        return .model(hubJSON(status))
    },
    "skills-action-status-done.json": .hub {
        let status = try await $0.actionStatus(name: "skills-install-official-finance-stocks-0a1b2c3d")
        #expect(!status.running && status.exitCode == 0)
        return .model(hubJSON(status))
    },
    "skills-list-ok.json": .hub {
        .model(JSONValue.array(try await $0.installedSkills(profile: "atlas").map {
            .object([
                "name": .string($0.name), "description": .string($0.description), "category": hubText($0.category),
                "locked": .bool($0.locked), "enabled": .bool($0.enabled), "provenance": .string($0.provenance),
            ])
        }))
    },
    // Hermes가 그 이름의 스킬이 없다고 확인한 404만 값(`nil`)으로 돌려준다.
    "skills-content-404.json": .hub(.answeredAsValue) {
        guard try await $0.content(name: "stocks", profile: "atlas") == nil else {
            throw HejoError.unexpected("skills-content-404: 없는 스킬인데 본문이 나왔다")
        }
        return .verified
    },
    "skills-env-ok.json": .hub {
        let keys = try await $0.keys(profile: "atlas")
        #expect(keys["EXAMPLE_API_KEY"]?.ownedByProvider == false, "skills-env-ok: 모델 제공자 소유가 아니다")
        return .model(JSONValue.object(keys.mapValues {
            .object([
                "is_set": .bool($0.isSet), "category": .string($0.category), "url": hubText($0.url),
                "channel_managed": .bool($0.channelManaged),
            ])
        }))
    },
    "skills-messaging-platforms-ok.json": .hub {
        let names = try await $0.messagingKeyNames(profile: "atlas")
        #expect(names == ["TELEGRAM_BOT_TOKEN"], "skills-messaging-platforms-ok: env_vars의 key만 읽는다")
        return .verified
    },
]

/// 플러그인 마운트가 꺼진 Hermes의 404는 PluginClient로 호출한다.
let hermesPluginNotEnabledCase = ExampleCase.plugin(.pluginNotEnabled) { .model(try await $0.health()) }

/// 계약 1.8절: 게이트 모드에서 만료된 세션 쿠키로 플러그인을 부르면 401(session_expired)이고 자격 문제(.unauthorized)로 구별된다.
let hermesGatedSessionExpiredCase = ExampleCase.plugin(.unauthorized) { .model(try await $0.health()) }

/// HermesClient가 부르지 않아 시험에서 이름으로 제외하는 `hermes/` 예시(37개): 모두 `ws-*`, 공유 게이트웨이 `hermes-gateway-v1` 프레임.
/// 플러그인(B)이 `HermesRunner`·`HermesAdmin` 뒤에서 쓰고 C는 부르지 않는다(계약 1.1·1.5절).
let excludedHermesExamples: Set<String> = [
    "ws-approval-respond-error.json", "ws-approval-respond.json", "ws-clarify-respond.json",
    "ws-client-capabilities.json", "ws-config-set-verbose.json", "ws-config-set-yolo.json",
    "ws-file-attach.json", "ws-gateway-ready.json", "ws-image-attach-bytes.json",
    "ws-model-options.json", "ws-profiles-configure.json", "ws-profiles-create-error.json",
    "ws-profiles-create.json", "ws-profiles-describe.json", "ws-profiles-list.json",
    "ws-projects-create.json", "ws-prompt-cancel.json", "ws-prompt-resolve-unknown.json", "ws-prompt-submit.json",
    "ws-push-approval-request.json",
    "ws-push-approval-settled.json", "ws-push-clarify-request.json", "ws-push-message-complete.json",
    "ws-push-message-delta.json", "ws-push-message-start.json", "ws-runtime-describe.json",
    "ws-session-create.json", "ws-session-events-since.json", "ws-session-interrupt.json",
    "ws-session-mutate-compress.json", "ws-session-mutate-conflict.json", "ws-session-mutate-model.json",
    "ws-session-mutate-reasoning.json", "ws-session-mutate-workspace.json", "ws-session-resume.json",
    "ws-session-steer.json", "ws-unknown-method.json",
]

/// 예약 예시. 요청과 결과의 대조는 `ScheduleLinkClientTests`(plugin)와 `ScheduleClientTests`(hermes)가 한다.
let schedulePluginExamples: Set<String> = [
    "choice-schedule-put.json",
    "schedules-cancel-not-found.json",
    "schedules-cancel-ok.json",
    "schedules-incident-ack-not-found.json",
    "schedules-incident-ack-ok.json",
    "schedules-incidents-ok.json",
    "schedules-incidents-profile-not-found.json",
    "schedules-list-db-unavailable.json",
    "schedules-list-ok.json",
    "schedules-notepad-hermes-error.json",
    "schedules-notepad-ok.json",
    "schedules-notepad-put-invalid.json",
    "schedules-notepad-put-ok.json",
    "schedules-put-ok.json",
    "schedules-put-signal-conflict.json",
    "schedules-resume-conflict.json",
    "schedules-resume-ok.json",
    "schedules-put-topic-archived.json",
    "schedules-rearm-conflict.json",
    "schedules-rearm-ok.json",
]
/// 개발실 예시(4개). 요청과 응답은 플러그인의 계약 예시 재생 시험이 대조한다.
let devHubPluginExamples: Set<String> = ["studio-jobs-post-hub-list.json", "studio-jobs-post-hub-message.json",
    "studio-jobs-post-hub-detail.json", "studio-jobs-post-hub-answer.json"]
let scheduleHermesExamples: Set<String> = [
    "cron-blueprints-ok.json",
    "cron-cancel-ok.json",
    "cron-create-invalid-400.json",
    "cron-create-ok.json",
    "cron-create-saved-424.json",
    "cron-delete-ok.json",
    "cron-job-gone-404.json",
    "cron-jobs-404.json",
    "cron-jobs-ok.json",
    "cron-resume-ok.json",
    "cron-run-answer-ok.json",
    "cron-runs-ok.json",
    "cron-targets-ok.json",
    "cron-trigger-busy-409.json",
    "cron-update-ok.json",
]

private struct ClassifyReply: Codable { let job: TopicGroupJob }

/// 이벤트 11종 표 밖의 같은 이벤트 변형 예시(events.sse에는 들어가지 않는다).
let eventVariantExampleFiles: [(event: String, file: String)] = [
    ("topic.updated", "event-topic-updated-choice.json"),
    ("topic.updated", "event-topic-updated-continuation.json"),
    ("topic.updated", "event-topic-updated-customer.json"),
    ("topic.updated", "event-topic-updated-dev.json"),
    ("topic.updated", "event-topic-updated-dev-done.json"),
    ("topic.updated", "event-topic-updated-waiting.json"),
    ("message.created", "event-message-created-card.json"),
    ("message.created", "event-message-created-choice.json"),
    ("message.created", "event-message-created-steer.json"),
    ("message.created", "event-message-created-schedule.json"),
    ("message.completed", "event-message-completed-search.json"),
    ("message.completed", "event-message-completed-choice.json"),
    ("message.completed", "event-message-completed-preludes.json"),
    ("approval.requested", "event-approval-requested-origin.json"),
]

/// 이벤트 11종의 계약 순서(11.2절 이벤트 표)와 단건 예시 파일.
let eventExampleFiles: [(event: String, file: String)] = [
    ("message.created", "event-message-created.json"),
    ("message.delta", "event-message-delta.json"),
    ("approval.requested", "event-approval-requested.json"),
    ("approval.resolved", "event-approval-resolved.json"),
    ("question.requested", "event-question-requested.json"),
    ("question.resolved", "event-question-resolved.json"),
    ("message.completed", "event-message-completed.json"),
    ("agent.status", "event-agent-status.json"),
    ("topic.updated", "event-topic-updated.json"),
    ("message.activity", "event-message-activity.json"),
    ("topic_groups.updated", "event-topic-groups-updated.json"),
]

// MARK: - 재생 엔진

private struct ReplayReport {
    var problems: [String] = []
}

/// 예시 하나를 클라이언트로 재생한다. 문제가 있으면 `problems`에 `파일: 설명`으로 쌓는다.
private func replay(_ example: Example, _ testCase: ExampleCase) async -> [String] {
    var problems: [String] = []
    let label = "\(example.folder)/\(example.name)"

    let server = MockServer()
    let streamBody: Data? = example.object["response_stream"]?.stringValue.flatMap {
        try? ExampleFiles.data("plugin", String($0.split(separator: "/").last ?? ""))
    }
    let outcome: MockOutcome
    if case .array(let records)? = example.object["response_records"] {
        // 화면 연속 전송 예시(계약 0.3절): 헤더 목록을 본문 없는 이진 레코드로 이어 붙인다.
        var data = Data()
        for record in records {
            let header = (try? JSONEncoder().encode(record)) ?? Data()
            data.append(contentsOf: withUnsafeBytes(of: UInt32(header.count).bigEndian) { Array($0) })
            data.append(header)
            data.append(contentsOf: [0, 0, 0, 0])
        }
        outcome = .response(status: example.status, headers: example.responseHeaders.compactMapValues(\.stringValue),
                            body: data, chunkSize: 7)
    } else {
        outcome = example.mockOutcome(streamBody: streamBody, chunkSize: streamBody == nil ? nil : 7)
    }
    server.stub(outcome)

    let transport = server.transport
    let hermes = HermesClient(credential: example.credential, transport: transport)
    let plugin = PluginClient(credential: example.credential, transport: transport)

    var thrown: Error?
    var value: ExampleValue?
    do {
        value = try await testCase.call(hermes, plugin)
    } catch {
        thrown = error
    }

    // 1) 잡은 실제 요청 대조
    let requests = server.requests
    guard requests.count == 1, let request = requests.first else {
        return ["\(label): 요청이 정확히 1건이어야 하는데 \(requests.count)건"]
    }
    if request.method != example.method { problems.append("\(label): 메서드 \(request.method) != \(example.method)") }
    if request.path != example.path { problems.append("\(label): 경로 \(request.path) != \(example.path)") }
    if request.queryItems != example.query {
        problems.append("\(label): 쿼리 \(request.queryItems) != \(example.query)")
    }
    switch (example.body, request.bodyJSON) {
    case (nil, nil): break
    case (let expected?, let actual?):
        if expected != actual { problems.append("\(label): 본문 \(actual.compactText) != \(expected.compactText)") }
    case (let expected?, nil): problems.append("\(label): 본문이 없다(기대 \(expected.compactText))")
    case (nil, let actual?): problems.append("\(label): 예시에 없는 본문 \(actual.compactText)")
    }
    for (name, expected) in example.headers where request.header(name) != expected {
        if name == "X-Hejo-Control", let actual = request.header(name),
           actual.utf8.count == 64, actual.allSatisfy({ "0123456789abcdef".contains($0) }) {
            continue  // 예시의 고정값 대신 매번 새로 발급한 32바이트 난수를 보낸다.
        }
        problems.append("\(label): 헤더 \(name) 불일치")
    }
    for authHeader in ["Cookie", "X-Hejo-Control"] where example.headers[authHeader] == nil {
        if request.header(authHeader) != nil { problems.append("\(label): 예시에 없는 인증 헤더 \(authHeader)") }
    }

    // 2) 결과 대조
    if example.isSuccess {
        if let thrown { return problems + ["\(label): 성공 예시인데 오류 \(thrown)"] }
        if case .model(let model)? = value {
            do {
                let encoded = try encodedJSON(model)
                let same = testCase.subsetOnly
                    ? example.response.contains(subset: encoded) : encoded == example.response
                if !same {
                    problems.append("\(label): 재인코드한 JSON이 예시와 다르다\n  got \(encoded.compactText)\n  exp \(example.response.compactText)")
                }
            } catch {
                problems.append("\(label): 재인코드 실패 \(error)")
            }
        }
    } else {
        guard let expected = testCase.failure else { return problems + ["\(label): 오류 예시인데 기대 오류 표가 없다"] }
        if case .answeredAsValue = expected {
            if let thrown { problems.append("\(label): 값으로 돌려줘야 하는데 오류 \(thrown)") }
            return problems
        }
        guard let thrown else { return problems + ["\(label): 오류 예시인데 성공했다"] }
        guard let hejo = thrown as? HejoError else { return problems + ["\(label): HejoError가 아닌 오류 \(thrown)"] }
        if !expected.matches(hejo) { problems.append("\(label): 오류 타입 \(hejo) != \(expected)") }
        // 고르기 충돌 때 서버가 알려 준 카드 등 코드·문구·details가 예시 그대로 남는지도 본다.
        let keepsErrorBody = ["agent-photo-", "head-", "hire-template-", "studio-approvals-", "studio-defaults-", "choice-"]
            .contains { example.name.hasPrefix($0) }
        if keepsErrorBody, let message = hejo.serverMessage {
            let error = example.response["error"]
            let details: JSONValue? = message.details.isEmpty && error?["details"] == nil ? nil : .object(message.details)
            if message.code != error?["code"]?.stringValue || message.message != error?["message"]?.stringValue
                || details != error?["details"] {
                problems.append("\(label): 오류 응답이 예시와 다르다")
            }
        }
    }
    return problems
}

// MARK: - 시험

@Suite("공용 예시 재생(계약 4·5·6·12절)", .serialized)
struct ContractExampleTests {
    @Test(arguments: ["health-ok.json", "health-hermes-incompatible.json"])
    func healthWithAndWithoutSplitSupport(name: String) async throws {
        let original = try ExampleFiles.load("plugin", name)
        let testCase = try #require(pluginCases[name])
        guard case .object(var response) = original.response else {
            Issue.record("health 응답은 객체여야 한다")
            return
        }
        for flag in [nil, true, false] as [Bool?] {
            response["supports_reply_split"] = flag.map(JSONValue.bool)
            var object = original.object
            object["response"] = .object(response)
            let example = Example(folder: original.folder, name: name, object: object)
            let problems = await replay(example, testCase)
            #expect(problems.isEmpty, "\(problems)")
        }
    }

    private let vaultCases = ["vault-ok.json", "vault-invalid.json", "vault-update-conflict.json",
                              "vault-pending.json", "vault-staff.json", "vault-v2-signing.json",
                              "vault-consent.json", "vault-consent-head.json"]

    @Test("금고 출처 조회와 티켓 누락 거절")
    func vaultExamples() async throws {
        for name in vaultCases {
            let example = try ExampleFiles.load("plugin", name)
            let server = MockServer()
            let outcome = example.mockOutcome()
            server.stub { request in
                if request.bodyJSON?["action"] == .string("prepare") {
                    return .json(200, #"{"ticket":"ticket_example_1"}"#)
                }
                return outcome
            }
            let client = PluginClient(credential: example.credential, transport: server.transport)
            if example.isSuccess {
                if name == "vault-consent.json" || name == "vault-consent-head.json" {
                    let page = try await client.vaultPendingV2(head: "atlas", device: String(repeating: "a", count: 64))
                    #expect(page.registered && page.items.map { $0.action } == ["vault.consent"])
                    let own = name == "vault-consent-head.json"
                    #expect(page.items.first?.profile == (own ? "atlas" : "beta"))
                    #expect(page.results.map(\.profile) == (own ? ["atlas"] : []))
                    #expect(page.results.map(\.action) == (own ? ["vault.consent"] : []))
                    #expect(page.items.first?.consentScreen == VaultConsentScreen.none)
                    #expect(server.requests.last?.bodyJSON == example.body)
                    continue
                }
                if name == "vault-v2-signing.json" {
                    let page = try await client.vaultPendingV2(head: "atlas", device: String(repeating: "a", count: 64))
                    #expect(page.registered && page.items.map { $0.action } == ["vault.unlock"])
                    #expect(page.results.isEmpty)
                    #expect(server.requests.count == 1)
                    #expect(server.requests.last?.bodyJSON == example.body)
                    continue
                }
                if name == "vault-pending.json" || name == "vault-staff.json" {
                    let pending = try await client.vaultPending(head: "atlas", device: String(repeating: "a", count: 64))
                    if name == "vault-staff.json" {
                        #expect(pending.registered && pending.items.isEmpty)
                        #expect(pending.staff == ["mira": "installed"])
                    } else {
                        #expect(!pending.registered && pending.items.isEmpty)
                        #expect(pending.staff == nil)
                    }
                    #expect(server.requests.count == 1)
                    #expect(server.requests.last?.bodyJSON == example.body)
                    #expect(server.requests.last?.path == example.path)
                    continue
                }
                let sources = try await client.vaultSources(profile: "atlas")
                #expect(sources == [VaultSource(name: "local", enabled: true, installed: true, unlocked: true)])
                #expect(server.requests.last?.bodyJSON == example.body)
            } else {
                if name == "vault-update-conflict.json" {
                    var item = VaultItem(id: "vault_0123456789ab", backend: "local", kind: "login",
                                         label: "기존 이름", origin: "", revision: 1)
                    item.owner = "atlas"
                    let original = item
                    await #expect(throws: VaultClientError.revisionConflict) {
                        try await client.vaultUpdate(profile: "atlas", item: original, label: "새 이름", origin: nil, secret: nil)
                    }
                    #expect(server.requests.count == 2)
                    #expect(server.requests.last?.bodyJSON == example.body)
                    #expect(server.requests.last?.path == example.path)
                    continue
                }
                // 클라이언트는 티켓을 생략하지 않는다. 서버에서 티켓을 거부한 응답을 확인한다.
                await #expect(throws: VaultClientError.invalidRequest) {
                    try await client.vaultSources(profile: "atlas")
                }
            }
            #expect(server.requests.last?.path == example.path)
        }
    }

    @Test("plugin/ HTTP 예시 480개로 PluginClient·SkillHubClient 요청·응답 재인코드와 오류 타입 확인")
    func pluginHTTPExamples() async throws {
        var problems: [String] = []
        var checked = 0
        for (name, testCase) in pluginCases.sorted(by: { $0.key < $1.key }) {
            let example = try ExampleFiles.load("plugin", name)
            problems += await replay(example, testCase)
            checked += 1
        }
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
        #expect(checked == 480)
    }

    @Test("hermes/ 예시 30개를 HermesClient·PluginClient·SkillHubClient로 재생")
    func hermesHTTPExamples() async throws {
        var problems: [String] = []
        var checked = 0
        for (name, testCase) in hermesCases.sorted(by: { $0.key < $1.key }) {
            problems += await replay(try ExampleFiles.load("hermes", name), testCase)
            checked += 1
        }
        problems += await replay(try ExampleFiles.load("hermes", "plugin-not-enabled-404.json"), hermesPluginNotEnabledCase)
        checked += 1
        problems += await replay(try ExampleFiles.load("hermes", "gated-session-expired-401.json"), hermesGatedSessionExpiredCase)
        checked += 1
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
        #expect(checked == 30)
    }

    @Test("확인한 예시 수 = 폴더의 예시 파일 수(HTTP 512 + 이벤트 25 + events.sse 1)")
    func pluginFolderIsFullyCovered() throws {
        let onDisk = Set(try ExampleFiles.fileNames(in: "plugin"))
        let events = Set(eventExampleFiles.map(\.file)).union(eventVariantExampleFiles.map(\.file))
        let covered = Set(pluginCases.keys).union(vaultCases).union(events).union(["events.sse"]).union(schedulePluginExamples)
            .union(devHubPluginExamples)
        #expect(onDisk.count == 538)
        #expect(onDisk.filter { $0.hasPrefix("event-") }.count == 25)
        #expect(pluginCases.count == 480)
        #expect(vaultCases.count == 8)
        #expect(pluginCases.count + vaultCases.count + events.count + 1 + schedulePluginExamples.count
            + devHubPluginExamples.count == onDisk.count)
        #expect(onDisk.subtracting(covered).isEmpty, "시험이 다루지 않는 예시 파일: \(onDisk.subtracting(covered).sorted())")
        #expect(covered.subtracting(onDisk).isEmpty, "표에만 있고 파일이 없는 예시: \(covered.subtracting(onDisk).sorted())")
    }

    @Test("확인한 예시 수 + 이름으로 제외한 수 = hermes 폴더 파일 수(82 = 30 + 제외 37 + 예약 15)")
    func hermesFolderIsFullyAccountedFor() throws {
        let onDisk = Set(try ExampleFiles.fileNames(in: "hermes"))
        let tested = Set(hermesCases.keys).union(["plugin-not-enabled-404.json", "gated-session-expired-401.json"])
        #expect(onDisk.count == 82)
        #expect(tested.count == 30)
        #expect(excludedHermesExamples.count == 37)
        #expect(tested.isDisjoint(with: excludedHermesExamples))
        #expect(tested.union(excludedHermesExamples).union(scheduleHermesExamples) == onDisk,
                "분류되지 않은 예시: \(onDisk.subtracting(tested).subtracting(excludedHermesExamples).sorted())")
    }

    @Test("계약 4절 경로 표의 모든 (메서드, 경로)가 시험 표의 예시로 덮인다")
    func everyContractRouteIsExercised() throws {
        // 계약 문서의 경로 표를 직접 읽는다(줄 단위: `| \`/경로\` | 메서드 | ...`).
        let contract = try String(contentsOf: ExampleFiles.repositoryRoot.appendingPathComponent("docs/api-contract.md"), encoding: .utf8)
        let lines = contract.components(separatedBy: "\n")
        let heading = try #require(lines.firstIndex(of: "### 경로 표"))
        var rows: [(method: String, template: String)] = []
        for line in lines[(heading + 1)...] {
            guard line.hasPrefix("|") else { if rows.isEmpty { continue } else { break } }
            let cells = line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 2, cells[0].hasPrefix("`/") else { continue }
            rows.append((cells[1], String(cells[0].dropFirst().dropLast())))
        }
        #expect(rows.count == 140, "경로 표 행 수")

        var examples: [(method: String, path: String)] = []
        for name in Array(pluginCases.keys) + vaultCases + schedulePluginExamples {
            let example = try ExampleFiles.load("plugin", name)
            examples.append((example.method, String(example.path.dropFirst(ContractConstants.pluginMountPath.count))))
        }
        for row in rows {
            let pattern = "^" + row.template.replacingOccurrences(of: "\\{[^}]+\\}", with: "[^/]+", options: .regularExpression) + "$"
            let hit = examples.contains { $0.method == row.method && $0.path.range(of: pattern, options: .regularExpression) != nil }
            #expect(hit, "경로 표의 \(row.method) \(row.template)를 재생하는 예시가 시험 표에 없다")
        }
    }

    @Test("settings-put-unsupported: 지원하지 않는 허용 항목은 저장되고 applied == false로 디코드된다([미확인] U1)")
    func unsupportedPermissionIsAppliedFalse() async throws {
        let example = try ExampleFiles.load("plugin", "settings-put-unsupported.json")
        #expect(example.object["unverified"] == .bool(true))
        let server = MockServer()
        server.stub(example.mockOutcome())
        let client = PluginClient(credential: example.credential, transport: server.transport)
        let settings = try await client.updateSettings(
            topicID: "topic_example_1", profile: "atlas", update: SettingsUpdate(permission: .plan))
        #expect(settings.permission.value == .plan)
        #expect(settings.permission.applied == false)
        #expect(settings.permission.reason == "unsupported_by_hermes")
        #expect(settings.model.applied && settings.reasoning.applied)
    }

    @Test("messages-send-ok: 사용자 메시지 1줄 + 전달 2줄(서로 다른 세션), 편명 규칙 예시")
    func sendResultKeepsOneMessageAndTwoDeliveries() async throws {
        let example = try ExampleFiles.load("plugin", "messages-send-ok.json")
        let server = MockServer()
        server.stub(example.mockOutcome())
        let client = PluginClient(credential: example.credential, transport: server.transport)
        let result = try await client.sendMessage(topicID: "topic_example_1", text: "@mira @atlas 결과를 서로 비교해줘", to: ["mira", "atlas"])
        #expect(result.recipientRule == .mention)
        #expect(result.message.recipients == ["mira", "atlas"])
        #expect(result.message.deliveryID == nil)
        #expect(result.deliveries.map(\.recipientProfile) == ["mira", "atlas"])
        #expect(Set(result.deliveries.map(\.topicSessionID)).count == 2)
        #expect(result.deliveries.allSatisfy { $0.messageID == result.message.id && $0.state == .queued })
    }

    @Test("편명 예시: flight_code는 FlightNumber.fullCode와 같다(HJ001, HJ108, HJ999, HJ1000, HJ1001)")
    func flightCodesInExamplesMatchFlightNumber() async throws {
        for (file, expectedNo) in [
            ("topics-create-ok.json", 1), ("topics-get-ok.json", 108), ("topics-create-hj1000.json", 1000),
        ] {
            let example = try ExampleFiles.load("plugin", file)
            let topic = try JSONDecoder().decode(Topic.self, from: JSONEncoder().encode(example.response))
            #expect(topic.flightNo == expectedNo)
            #expect(FlightNumber(number: topic.flightNo)?.fullCode == topic.flightCode, "\(file)")
        }
        let list = try ExampleFiles.load("plugin", "topics-list-ok.json")
        let page = try JSONDecoder().decode(Page<Topic>.self, from: JSONEncoder().encode(list.response))
        #expect(page.items.map(\.flightNo) == [1001, 1000, 999])
        #expect(page.items.map(\.flightCode) == ["HJ1001", "HJ1000", "HJ999"])
        #expect(page.items.allSatisfy { FlightNumber(number: $0.flightNo)?.fullCode == $0.flightCode })
        #expect(page.items.map(\.flightBoardText) == ["H1001", "H1000", "HJ999"])
        #expect(page.counts == TopicCounts(all: 1001, active: 1, done: 1000))
    }

    @Test("인증 판정은 /api/auth/me로 한다(계약 1.2절: 비밀번호 로그인만)")
    func verificationUsesAuthMe() async throws {
        let me = try ExampleFiles.load("hermes", "auth-me-ok.json")
        let gated = MockServer()
        gated.stub(me.mockOutcome())
        let gatedClient = HermesClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: gated.transport)
        try await gatedClient.verifyAuthentication()
        #expect(gated.requests.map(\.path) == ["/api/auth/me"])
    }

    @Test("이벤트 예시 25개(표 11 + 변형 14)를 타입 있는 이벤트로 디코드하고 재인코드하면 예시 data와 같다")
    func eventExamplesDecodeAndReencode() throws {
        #expect(eventExampleFiles.count == 11)
        #expect(eventVariantExampleFiles.count == 14)
        var checked = 0
        for (name, file) in eventExampleFiles + eventVariantExampleFiles {
            let example = try ExampleFiles.load("plugin", file)
            #expect(example.object["event"]?.stringValue == name, "\(file): event 이름")
            let data = try JSONEncoder().encode(try #require(example.object["data"]))
            let event = try HejoEvent.decode(name: name, data: data)
            #expect(event.name == name)
            #expect(try encodedPayload(event) == example.object["data"], "\(file): 재인코드가 data와 다르다")
            checked += 1
        }
        #expect(checked == 25)
    }

    @Test("끼워 넣은 글: 전송 응답과 이벤트의 moved·client_message_id가 풀리고, 없으면 다시 내보낼 때 키가 없다")
    func steerMovesDecode() throws {
        func created(_ file: String) throws -> (data: MessageCreatedData, encoded: JSONValue) {
            let example = try ExampleFiles.load("plugin", file)
            let data = try JSONDecoder().decode(MessageCreatedData.self, from: JSONEncoder().encode(try #require(example.object["data"])))
            return (data, try encodedJSON(data))
        }
        let moves = [MessageMove(messageID: "msg_example_22", seq: 9)]
        let steer = try created("event-message-created-steer.json").data
        #expect(steer.moved == moves && steer.clientMessageID == "cmid_example_2")
        #expect(steer.message.seq == 8 && steer.deliveries.map(\.replyMessageID) == ["msg_example_22"])

        let response = try ExampleFiles.load("plugin", "messages-send-steer.json").response
        let sent = try JSONDecoder().decode(SendResult.self, from: JSONEncoder().encode(response))
        #expect(sent.moved == moves && sent.message == steer.message)

        for file in ["event-message-created.json", "event-message-created-card.json"] {
            let plain = try created(file)
            #expect(plain.data.moved == nil && plain.data.clientMessageID == nil)
            guard case .object(let object) = plain.encoded else { Issue.record("\(file): 객체가 아니다"); continue }
            #expect(object["moved"] == nil && object["client_message_id"] == nil, "\(file): null도 내지 않는다")
        }
    }

    @Test("events.sse: 1·7·64바이트 조각과 한 번에 전체로 나눠 넣어도 11종이 같은 순서·같은 id로 나온다")
    func sseExampleIsChunkingIndependent() throws {
        let sse = try ExampleFiles.data("plugin", "events.sse")
        var events: [(event: String, id: String, data: JSONValue)] = []
        for (name, file) in eventExampleFiles {
            let example = try ExampleFiles.load("plugin", file)
            events.append((name, try #require(example.object["id"]?.stringValue), try #require(example.object["data"])))
        }
        // 기대값은 파서와 독립으로 만든다: 빈 줄로 블록을 나누고 `data:` 줄 값을 `\n`으로 잇는다.
        let text = String(decoding: sse, as: UTF8.self)
        let blocks = text.components(separatedBy: "\n\n").filter { !$0.isEmpty }
        #expect(blocks.count == 11)
        var expectedRawData: [String] = []
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false)
            expectedRawData.append(lines.filter { $0.hasPrefix("data:") }.map { String($0.dropFirst(6)) }.joined(separator: "\n"))
        }
        #expect(expectedRawData.contains { $0.contains("\n") }, "여러 줄 data: 블록이 하나 이상 있어야 한다")

        for chunkSize in [1, 7, 64, sse.count] {
            var parser = SSEParser()
            var messages: [SSEMessage] = []
            var offset = 0
            while offset < sse.count {
                let end = min(offset + chunkSize, sse.count)
                messages += parser.feed(sse.subdata(in: offset..<end))
                offset = end
            }
            #expect(messages.count == 11, "조각 \(chunkSize)바이트: 이벤트 수")
            #expect(messages.map(\.event) == events.map { Optional($0.event) }, "조각 \(chunkSize)바이트: 순서")
            #expect(messages.map(\.id) == events.map { Optional($0.id) }, "조각 \(chunkSize)바이트: id")
            #expect(messages.map(\.data) == expectedRawData, "조각 \(chunkSize)바이트: 여러 줄 data는 \\n으로 이어 붙는다")
            #expect(parser.lastEventID == events.last?.id)
            for (message, expected) in zip(messages, events) {
                let typed = try HejoEvent.decode(name: message.event ?? "", data: Data(message.data.utf8))
                #expect(typed.name == expected.event)
                #expect(try encodedPayload(typed) == expected.data, "조각 \(chunkSize)바이트: \(expected.event) 디코드")
            }
        }
    }

    @Test("events.sse를 PluginClient.events로 받으면 11종이 같은 순서·id로 타입 있는 이벤트가 된다")
    func eventsStreamThroughClient() async throws {
        let subscribe = try ExampleFiles.load("plugin", "events-subscribe.json")
        let server = MockServer()
        let body = try ExampleFiles.data("plugin", "events.sse")
        server.stub(subscribe.mockOutcome(streamBody: body, chunkSize: 5))
        let client = PluginClient(credential: subscribe.credential, transport: server.transport)
        var received: [StreamedEvent] = []
        for try await event in try await client.events(since: "a1b2-100") { received.append(event) }
        #expect(received.map(\.event.name) == eventExampleFiles.map(\.event))
        #expect(received.map(\.id) == (101...111).map { "a1b2-\($0)" })
        #expect(server.requests.first?.header("Accept") == "text/event-stream")
        #expect(server.requests.first?.queryItems == ["since": "a1b2-100"])
    }
}

/// 타입 있는 이벤트의 `data`를 JSON으로 다시 만든다(시험 전용 분기).
func encodedPayload(_ event: HejoEvent) throws -> JSONValue {
    switch event {
    case .messageCreated(let d): return try encodedJSON(d)
    case .messageDelta(let d): return try encodedJSON(d)
    case .approvalRequested(let d): return try encodedJSON(d)
    case .approvalResolved(let d): return try encodedJSON(d)
    case .questionRequested(let d): return try encodedJSON(d)
    case .questionResolved(let d): return try encodedJSON(d)
    case .messageCompleted(let d): return try encodedJSON(d)
    case .agentStatus(let d): return try encodedJSON(d)
    case .topicUpdated(let d): return try encodedJSON(d)
    case .messageActivity(let d): return try encodedJSON(d)
    case .topicGroupsUpdated(let d): return try encodedJSON(d)
    case .unknown(let name): throw HejoError.decoding("알 수 없는 이벤트 \(name)")
    }
}

/// list 응답 전체(items·models·readiness)를 계약 모양으로 다시 인코드한다.
private struct StudioOverviewBody: Encodable {
    let items: [StudioDevJob]
    let models: [StudioDevModel]
    let readiness: StudioDevReadiness?
    let lead: StudioDevLead?
    func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(items, forKey: .items); try v.encode(models, forKey: .models)
        try v.encodeIfPresent(readiness, forKey: .readiness); try v.encode(lead, forKey: .lead)
    }
    enum CodingKeys: String, CodingKey { case items, models, readiness, lead }
}
private extension StudioDevCatalog {
    var contractValue: StudioOverviewBody { StudioOverviewBody(items: jobs, models: models, readiness: readiness, lead: lead) }
}
private struct StudioLeadBody: Encodable {
    let lead: StudioDevLead?
    func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(lead, forKey: .lead)
    }
    enum CodingKeys: String, CodingKey { case lead }
}

private struct StudioFlowBody: Encodable { let job: StudioDevJob; let result: StudioDevFlowResult }
private struct StudioTabBody: Encodable { let job: StudioDevJob; let tab: String }
private struct StudioFlowOptionsBody: Encodable { let options: StudioDevFlowOptions }
private struct StudioCallerBody: Encodable {
    let assignment: String?
    func encode(to encoder: Encoder) throws {
        var v = encoder.container(keyedBy: CodingKeys.self)
        try v.encode(assignment, forKey: .assignment)
    }
    enum CodingKeys: String, CodingKey { case assignment }
}

/// image 명령의 응답 본문({"image": …}).
private struct StudioImageBody: Encodable { let image: StudioDevImage }

/// 사진 예시의 1×1 PNG(docs/api-examples/plugin/studio-jobs-post-image.json과 같은 값).
private let tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
