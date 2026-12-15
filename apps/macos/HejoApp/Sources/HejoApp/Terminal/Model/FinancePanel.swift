import Foundation
import HejoCore
import SwiftUI

@MainActor @Observable
final class FinanceModel {
    let client: PluginClient
    let profiles: [String]
    private(set) var rows: [[String: String]] = []
    private(set) var busy = false
    private(set) var loaded = false
    var overBudget: Bool {
        guard items("settings").first?["budget_alert"] == "true",
              let row = items("summary").first(where: { $0["currency"] == "KRW" }),
              let limit = Decimal(string: row["budget"] ?? ""), limit > 0,
              let total = Decimal(string: row["total"] ?? "") else { return false }
        return total > limit
    }
    var section = "금융 홈"
    var showAddTransaction = false
    var error: String?
    private(set) var month: String
    private static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 32400)!
        return c
    }

    init(client: PluginClient, profiles: [String]) {
        self.client = client
        self.profiles = profiles
        self.month = Self.key(Date())
    }

    private static func key(_ date: Date) -> String {
        String(format: "%04d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date))
    }

    func items(_ type: String) -> [[String: String]] { rows.filter { $0["type"] == type } }

    private var revision = 0

    func observeReceipts() async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            guard !busy, loaded, error == nil else { continue }
            await readQuietly()
        }
    }

    /// 화면을 막지 않고 선택한 달의 장부를 다시 읽는다(금융 주제의 턴 완료, 되돌리기 뒤).
    /// 진행 중인 명령이 있으면 끝나기를 기다린다. 아직 처음 읽기 전이면 처음 읽기를 한다.
    func reread() async {
        while busy {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard loaded else {
            await run()
            return
        }
        await readQuietly()
    }

    /// 그 사이 달을 옮기거나 다른 명령이 돌았으면(그쪽이 다시 읽는다) 결과를 버린다.
    private func readQuietly() async {
        let expected = revision
        do {
            let snapshot = try await client.finance(["action": "snapshot", "month": month])
            guard !Task.isCancelled, revision == expected else { return }
            if rows != snapshot.rows { rows = snapshot.rows }
        } catch {
            if revision == expected && !Task.isCancelled {
                self.error = "자동 갱신이 중단됐습니다. 마지막으로 확인한 내역입니다. 새로고침하세요."
            }
        }
    }

    func move(_ offset: Int) async {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard !busy, parts.count == 2,
              let date = Self.calendar.date(from: DateComponents(year: parts[0], month: parts[1] + offset)) else { return }
        month = Self.key(date)
        rows = []
        loaded = false
        await run()
    }

    @discardableResult
    func run(_ fields: [String: String] = ["action": "snapshot"]) async -> [[String: String]]? {
        guard !busy else { return nil }
        revision += 1
        busy = true
        defer { busy = false }
        error = nil
        var result: [[String: String]]?
        do {
            if fields["action"] != "snapshot" {
                result = try await client.finance(fields).rows
                if fields["action"] == "import_preview" {
                    return Task.isCancelled ? nil : result
                }
            }
            let snapshot = try await client.finance(["action": "snapshot", "month": month])
            try Task.checkCancellation()
            rows = snapshot.rows
            loaded = true
            return result ?? rows
        } catch {
            self.error = result == nil ? "요청을 확인하지 못했습니다. 입력값과 연결 상태를 확인하고 새로고침하세요." : "저장됐지만 다시 불러오지 못했습니다. 새로고침하세요."
            return result
        }
    }
}

/// 금융 창: 왼쪽 금융 화면, 가운데 "금융 채팅" 주제 목록, 오른쪽 일반 채팅 화면(내장 금융 공간의 주제).
struct FinancePanel: View {
    let terminal: TerminalModel
    let hire: AgentHireModel?
    @Local private var desk: FinanceDesk

    init(terminal: TerminalModel, client: PluginClient, profiles: [String], hire: AgentHireModel?) {
        self.terminal = terminal
        self.hire = hire
        _desk = Local(wrappedValue: FinanceDesk(
            ledger: FinanceModel(client: client, profiles: profiles), terminal: terminal))
    }

    var body: some View {
        FinanceWorkspace(desk: desk, terminal: terminal, hire: hire)
        .overlay(alignment: .top) { if desk.ledger.busy { ProgressView().controlSize(.small) } }
        .task { await desk.open() }
        .onDisappear { desk.close() }
        .task {
            await desk.ledger.run()
            await desk.ledger.observeReceipts()
        }
    }
}

struct FinanceReportsView: View {
    let model: FinanceModel
    let followUp: (String) -> Void
    @Local private var profile = ""
    @Local private var daily = false
    @Local private var weekly = false
    @Local private var monthly = false
    @Local private var alert = false
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("결산 설정").font(.headline)
                Picker("결산 표시 이름", selection: $profile) {
                    Text("집계만 보기").tag("")
                    ForEach(Array(Set(model.profiles + [profile])).filter { !$0.isEmpty }.sorted(), id: \.self) {
                        Text($0).tag($0)
                    }
                }.frame(maxWidth: 400)
                Text("결산은 로컬에서 분석합니다. 금융 총괄은 오른쪽에서 지정하세요. 가계부는 이 서버 전체에서 공유됩니다.")
                    .font(.callout).foregroundStyle(palette.dim)
                HStack {
                    Toggle("매일", isOn: $daily)
                    Toggle("일요일", isOn: $weekly)
                    Toggle("월말", isOn: $monthly)
                    Toggle("예산 초과 알림", isOn: $alert)
                    Spacer()
                    Button("설정 저장") {
                        let fields = ["action": "configure", "profile": profile, "daily": String(daily),
                                      "weekly": String(weekly), "monthly": String(monthly), "budget_alert": String(alert)]
                        Task { await model.run(fields) }
                    }
                }
                Text("서버 실행 중 한국 시간 21시 이후 자동 집계합니다. 즉시 결산은 저장된 설정을 사용합니다.")
                    .font(.callout).foregroundStyle(palette.dim)
                Divider()
                HStack {
                    Text("지금 결산").font(.headline)
                    Spacer()
                    Button("일간") { generate("daily") }
                    Button("주간") { generate("weekly") }
                    Button("월간") { generate("monthly") }
                }
                if model.items("report").isEmpty {
                    Text("아직 생성한 보고서가 없습니다.").foregroundStyle(palette.dim)
                }
                ForEach(model.items("report"), id: \.self) { row in
                    VStack(alignment: .leading, spacing: 8) {
                        let status = ["local": "장부 집계", "analyzed": "분석 완료", "failed": "분석 실패"][row["status"] ?? ""]
                        Text([row["created_at"], row["profile"], status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption.monospaced()).foregroundStyle(palette.dim)
                        Text(row["text"] ?? "").textSelection(.enabled)
                        Button("금융 총괄에게 질문 작성…") {
                            followUp("선택한 달의 수입과 지출, 현금흐름을 알려줘")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding().background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 10))
                }
            }.padding(4)
        }
        .onAppear {
            let s = model.items("settings").first ?? [:]
            profile = s["profile"] ?? ""
            daily = s["daily"] == "true"
            weekly = s["weekly"] == "true"
            monthly = s["monthly"] == "true"
            alert = s["budget_alert"] == "true"
        }
    }

    private func generate(_ period: String) {
        Task { await model.run(["action": "report", "period": period]) }
    }
}
