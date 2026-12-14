import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct FinanceBankFile {
    static let limit = 1_048_576
    let preview: [String: String]

    enum InvalidFile: Error { case unsupported, size }

    init(url: URL, account: String) throws {
        let format = url.pathExtension.lowercased()
        guard url.isFileURL, ["csv", "xlsx"].contains(format) else { throw InvalidFile.unsupported }
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw InvalidFile.unsupported
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: Self.limit + 1),
              !data.isEmpty, data.count <= Self.limit else { throw InvalidFile.size }
        preview = ["action": "import_preview", "account_id": account,
                   "format": format, "content": data.base64EncodedString()]
    }

    func apply(rows: [[String: String]], selected: Set<String>) -> [String: String]? {
        let indices = rows.compactMap { row -> String? in
            guard row["type"] == "import", row["status"] == "new",
                  let index = row["index"], selected.contains(index),
                  let number = Int(index), number >= 0, String(number) == index else { return nil }
            return index
        }
        guard !selected.isEmpty, indices.count == selected.count, Set(indices) == selected else { return nil }
        var command = preview
        command["action"] = "import_apply"
        command["indices"] = indices.joined(separator: ",")
        return command
    }
}

struct FinanceBankImportView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette
    @Local private var account = ""
    @Local private var picking = false
    @Local private var file: FinanceBankFile? = nil
    @Local private var rows: [[String: String]] = []
    @Local private var selected: Set<String> = []
    @Local private var notice = ""

    private var banks: [[String: String]] {
        model.items("account").filter { $0["kind"] == "bank" && $0["archived"] != "true" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("은행 거래 파일 대조", systemImage: "doc.text.magnifyingglass").font(.headline)
            Text("거래일시·입출금 구분·금액이 있는 CSV 또는 XLSX(최대 1 MiB)를 선택하세요. 미리보기를 위해 파일 전체를 개인 서버로 보냅니다.")
                .foregroundStyle(palette.dim)
            if banks.isEmpty {
                Text("먼저 은행 계좌를 등록하세요.")
            } else {
                HStack {
                    Picker("은행 계좌", selection: $account) {
                        Text("선택하세요").tag("")
                        ForEach(banks, id: \.self) { bank in
                            Text(bank["name"] ?? "").tag(bank["id"] ?? "")
                        }
                    }.disabled(file != nil)
                    Button("파일 선택…") { picking = true }.disabled(account.isEmpty || file != nil)
                }
            }
            if !notice.isEmpty { Text(notice) }
            if let file {
                preview(file)
            }
        }
        .disabled(model.busy)
        .fileImporter(isPresented: $picking, allowedContentTypes:
            [UTType.commaSeparatedText, UTType(filenameExtension: "xlsx")].compactMap { $0 }
        ) { result in
            do {
                let input = try FinanceBankFile(url: result.get(), account: account)
                notice = ""
                Task {
                    guard let response = await model.run(input.preview) else {
                        notice = "대조하지 못했습니다. 파일 형식과 연결을 확인하세요."
                        return
                    }
                    rows = response.filter { $0["type"] == "import" }
                    file = input
                }
            } catch FinanceBankFile.InvalidFile.size {
                notice = "비어 있지 않은 1 MiB 이하 파일을 선택하세요."
            } catch {
                notice = "파일을 열지 못했습니다. 파일 형식과 읽기 권한을 확인하세요."
            }
        }
        .onChange(of: banks) { _, updated in
            if !updated.contains(where: { $0["id"] == account }) {
                reset()
                account = ""
            }
        }
        .onDisappear { reset() }
    }

    private func preview(_ input: FinanceBankFile) -> some View {
        let available = Set(rows.filter { $0["status"] == "new" }.compactMap { $0["index"] })
        let command = input.apply(rows: rows, selected: selected)
        return VStack(alignment: .leading, spacing: 8) {
            Text("미리보기 · 전체 \(rows.count)건 중 신규 \(available.count)건")
            LazyVStack {
                ForEach(rows, id: \.self) { row in
                    if let index = row["index"] {
                        HStack {
                            if row["status"] == "new" {
                                Toggle("신규", isOn: Binding(
                                    get: { selected.contains(index) },
                                    set: { if $0 { selected.insert(index) } else { selected.remove(index) } }
                                )).toggleStyle(.checkbox)
                            } else {
                                Text(row["status"] == "duplicate" ? "중복" : "검토 필요").foregroundStyle(palette.dim)
                            }
                            Spacer()
                            Text(LedgerDate.stamp(row))
                            Text(row["kind"] == "deposit" ? "입금" : "출금")
                            Text(payment(row)).monospacedDigit()
                        }
                    }
                }
            }
            HStack {
                Button("닫기") { reset() }
                Spacer()
                Button("신규 전체 선택") { selected = available }.disabled(available.isEmpty)
                Button("선택 \(selected.count)건 반영") {
                    guard let command else { return }
                    Task {
                        if await model.run(command) != nil {
                            reset()
                            notice = "선택한 거래를 반영했습니다."
                        } else {
                            reset()
                            notice = "반영 결과를 확인하지 못했습니다. 새로고침 후 다시 대조하세요."
                        }
                    }
                }.disabled(command == nil || account != input.preview["account_id"])
            }
        }
        .padding(12).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
    }

    private func reset() {
        file = nil
        rows = []
        selected = []
        notice = ""
    }
}
