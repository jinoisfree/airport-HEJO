import Foundation
import HejoCore
import Testing
@testable import HejoApp

struct StudioLibraryTests {
    private func package(_ kind: String, _ version: String) throws -> StudioPackage {
        let json = """
        {"kind":"\(kind)","name":"daily-report","version":"\(version)","description":"요약",
         "features":["결산"],"dependencies":["tool:ledger@1.0.0"],"service":"","scopes":[],
         "sha256":"\(String(repeating: "a", count: 64))","commit":"\(String(repeating: "b", count: 40))"}
        """
        return try JSONDecoder().decode(StudioPackage.self, from: Data(json.utf8))
    }

    @Test func catalogSearch() throws {
        let items = try [package("tool", "1.0.0"), package("skill", "1.0.0")]
        func search(_ text: String) -> [String] {
            StudioSearch.matches(text, tools: ["web"], skills: ["notes"], packages: items)
        }
        #expect(search("웹 검색") == ["내장 도구 web"])
        #expect(search("NOTES") == ["내장 스킬 notes"])
        for term in ["일일 보고", "daily_report", "결산", "ledger"] {
            #expect(search(term).count == 2)
        }
        #expect(search("결산 알림").first?.contains("확인 필요 알림") == true)
        #expect(search("번역").isEmpty)
    }

    @Test func versionActions() throws {
        let json = #"{"kind":"tool","name":"daily-report","version":"1.2.0","previous":"1.1.0"}"#
        let grant = try JSONDecoder().decode(StudioGrant.self, from: Data(json.utf8))
        func action(_ version: String, kind: String = "tool") throws -> StudioGrantAction? {
            StudioGrantAction.action(for: try package(kind, version), grants: [grant])
        }
        #expect(try action("1.2.0", kind: "skill") == .grant)
        #expect(try action("1.2.0") == .revoke)
        #expect(try action("1.1.0") == .rollback)
        #expect(try action("1.10.0") == .update)
        #expect(try action("1.0.0") == nil)
    }
}
