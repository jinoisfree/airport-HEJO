import HejoCore
import SwiftUI

struct VaultOperation: Identifiable {
    enum Action {
        case add
        case edit(VaultItem)
        case remove(VaultItem)
    }
    let id = UUID()
    let profile: String
    let action: Action
    var isNew: Bool {
        if case .add = action { return true }
        return false
    }
}

struct VaultDraft {
    var kind = VaultKind.login
    var label = ""
    var origin = ""
    var values: [String: String] = [:]

    var fields: KeyValuePairs<String, String> {
        switch kind {
        case .login:
            ["identifier_type": "아이디 유형", "identifier": "아이디",
             "password": "비밀번호", "otp_secret": "OTP 비밀 키 (선택)"]
        case .payment:
            ["card_number": "카드 번호", "cardholder_name": "카드 명의자", "exp_month": "만료 월",
             "exp_year": "만료 연도", "cvc": "보안 코드", "billing_postal_code": "청구지 우편번호"]
        case .address:
            ["address_line1": "주소", "address_line2": "상세 주소", "city": "도시",
             "state": "시·도", "postal_code": "우편번호", "country": "국가"]
        }
    }

    var secret: [String: String]? {
        let allowed = Set(fields.map(\.key))
        let entries = values.filter { allowed.contains($0.key) && !$0.value.isEmpty }
        return entries.isEmpty ? nil : entries
    }

    var newLabel: String? { nonempty(label) }
    var newOrigin: String? {
        guard let text = nonempty(origin) else { return nil }
        guard kind == .login else { return text }
        // 로그인 링크의 경로와 추적·인증 매개변수는 공개 메타데이터에 보내지 않는다.
        let site = String(text.prefix { $0 != "?" && $0 != "#" })
        let address = site.contains("://") ? site : "https://" + site
        guard !site.contains("\\"), !site.contains(where: \.isNewline),
              var parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, !host.contains(where: \.isWhitespace),
              parts.user == nil, parts.password == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        if !site.contains("://") && !host.contains(".") && host != "localhost" { return nil }
        parts.scheme = scheme
        parts.path = ""
        return parts.url?.absoluteString
    }

    var loginHint: String? {
        guard kind == .login else { return nil }
        if newLabel == nil { return "이름을 입력하세요." }
        if newOrigin == nil {
            return nonempty(origin) == nil ? "로그인할 사이트의 주소를 입력하세요." : "로그인할 사이트의 주소를 확인하세요."
        }
        if nonempty(values["identifier_type"] ?? "") == nil { return "아이디 유형을 선택하세요." }
        if nonempty(values["identifier"] ?? "") == nil { return "아이디를 입력하세요." }
        if nonempty(values["password"] ?? "") == nil { return "비밀번호를 입력하세요." }
        return nil
    }

    var readyToAdd: Bool {
        guard newLabel != nil else { return false }
        let required: [String]
        switch kind {
        case .login: return loginHint == nil
        case .payment: required = ["card_number", "exp_month", "exp_year", "cvc"]
        case .address: required = ["address_line1", "city", "postal_code", "country"]
        }
        return required.allSatisfy { nonempty(values[$0] ?? "") != nil }
    }

