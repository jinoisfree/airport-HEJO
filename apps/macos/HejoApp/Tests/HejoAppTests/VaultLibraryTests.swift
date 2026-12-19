import Foundation
import HejoCore
import Testing
@testable import HejoApp

private struct LibraryTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> HTTPResponse {
        let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        if body?["action"] as? String == "prepare" {
            return HTTPResponse(status: 200, body: Data(#"{"ticket":"once"}"#.utf8))
        }
        #expect(request.timeoutInterval == 45)
        if body?["profile"] as? String == "slow" { throw URLError(.timedOut) }
        return HTTPResponse(status: 200, body: Data("""
            {"items":[
              {"id":"vault_000000000001","backend":"local","kind":"login","label":"Work","origin":"example.com"},
              {"id":"op:1","backend":"onepassword","kind":"payment","label":"Card","origin":""},
              {"id":"bw:1","backend":"bitwarden","kind":"address","label":"Home","origin":""},
              {"id":"other","backend":"browser:chrome","kind":"login","label":"Ignored","origin":""}
            ]}
            """.utf8))
    }

    func openStream(_ request: URLRequest) async throws -> HTTPStream { throw URLError(.unsupportedURL) }
}

struct VaultLibraryTests {
    @Test func exactDomainSearchKeepsDuplicatesAndIsolatesOwner() {
        let origins = ["https://example.com/path", "example.com", "https://sub.example.com",
                       "https://example.com.invalid", "https://example.com@localhost", "http://example.com"]
        let items = origins.enumerated().map { index, origin in
            VaultItem(id: "op:\(index)", backend: "onepassword", kind: "login", label: "example.com", origin: origin)
        }
        let filter = VaultFilter(query: "EXAMPLE.COM", exactDomain: true)
        let rows = filter.rows(["atlas": items, "nova": items], profile: "atlas", favorites: [])
        #expect(rows.map(\.profile) == ["atlas", "atlas"])
        #expect(rows.map(\.item.id) == ["op:0", "op:1"])
    }

    @MainActor @Test func testMixedSourcesAndTimeout() async throws {
        let client = PluginClient(baseURL: URL(string: "https://example.com")!,
                                  credential: .sessionCookie("sample"), transport: LibraryTransport())
        var items: [String: [VaultItem]] = [:]
        for profile in ["atlas", "nova", "slow"] {
            do {
                items[profile] = try await client.vaultItems(profile: profile, confirmed: true)
            } catch {
                #expect(profile == "slow")
                #expect(error as? VaultClientError == .timedOut)
                #expect(VaultCoordinator.message(error).contains("서버 작업"))
            }
        }
        #expect(items["slow"] == nil)
        var filter = VaultFilter()
        let rows = filter.rows(items, profile: nil, favorites: [])
        #expect(Set(rows.map(\.id)).count == 6)
        #expect(rows.filter(\.editable).map(\.profile) == ["atlas", "nova"])
        filter.kind = .payment
        #expect(filter.rows(items, profile: "nova", favorites: []).map(\.source) == ["1Password"])
        filter.kind = .login
        filter.query = "EXAMPLE"
        filter.starred = true
        let favorite = try #require(rows.first?.id)
        #expect(filter.rows(items, profile: nil, favorites: [favorite]).map(\.profile) == ["atlas"])
        filter.query = "Home"
        #expect(filter.rows(items, profile: nil, favorites: [favorite]).isEmpty)
    }

    @Test func longLoginLinkStoresOnlyOrigin() {
        var draft = VaultDraft()
        draft.label = "Example"
        draft.origin = " https://example.com:8443/login?next=" + String(repeating: "a", count: 40_000) + "#section "
        #expect(draft.loginHint == "아이디 유형을 선택하세요.")
        draft.values["identifier_type"] = "email"
        #expect(draft.loginHint == "아이디를 입력하세요.")
        draft.values["identifier"] = "user@example.com"
        #expect(draft.loginHint == "비밀번호를 입력하세요.")
        draft.values["password"] = "sample"
        #expect(draft.readyToAdd)
        #expect(draft.loginHint == nil)
        #expect(draft.newOrigin == "https://example.com:8443")
        draft.origin = "example.com/로그인?next=home"
        #expect(draft.newOrigin == "https://example.com")
        for site in ["", "https://", "ftp://example.com", "https://user@example.com",
                     "https://example.com:65536", "잘못된 주소", "https://example.com\\@other"] {
            draft.origin = site
            #expect(!draft.readyToAdd)
            #expect(draft.newOrigin == nil)
        }
    }

    @Test func testBlankFieldsAndKindChange() {
        var draft = VaultDraft()
        draft.label = "   "
        draft.values = ["identifier": "", "password": " sample "]
        #expect(draft.newLabel == nil && draft.newOrigin == nil)
        #expect(draft.secret == ["password": " sample "])
        draft.kind = .payment
        #expect(draft.secret == nil)
        draft.values["exp_month"] = "01"
        #expect(draft.secret == ["exp_month": "01"])
        draft.kind = .address
        draft.values["postal_code"] = "00000"
        #expect(draft.secret == ["postal_code": "00000"])
    }
}
