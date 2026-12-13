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
            let expected = revision
            do {
                let snapshot = try await client.finance(["action": "snapshot", "month": month])
                guard !Task.isCancelled, revision == expected else { continue }
                if rows != snapshot.rows { rows = snapshot.rows }
            } catch {
                if revision == expected && !Task.isCancelled {
                    self.error = "자동 갱신이 중단됐습니다. 마지막으로 확인한 내역입니다. 새로고침하세요."
                }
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

struct FinancePanel: View {
    let followUp: (String) -> Void
    @Local private var model: FinanceModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Local private var tab = "요약"

    init(client: PluginClient, profiles: [String], followUp: @escaping (String) -> Void) {
        self.followUp = followUp
        _model = Local(wrappedValue: FinanceModel(client: client, profiles: profiles))
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label("개인 가계부", systemImage: "creditcard").font(.headline)
                Spacer()
                Button { Task { await model.move(-1) } } label: { Image(systemName: "chevron.left") }
                Text(model.month).monospacedDigit()
                Button { Task { await model.move(1) } } label: { Image(systemName: "chevron.right") }
                Button { Task { await model.run() } } label: { Image(systemName: "arrow.clockwise") }
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("화면", selection: $tab) {
                ForEach(["요약", "금융기관", "거래", "결제 예정", "받은편지함", "결산", "기기"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if let error = model.error { Text(error).foregroundStyle(.red) }
            if model.overBudget {
                Label("선택한 달의 원화 지출이 예산을 초과했습니다.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
            }
            Group {
                if model.loaded {
                    switch tab {
                    case "금융기관": FinanceAccountsView(model: model)
                    case "결제 예정": FinanceBillingView(model: model)
                    case "거래": FinanceTransactionsView(model: model)
                    case "받은편지함": FinanceInboxView(model: model)
                    case "기기": FinanceDevicesView(model: model)
                    case "결산": FinanceReportsView(model: model, followUp: followUp)
                    default: FinanceDashboardView(model: model)
                    }
                } else if model.busy { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(22).frame(width: 820, height: 590)
        .background(palette.room).foregroundStyle(palette.ink)
        .disabled(model.busy)
        .overlay(alignment: .top) { if model.busy { ProgressView().controlSize(.small) } }
        .task {
            await model.run()
            await model.observeReceipts()
        }
    }
}

private struct FinanceReportsView: View {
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
                Picker("담당 직원", selection: $profile) {
                    Text("집계만 보기").tag("")
                    ForEach(Array(Set(model.profiles + [profile])).filter { !$0.isEmpty }.sorted(), id: \.self) {
                        Text($0).tag($0)
                    }
                }.frame(maxWidth: 400)
                Text("직원을 지정하면 결산 시 지출 집계가 해당 직원의 Hermes 세션으로 전송됩니다. 가계부는 이 서버 전체에서 공유됩니다.")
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
                        let status = ["local": "장부 집계", "analyzed": "직원 분석 완료", "failed": "직원 분석 실패"][row["status"] ?? ""]
                        Text([row["created_at"], row["profile"], status].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption.monospaced()).foregroundStyle(palette.dim)
                        Text(row["text"] ?? "").textSelection(.enabled)
                        if !model.profiles.isEmpty {
                            Button("새 주제에서 보고서로 질문 작성…") {
                                let name = row["profile"] ?? ""
                                let recipient = model.profiles.contains(name) ? "@\(name) " : ""
                                followUp(recipient + "다음 결산 자료를 참고해 주세요.\n\n" + (row["text"] ?? "") + "\n\n질문: ")
                            }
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
