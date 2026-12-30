import Foundation
import Testing

@testable import HejoCore

// 보호하는 계약: 계약 12절 오류 코드 표(401 자격 / 403 권한 / 연결 실패 구별, 코드별 타입, 조용한 재시도 없음).
@Suite("오류 매핑(계약 12절)", .serialized)
struct ErrorMappingTests {
    private func plugin(_ outcome: MockOutcome) -> (PluginClient, MockServer) {
        let server = MockServer()
        server.stub(outcome)
        return (PluginClient(credential: .sessionCookie("hermes_session_at=tok_example_1"), transport: server.transport), server)
    }

    private func thrown(_ outcome: MockOutcome) async -> (HejoError?, Int) {
        let (client, server) = plugin(outcome)
        do {
            _ = try await client.health()
            return (nil, server.requests.count)
        } catch let error as HejoError {
            return (error, server.requests.count)
        } catch {
            return (.unexpected("\(error)"), server.requests.count)
        }
    }

    @Test("401은 자격 문제, 403은 권한 문제로 서로 다른 케이스다(합치지 않는다)")
    func unauthorizedAndForbiddenAreDistinct() async {
        let (a, _) = await thrown(.json(401, "{\"detail\":\"Unauthorized\"}"))
        let (b, _) = await thrown(.json(403, "{\"detail\":\"Path outside managed files root\"}"))
        guard case .unauthorized? = a else { Issue.record("401 -> \(String(describing: a))"); return }
        guard case .forbidden? = b else { Issue.record("403 -> \(String(describing: b))"); return }
        #expect(a != b)
        #expect(a?.isAuthenticationProblem == true)
        #expect(b?.isAuthenticationProblem == false)
    }

    @Test("게이트 모드 401 본문({error, detail, reason, login_url})도 자격 문제이고 reason을 보존한다")
    func gatedUnauthorizedBody() async {
        let body = "{\"error\":\"session_expired\",\"detail\":\"Unauthorized\",\"reason\":\"expired\",\"login_url\":\"/login\"}"
        let (error, _) = await thrown(.json(401, body))
        guard case .unauthorized(let message)? = error else { Issue.record("\(String(describing: error))"); return }
        #expect(message.code == "session_expired")
        #expect(message.details["reason"] == .string("expired"))
        #expect(message.details["login_url"] == .string("/login"))
    }

    @Test("연결 거부와 시간 초과는 HTTP 응답 없는 실패로 구별되고 요청은 한 번만 간다(조용한 재시도 없음)")
    func connectionFailuresAreDistinguishedAndNotRetried() async {
        let (refused, refusedCount) = await thrown(.failure(.cannotConnectToHost))
        let (timeout, timeoutCount) = await thrown(.failure(.timedOut))
        let (offline, _) = await thrown(.failure(.notConnectedToInternet))
        #expect(refused == .connectionFailed(.refused))
        #expect(timeout == .connectionFailed(.timeout))
        #expect(offline == .connectionFailed(.other(code: URLError.notConnectedToInternet.rawValue)))
        #expect(refusedCount == 1)
        #expect(timeoutCount == 1)
        #expect(refused?.isConnectionProblem == true)
        #expect(refused != .unauthorized(ServerMessage()))
    }

    @Test("코드별 타입 오류(계약 12절 표)", arguments: [
        (400, "invalid_request", "invalidRequest"), (400, "invalid_value", "invalidValue"),
        (400, "unsupported_setting", "unsupportedSetting"), (400, "invalid_cursor", "invalidCursor"),
        (404, "project_not_found", "notFound.project"), (404, "topic_not_found", "notFound.topic"),
        (404, "pending_not_found", "notFound.pending"), (404, "template_not_found", "notFound.template"),
        (404, "profile_not_found", "notFound.profile"),
        (409, "topic_archived", "conflict.topicArchived"), (409, "already_resolved", "conflict.alreadyResolved"),
        (409, "topic_deleted", "conflict.topicDeleted"),
        (409, "member_busy", "conflict.memberBusy"), (409, "project_busy", "conflict.projectBusy"),
        (409, "topic_busy", "conflict.topicBusy"), (409, "profile_exists", "conflict.profileExists"),
        (409, "topic_pin_limit", "conflict.topicPinLimit"),
        (409, "confirmation_required", "conflict.confirmationRequired"),
        (422, "no_recipient", "noRecipient"), (422, "not_a_member", "notAMember"),
        (410, "cursor_expired", "cursorExpired"),
        (503, "hermes_unavailable", "hermesUnavailable"), (502, "hermes_error", "hermesError"),
        (503, "db_unavailable", "databaseUnavailable"), (500, "internal_error", "internalError"),
    ])
    func codeMapping(status: Int, code: String, expected: String) async {
        let body = "{\"error\":{\"code\":\"\(code)\",\"message\":\"m\",\"details\":{\"profiles\":[\"ghost\"],\"reason\":\"ttl\"}}}"
        let (error, count) = await thrown(.json(status, body))
        #expect(count == 1)
        guard let error else { Issue.record("오류가 던져지지 않았다"); return }
        #expect(Self.label(error) == expected)
        #expect(error.serverMessage?.code == code)
    }