    private func nonempty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct VaultEditor: View {
    let model: VaultCoordinator
    let operation: VaultOperation
    let finish: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Local private var draft = VaultDraft()
    @Local private var request: Task<Void, Never>? = nil

    private var blockedReason: String? {
        guard model.profile == operation.profile,
              model.agents.contains(where: { $0.profile == operation.profile }) else { return "직원을 다시 선택하세요." }
        if model.loading.contains(operation.profile) { return "금고를 조회하고 있습니다." }
        if operation.isNew { return draft.loginHint }
        if draft.kind == .login, !draft.origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           draft.newOrigin == nil { return "로그인할 사이트의 주소를 확인하세요." }
        return nil
    }

    private var valid: Bool {
        guard blockedReason == nil else { return false }
        switch operation.action {
        case .add:
            return draft.readyToAdd
        case .edit(let item):
            return current(item) && draft.kind.rawValue == item.kind
                && (draft.newLabel != nil || draft.newOrigin != nil || draft.secret != nil)
        case .remove(let item):
            return current(item)
        }
    }

    private func current(_ item: VaultItem) -> Bool {
        item.backend == "local" && model.items[operation.profile]?.contains(item) == true
    }

    /// 시트의 최대 높이(시험에서 고정한다). `nil`이면 지금 화면의 보이는 영역으로 정한다.
    var maxHeight: CGFloat? = nil

    var body: some View {
        // 내용이 화면보다 길면 스크롤하고, 저장·취소 버튼은 아래에 고정한다.
        VaultSheetScaffold(width: 460, maxHeight: maxHeight) {
            VStack(alignment: .leading, spacing: 16) {
                Label("\(operation.profile) · 로컬 금고", systemImage: "lock.shield").font(.headline)
                switch operation.action {
                case .remove(let item):
                    Text("‘\(item.label)’ 항목을 삭제할까요?").font(.title2.bold()).lineLimit(3)
                    LabeledContent("항목 ID", value: item.id)
                    Text("삭제한 항목은 HEJO Vault에서 복구할 수 없습니다.")
                case .add:
                    Picker("항목 추가", selection: $draft.kind) {
                        ForEach(VaultKind.allCases, id: \.self) { kind in Text(kind.title).tag(kind) }
                    }.pickerStyle(.segmented)
                    editor
                case .edit(let item):
                    Text("‘\(item.label)’ 수정").font(.title2.bold()).lineLimit(2)
                    Text("비워 둔 칸은 기존 값을 유지합니다.")
                    editor
                }
            }
        } footer: {
            switch operation.action {
            case .remove: buttons("삭제", role: .destructive)
            case .add: buttons("추가")
            case .edit: buttons("수정 저장")
            }
        }
        .disabled(request != nil).interactiveDismissDisabled(request != nil)
        .onAppear {
            if case .edit(let item) = operation.action, let kind = VaultKind(rawValue: item.kind) {
                draft.kind = kind
            }
        }
        .onChange(of: draft.kind) {
            draft.values.removeAll()
            draft.origin = ""
        }
        .onDisappear {
            draft = VaultDraft()
            request?.cancel()
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("이름과 사이트는 목록에 표시됩니다. 비밀 정보는 아래 보호된 칸에만 입력하세요.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("이름", text: $draft.label)
            TextField(draft.kind == .login ? "로그인 사이트 주소 또는 전체 링크" : "사이트 (선택)", text: $draft.origin)
                .privacySensitive()
            if draft.kind == .login, let site = draft.newOrigin {
                Text("저장할 사이트  \(site)")
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
            Divider()
            ForEach(Array(draft.fields), id: \.key) { field in
                if field.key == "identifier_type" {
                    Picker("아이디 유형", selection: Binding(
                        get: { draft.values[field.key] ?? "" },
                        set: { draft.values[field.key] = $0 }
                    )) {
                        Text(operation.isNew ? "선택하세요" : "기존 값 유지").tag("")
                        Text("이메일").tag("email")
                        Text("전화번호").tag("phone")
                        Text("사용자 이름").tag("username")
                    }
                } else {
                    SecureField(field.value, text: Binding(
                    get: { draft.values[field.key] ?? "" },
                    set: { draft.values[field.key] = $0 }
                ))
                    .privacySensitive()
                }
            }
        }.textFieldStyle(.roundedBorder)
    }

    private func buttons(_ title: String, role: ButtonRole? = nil) -> some View {
        HStack {
            if request != nil { ProgressView().controlSize(.small) }
            else if let reason = blockedReason {
                Text(reason).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(title, role: role, action: submit).buttonStyle(.borderedProminent).disabled(!valid)
        }
    }

    private func submit() {
        guard request == nil, valid else { return }
        let profile = operation.profile
        let input = draft
        draft.values.removeAll()
        request = Task {
            do {
                try Task.checkCancellation()
                switch operation.action {
                case .add:
                    guard let label = input.newLabel, let secret = input.secret else { return }
                    try await model.client.vaultAdd(profile: profile, kind: input.kind.rawValue,
                                                    label: label, origin: input.newOrigin, secret: secret)
                case .edit(let item):
                    try await model.client.vaultUpdate(profile: profile, item: item, label: input.newLabel,
                                                       origin: input.newOrigin, secret: input.secret)
                case .remove(let item):
                    try await model.client.vaultRemove(profile: profile, item: item)
                }
                model.invalidate(profile)
                if !Task.isCancelled { finish("변경을 마쳤습니다. 목록을 다시 조회해 확인하세요.") }
            } catch {
                if model.handleAccessDenied(error) { return }
                // 전송 뒤 응답이 끊겼다면 서버에서 이미 변경했을 수 있다.
                model.invalidate(profile)
                if !Task.isCancelled { finish(VaultCoordinator.message(error)) }
            }
        }
    }
}
