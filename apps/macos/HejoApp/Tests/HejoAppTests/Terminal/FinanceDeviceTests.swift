import Foundation
import Testing
@testable import HejoApp

struct FinanceDeviceTests {
    @Test func previewAndApplyReuseOnlySelectedNewRowsAndOriginalBytes() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".CSV")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("abc".utf8).write(to: url)
        let file = try FinanceBankFile(url: url, account: "demo-bank")
        #expect(file.preview == ["action": "import_preview", "account_id": "demo-bank",
                                 "format": "csv", "content": "YWJj"])
        let rows = ["new", "review", "duplicate", "new", "new"].enumerated().map {
            ["type": "import", "index": String($0.offset), "status": $0.element]
        }
        try Data("changed".utf8).write(to: url)
        #expect(file.apply(rows: rows, selected: ["4", "0"]) == [
            "action": "import_apply", "account_id": "demo-bank", "format": "csv",
            "content": "YWJj", "indices": "0,4"
        ])
        let invalid: [Set<String>] = [[], ["1"], ["0", "2"], ["5"]]
        for choice in invalid {
            #expect(file.apply(rows: rows, selected: choice) == nil)
        }
    }

    @Test func fileSizeBoundaryAndFormat() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(count: 1_048_576).write(to: url)
        let file = try FinanceBankFile(url: url, account: "demo-bank")
        #expect(file.preview["format"] == "xlsx")
        for count in [0, 1_048_577] {
            try Data(count: count).write(to: url)
            #expect(throws: FinanceBankFile.InvalidFile.size) {
                try FinanceBankFile(url: url, account: "demo-bank")
            }
        }
        #expect(throws: FinanceBankFile.InvalidFile.unsupported) {
            try FinanceBankFile(url: url.appendingPathExtension("txt"), account: "demo-bank")
        }
    }
}