    @Test("not_a_member는 직원 목록을, cursor_expired는 만료 이유를 담는다")
    func detailsAreKept() async {
        let (a, _) = await thrown(.json(422, "{\"error\":{\"code\":\"not_a_member\",\"message\":\"m\",\"details\":{\"profiles\":[\"ghost\",\"phantom\"]}}}"))
        guard case .notAMember(let profiles, _)? = a else { Issue.record("\(String(describing: a))"); return }
        #expect(profiles == ["ghost", "phantom"])
        for (reason, expected) in [("ttl", CursorExpiredReason.ttl), ("epoch", .epoch), ("retention", .retention)] {
            let (b, _) = await thrown(.json(410, "{\"error\":{\"code\":\"cursor_expired\",\"message\":\"m\",\"details\":{\"reason\":\"\(reason)\"}}}"))
            guard case .cursorExpired(let got, _)? = b else { Issue.record("\(String(describing: b))"); return }
            #expect(got == expected)
        }
    }

    @Test("Hermes 본체 오류: 플러그인 404, 로그인 제공자 없음 503, 코드 없는 409·410, 그 밖은 http(status)")
    func hermesLevelErrors() async {
        let (notEnabled, _) = await thrown(.json(404, "{\"detail\":\"Plugin not found\"}"))
        #expect(notEnabled == .pluginNotEnabled)
        let (noProviders, _) = await thrown(.json(503, "{\"detail\":\"no auth providers registered\"}"))
        #expect(noProviders == .noAuthProviders)
        let (bareConflict, _) = await thrown(.json(409, "{\"detail\":\"x\"}"))
        guard case .conflict(.other, _)? = bareConflict else { Issue.record("\(String(describing: bareConflict))"); return }
        let (bareExpired, _) = await thrown(.json(410, "{}"))
        guard case .cursorExpired(nil, _)? = bareExpired else { Issue.record("\(String(describing: bareExpired))"); return }
        let (other, _) = await thrown(.json(418, "not json at all"))
        guard case .http(418, _)? = other else { Issue.record("\(String(describing: other))"); return }
    }

    static func unsupportedText(_ status: Int) -> String {
        "서버가 이 기능을 아직 지원하지 않아요(HTTP \(status)). 서버의 Hermes와 hejo_app 플러그인을 최신으로 업데이트해 주세요."
    }

    @Test("코드 없는 404·405는 서버 미지원이고 새 안내 문구를 낸다(detail 내용·빈 본문 무관)", arguments: [
        (404, "{\"detail\":\"Not Found\"}"), (404, ""), (404, "{\"detail\":\"Session not found\"}"),
        (405, "{\"detail\":\"Method Not Allowed\"}"), (405, ""),
    ])
    func unsupportedByServer(status: Int, body: String) async {
        let outcome: MockOutcome = body.isEmpty ? .response(status: status) : .json(status, body)
        let (error, count) = await thrown(outcome)
        #expect(count == 1)
        guard let error, case .http(let got, let m) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(got == status)
        #expect(m.code == nil)
        #expect(error.isUnsupportedByServer)
        #expect(error.description == Self.unsupportedText(status))
    }

    @Test("Plugin not found 404는 서버 미지원이 아니라 pluginNotEnabled이고 기존 문구 그대로다")
    func pluginNotFoundIsNotUnsupported() async {
        let (error, _) = await thrown(.json(404, "{\"detail\":\"Plugin not found\"}"))
        #expect(error == .pluginNotEnabled)
        #expect(error?.isUnsupportedByServer == false)
        #expect(error?.description == "hejo_app 플러그인이 켜져 있지 않습니다")
    }

    @Test("고유 코드 404(profile_not_found·avatar_not_found)는 notFound이고 서버가 준 문구 그대로다", arguments: [
        ("profile_not_found", NotFoundResource.profile), ("avatar_not_found", .avatar),
    ])
    func codedNotFoundIsNotUnsupported(code: String, resource: NotFoundResource) async {
        let (error, _) = await thrown(.json(404, "{\"error\":{\"code\":\"\(code)\",\"message\":\"m\"}}"))
        guard let error, case .notFound(let got, _) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(got == resource)
        #expect(!error.isUnsupportedByServer)
        #expect(error.description == "m")
    }

    @Test("표에 없는 고유 코드 404는 http(404)로 남지만 서버 미지원이 아니고 기존 문구 그대로다")
    func unknownCodedNotFoundIsNotUnsupported() async {
        let (error, _) = await thrown(.json(404, "{\"error\":{\"code\":\"future_not_found\",\"message\":\"m\"}}"))
        guard let error, case .http(404, let m) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(m.code == "future_not_found")
        #expect(!error.isUnsupportedByServer)
        #expect(error.description == "HTTP 404: m")
    }

