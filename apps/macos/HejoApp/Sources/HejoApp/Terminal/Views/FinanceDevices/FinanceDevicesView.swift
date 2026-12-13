import AppKit
import SwiftUI

struct FinanceDevicesView: View {
    let model: FinanceModel
    @Environment(\.palette) private var palette
    @Local private var name = ""
    @Local private var address = ""
    @Local private var secret = ""
    @Local private var notice = ""
    @Local private var pending: DeviceChange? = nil

    private struct DeviceChange: Identifiable {
        let id: String
        let name: String
        let revoke: Bool
    }

    private var endpoint: String? {
        guard var url = URLComponents(string: address, encodingInvalidCharacters: false),
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              ["", "/", "/ingest"].contains(url.path),
              (1...65535).contains(url.port ?? 443) else { return nil }
        url.path = "/ingest"
        return url.url?.absoluteString
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("기관별 수집 상태", systemImage: "antenna.radiowaves.left.and.right").font(.headline)
                    Spacer()
                    Button("계좌별 알림 출처 설정") { model.section = FinancePage.accounts.rawValue }
                }
                if model.items("connection").isEmpty {
                    Text("아직 수신한 금융 알림이 없습니다.").foregroundStyle(palette.dim)
                }
                ForEach(model.items("connection"), id: \.self) { row in
                    HStack {
                        Text(row["source"] ?? "출처 미확인").bold()
                        Spacer()
                        Text("최근 수신 " + LedgerDate.stamp(["occurred_at": row["last_received"] ?? ""]))
                            .font(.caption).foregroundStyle(palette.dim)
                        if row["status"] == "received" {
                            Label("수신됨", systemImage: "checkmark.circle")
                        } else {
                            Button("확인 필요") { model.section = FinancePage.inbox.rawValue }
                        }
                    }
                    .padding(10).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                }
                Divider()
                FinanceBankImportView(model: model)
                Divider()
                Label("기기 관리", systemImage: "iphone").font(.headline)
                Text("개인 서버에만 기기를 연결하세요. 같은 서버의 모든 사용자가 장부를 공유합니다.")
                    .foregroundStyle(palette.dim)
                HStack {
                    TextField("기기 이름", text: $name)
                    Button("기기 등록") {
                        issue(["action": "device_add", "name": name])
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !notice.isEmpty { Text(notice) }
                ForEach(model.items("device"), id: \.self) { device in
                    if let id = device["id"], let label = device["name"] {
                        HStack {
                            Label(label, systemImage: "iphone").lineLimit(1)
                            Text(String(id.prefix(8))).font(.caption.monospaced()).foregroundStyle(palette.dim)
                            Spacer()
                            if device["revoked"] == "false" {
                                Button("키 교체…") { pending = DeviceChange(id: id, name: label, revoke: false) }
                                Button("폐기…", role: .destructive) { pending = DeviceChange(id: id, name: label, revoke: true) }
                            } else {
                                Text("폐기됨").foregroundStyle(palette.dim)
                            }
                        }
                        .padding(10).background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                Divider()
                Text("단축어 수신 주소").font(.headline)
                TextField("https://example.com", text: $address)
                if let endpoint {
                    Text(endpoint).font(.body.monospaced()).textSelection(.enabled)
                } else if !address.isEmpty {
                    Text("로그인 정보나 쿼리 없이 HTTPS 주소와 선택적으로 /ingest 경로만 입력하세요.")
                }
                Text("본인이 관리하는 HTTPS 프록시 주소를 입력하세요. 주소는 저장하거나 접속하지 않습니다.")
                Text("단축어의 ‘URL의 콘텐츠 가져오기’에서 POST와 JSON을 선택하고 Authorization 헤더에 Bearer 다음 한 칸을 띄워 기기 키를 넣으세요. 카드 승인·취소와 은행 입출금만 보내고 인증·로그인 알림은 제외하세요.")
                Text("본문 필드와 서버 설정은 docs/finance-ios-shortcuts.md를 참고하세요.")
                    .foregroundStyle(palette.dim)
                HStack {
                    Button("가상 수신 테스트") {
                        notice = ""
                        Task {
                            if let rows = await model.run(["action": "test"]),
                               rows.contains(where: { $0["status"] == "test" }) {
                                notice = "받은편지함에 가상 수신 건을 추가했습니다."
                            }
                        }
                    }
                    Text("장부에 반영하지 않으며 휴대폰이나 외부 연결은 검사하지 않습니다.")
                        .foregroundStyle(palette.dim)
                }
            }.padding(4)
        }
        .alert(item: $pending) { change in
            Alert(
                title: Text(change.revoke ? "기기를 폐기할까요?" : "키를 교체할까요?"),
                message: Text("\(change.name) (\(change.id.prefix(8)))의 기존 키가 즉시 무효화됩니다."),
                primaryButton: .destructive(Text(change.revoke ? "폐기" : "교체")) {
                    if change.revoke {
                        notice = ""
                        Task { await model.run(["action": "device_revoke", "id": change.id]) }
                    } else {
                        issue(["action": "device_rotate", "id": change.id])
                    }
                },
                secondaryButton: .cancel(Text("취소"))
            )
        }
        .sheet(isPresented: Binding(get: { !secret.isEmpty }, set: { if !$0 { secret = "" } })) {
            DeviceSecretView(token: secret)
        }
        .onDisappear { secret = "" }
    }

    private func issue(_ command: [String: String]) {
        notice = ""
        Task {
            guard let rows = await model.run(command) else { return }
            guard let token = rows.first(where: { $0["type"] == "secret" })?["token"], !token.isEmpty else {
                notice = "키를 받지 못했습니다. 기기 목록을 새로고침하고 키를 교체하세요."
                return
            }
            if command["action"] == "device_add" { name = "" }
            secret = token
        }
    }
}

private struct DeviceSecretView: View {
    let token: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Local private var copiedAt: Int? = nil
    @Local private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("기기 키").font(.headline)
            Text("이 창을 닫으면 다시 볼 수 없습니다. 분실 시 키를 교체하세요.")
            Text(verbatim: token).font(.body.monospaced()).privacySensitive()
            Text("복사한 키는 60초 후 또는 창을 닫을 때 클립보드에서 지웁니다. 클립보드 기록 앱에 남을 수 있습니다.")
                .foregroundStyle(palette.dim)
            HStack {
                Button("키 복사") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    let item = NSPasteboardItem()
                    failed = !(item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
                        && item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
                        && item.setString(token, forType: .string)
                        && board.writeObjects([item]))
                    copiedAt = failed ? nil : board.changeCount
                }
                if failed { Text("복사하지 못했습니다.") }
                if copiedAt != nil { Text("복사됨") }
                Spacer()
                Button("닫기") { dismiss() }
            }
        }
        .padding(22).frame(width: 490).background(palette.room).foregroundStyle(palette.ink)
        .task(id: copiedAt) {
            guard copiedAt != nil else { return }
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            clearCopy()
        }
        .onDisappear { clearCopy() }
    }

    private func clearCopy() {
        if let copiedAt, NSPasteboard.general.changeCount == copiedAt {
            NSPasteboard.general.clearContents()
        }
        copiedAt = nil
    }
}