    @Test("문자열 error가 있는 404는 http(404)로 남지만 서버 미지원이 아니고 기존 문구 그대로다")
    func stringErrorNotFoundIsNotUnsupported() async {
        let (error, _) = await thrown(.json(404, "{\"error\":\"x\",\"detail\":\"d\"}"))
        guard let error, case .http(404, let m) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(m.code == "x")
        #expect(!error.isUnsupportedByServer)
        #expect(error.description == "HTTP 404: d")
    }

    @Test("코드 없는 400·413·500은 서버 미지원이 아니고 HTTP <상태> 문구 그대로다", arguments: [
        (400, "{\"detail\":\"bad\"}", "HTTP 400: bad"), (400, "", "HTTP 400: 오류"),
        (413, "", "HTTP 413: 오류"), (413, "{\"detail\":\"too big\"}", "HTTP 413: too big"),
        (500, "", "HTTP 500: 오류"), (500, "not json at all", "HTTP 500: 오류"),
    ])
    func otherCodelessStatusesAreNotUnsupported(status: Int, body: String, expected: String) async {
        let outcome: MockOutcome = body.isEmpty ? .response(status: status) : .json(status, body)
        let (error, _) = await thrown(outcome)
        guard let error, case .http(let got, _) = error else { Issue.record("\(String(describing: error))"); return }
        #expect(got == status)
        #expect(!error.isUnsupportedByServer)
        #expect(error.description == expected)
    }

    @Test("401·403·409·410·503(no auth providers)은 기존 분류·문구 그대로이고 서버 미지원이 아니다")
    func otherStatusesKeepClassification() async {
        let (a, _) = await thrown(.json(401, "{\"detail\":\"Unauthorized\"}"))
        guard case .unauthorized? = a else { Issue.record("401 -> \(String(describing: a))"); return }
        #expect(a?.description == "인증이 필요하거나 만료됐습니다(401)")
        let (b, _) = await thrown(.json(403, "{\"detail\":\"Forbidden\"}"))
        guard case .forbidden? = b else { Issue.record("403 -> \(String(describing: b))"); return }
        #expect(b?.description == "권한이 없습니다(403)")
        let (c, _) = await thrown(.json(409, "{\"detail\":\"x\"}"))
        guard case .conflict(.other, _)? = c else { Issue.record("409 -> \(String(describing: c))"); return }
        #expect(c?.description == "x")
        let (d, _) = await thrown(.json(410, "{}"))
        guard case .cursorExpired(nil, _)? = d else { Issue.record("410 -> \(String(describing: d))"); return }
        #expect(d?.description == "오류")
        let (e, _) = await thrown(.json(503, "{\"detail\":\"no auth providers registered\"}"))
        #expect(e == .noAuthProviders)
        #expect(e?.description == "Hermes에 로그인 제공자가 없습니다")
        for error in [a, b, c, d, e] {
            #expect(error?.isUnsupportedByServer == false)
        }
    }

    @Test("2xx인데 본문이 계약 모양이 아니면 빈 결과가 아니라 decoding 오류")
    func malformedSuccessBodyThrows() async {
        let (error, _) = await thrown(.json(200, "{\"plugin\":\"hejo_app\"}"))
        guard case .decoding? = error else { Issue.record("\(String(describing: error))"); return }
    }

    @Test("오류 설명에 인증 정보가 들어가지 않는다")
    func credentialsAreNotLeaked() async {
        let (error, server) = await {
            let (client, server) = plugin(.json(401, "{\"detail\":\"Unauthorized\"}"))
            let error = await { () -> HejoError? in
                do { _ = try await client.health(); return nil } catch { return error as? HejoError }
            }()
            return (error, server)
        }()
        #expect(server.requests.first?.header("Cookie") == "hermes_session_at=tok_example_1")
        #expect(!"\(String(describing: error))".contains("tok_example_1"))
        #expect(!"\(HermesCredential.sessionCookie("hermes_session_at=tok_example_1"))".contains("tok_example_1"))
        #expect(!"\(HermesCredential.sessionCookie("hermes_session_at=tok_example_1"))".contains("tok_example_1"))
    }

    static func label(_ error: HejoError) -> String {
        switch error {
        case .invalidRequest: return "invalidRequest"
        case .invalidValue: return "invalidValue"
        case .unsupportedSetting: return "unsupportedSetting"
        case .invalidCursor: return "invalidCursor"
        case .notFound(let r, _): return "notFound.\(r)"
        case .conflict(let r, _): return "conflict.\(r)"
        case .noRecipient: return "noRecipient"
        case .notAMember: return "notAMember"
        case .cursorExpired: return "cursorExpired"
        case .hermesUnavailable: return "hermesUnavailable"
        case .hermesError: return "hermesError"
        case .databaseUnavailable: return "databaseUnavailable"
        case .internalError: return "internalError"
        default: return "other:\(error)"
        }
    }
}
