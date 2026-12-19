import HejoCore
import SwiftUI

enum VaultKind: String, CaseIterable {
    case login, payment, address

    var title: String {
        switch self {
        case .login: "로그인"
        case .payment: "카드"
        case .address: "주소"
        }
    }

    var icon: String {
        switch self {
        case .login: "key"
        case .payment: "creditcard"
        case .address: "mappin.and.ellipse"
        }
    }
}

struct VaultRow: Identifiable {
    let profile: String
    let item: VaultItem
    let kind: VaultKind
    let source: String

    // 같은 ID를 쓰는 다른 직원이나 외부 관리자의 항목과 선택·즐겨찾기를 공유하지 않는다.
    static func prefix(_ profile: String) -> String { "\(profile.utf8.count):\(profile):" }
    var id: String { "\(Self.prefix(profile))\(item.backend):\(item.id)" }
    var editable: Bool { item.backend == "local" }

    init?(profile: String, item: VaultItem) {
        guard let kind = VaultKind(rawValue: item.kind) else { return nil }
        if item.backend == "local" {
            source = "로컬"
        } else {
            guard let manager = VaultManager(rawValue: item.backend) else { return nil }
            source = manager.title
        }
        self.profile = profile
        self.item = item
        self.kind = kind
    }
}

struct VaultFilter {
    var query = ""
    var kind: VaultKind?
    var starred = false
    var exactDomain = false

    // 검색 결과는 승인 근거로 쓰지 않는다. 입력은 포트·경로가 없는 호스트만 받는다.
    private func matchesDomain(_ query: String, origin: String) -> Bool {
        guard !query.isEmpty, query.utf8.allSatisfy({ $0 < 128 }),
              query.wholeMatch(of: /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*/) != nil,
              let url = URLComponents(string: origin.contains("://") ? origin : "https://" + origin),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.percentEncodedHost, !host.contains("%") else { return false }
        return host.lowercased() == query.lowercased()
    }

    func rows(_ items: [String: [VaultItem]], profile: String?, favorites: Set<String>) -> [VaultRow] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let owners = profile.map { [$0] } ?? items.keys.sorted()
        return owners.flatMap { owner in
            (items[owner] ?? []).compactMap { item -> VaultRow? in
                guard let row = VaultRow(profile: owner, item: item),
                      kind == nil || row.kind == kind,
                      !starred || favorites.contains(row.id) else { return nil }
                if exactDomain { return matchesDomain(search, origin: item.origin) ? row : nil }
                let fields = [owner, item.label, item.origin, row.source, row.kind.title]
                return search.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(search) } ? row : nil
            }
        }
    }
}

/// 보관함과 보안 화면에서 같은 범위의 동의를 받는다.
struct VaultListConsentButton: View {
    let model: VaultCoordinator
    let profile: String
    var onConfirmed: () -> Void = {}
    @Local private var consent: VaultCoordinator.ListConsent? = nil

    var body: some View {
        Button(model.items[profile] == nil && model.errors[profile] == nil ? "목록 조회" : "다시 조회") {
            consent = model.requestList(for: profile)
        }
        .disabled(model.loadingAgents || model.loading.contains(profile) || model.isChangingSecurity(profile))
        .alert("\(profile) 직원 금고를 조회할까요?", isPresented: Binding(
            get: { consent != nil && consent == model.pendingConsent },
            set: { if !$0 { consent = nil } }
        ), presenting: consent) { ticket in
            Button("한 번 조회") {
                if model.confirmList(ticket) { onConfirmed() }
            }
            Button("취소", role: .cancel) { model.dismissList(ticket) }
        } message: { _ in
            Text("모든 활성 출처를 읽습니다. Chrome·Brave의 실제 프로필이 실행되거나 플러그인이 호출될 수 있습니다. 45초가 지나거나 조회를 취소해도 서버 작업은 계속될 수 있습니다.")
        }
        .onDisappear { if let consent { model.dismissList(consent) } }
    }
}

struct VaultLibrary: View {
    let model: VaultCoordinator
    /// 설정 탭이 좁을 때 검색 줄을 두 줄로 나누고 목록 열을 줄인다.
    var compact = false
    @Local private var filter = VaultFilter()
    @Local private var selection: String? = nil
    @Local private var operation: VaultOperation? = nil
    @Local private var notice: String? = nil

    private let accent = Color(red: 0.04, green: 0.44, blue: 0.43)

    var body: some View {
        let rows = filter.rows(model.items, profile: model.profile, favorites: model.favorites)
        VStack(alignment: .leading, spacing: 14) {
            header
            status
            if compact {
                HStack(spacing: 12) { searchField; domainToggle }
                HStack(spacing: 12) { kindPicker; starToggle; Spacer(minLength: 0) }
            } else {
                HStack(spacing: 12) { searchField; domainToggle; kindPicker; starToggle }
            }
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("보관함  \(rows.count)").font(.headline).padding(14)
                    Divider()
                    if rows.isEmpty {
                        Text(emptyText).foregroundStyle(.secondary).padding()
                        Spacer()
                    } else {
                        List(rows, selection: $selection) { row in
                            HStack {
                                Image(systemName: row.kind.icon).frame(width: 24)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.item.label).fontWeight(.medium)
                                    Text("\(row.profile) · \(row.source)").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if model.favorites.contains(row.id) {
                                    Image(systemName: "star.fill").accessibilityLabel("즐겨찾기")
                                }
                            }
                            .lineLimit(1).padding(.vertical, 6)
                        }
                        .listStyle(.inset)
                    }
                }
                .frame(minWidth: compact ? 210 : 245, idealWidth: compact ? 250 : 295, maxWidth: compact ? 300 : 360,
                       maxHeight: .infinity, alignment: .topLeading)
                Divider()
                if let row = rows.first(where: { $0.id == selection }) {
                    detail(row)
                } else {
                    ContentUnavailableView("항목을 선택하세요", systemImage: "lock.doc")
                }
            }
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
            Label(VaultBrowser.fillUnavailableReason, systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).tint(accent)
        .sheet(item: $operation) { action in
            VaultEditor(model: model, operation: action) { message in
                selection = nil
                notice = message
                operation = nil
            }
        }
    }

    private var searchField: some View {
        TextField(filter.exactDomain ? "HTTPS 도메인" : "직원, 이름, 사이트 검색", text: $filter.query)
            .textFieldStyle(.roundedBorder)
    }

    private var domainToggle: some View {
        Toggle("도메인 일치", isOn: $filter.exactDomain).toggleStyle(.button)
    }

    private var kindPicker: some View {
        Picker("유형", selection: $filter.kind) {
            Text("전체").tag(nil as VaultKind?)
            ForEach(VaultKind.allCases, id: \.self) { kind in
                Text(kind.title).tag(Optional(kind))
            }
        }
        .labelsHidden().pickerStyle(.segmented).frame(width: 260)
    }

    private var starToggle: some View {
        Toggle(isOn: $filter.starred) {
            Label("즐겨찾기", systemImage: filter.starred ? "star.fill" : "star")
        }
        .toggleStyle(.button)
    }

    private var header: some View {
        HStack {
            Text(model.profile ?? "전체 직원").lineLimit(1).font(.title2.bold())
            Spacer()
            if model.profile == nil { VaultLockAllButton(model: model) }
            if let profile = model.profile {
                if model.isChangingSecurity(profile) {
                    ProgressView().controlSize(.small)
                    Text("보안 설정 변경 중")
                } else if model.loading.contains(profile) {
                    ProgressView().controlSize(.small)
                    Button("조회 취소") {
                        model.cancel(profile)
                        notice = "조회를 취소했습니다. 서버 작업은 계속될 수 있습니다."
                    }
                } else {
                    VaultListConsentButton(model: model, profile: profile) {
                        notice = nil
                        selection = nil
                    }
                    Button("항목 추가", systemImage: "plus") {
                        operation = VaultOperation(profile: profile, action: .add)
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if let profile = model.profile {
            if model.loading.contains(profile) {
                Text("조회 중 · 45초 후 대기를 종료합니다. 취소해도 서버 작업은 계속될 수 있습니다.")
            } else if let error = model.errors[profile] {
                Label(error, systemImage: "exclamationmark.triangle")
                HStack {
                    Text("한 출처의 오류로 전체 조회가 실패할 수 있습니다. 연결을 확인한 후 다시 조회하세요.")
                    Button("연결 상태 확인") { model.security = true }
                }.font(.callout)
            } else if let notice {
                Text(notice)
            }
            if model.items[profile] != nil {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("최근 조회 결과").bold()
                        ForEach(VaultManager.allCases, id: \.self) { manager in
                            if let count = model.returnedCount(for: manager, profile: profile) {
                                Text("\(manager.title) \(count)건")
                            }
                        }
                        Button("연결 상태 확인") { model.security = true }
                    }
                    Text("검색 전 항목 수입니다. 0건이면 항목이 없거나 출처에서 응답을 받지 못했을 수 있습니다.")
                        .foregroundStyle(.secondary)
                }.font(.callout).privacySensitive()
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("조회에 동의한 직원의 결과만 표시합니다. 조회하거나 추가하려면 직원을 선택하세요.")
                if !model.errors.isEmpty {
                    Text("조회 실패 · \(model.errors.keys.sorted().joined(separator: ", "))").lineLimit(1)
                }
                if !model.loading.isEmpty {
                    Text("조회 중 · \(model.loading.sorted().joined(separator: ", "))").lineLimit(1)
                }
            }.font(.callout).foregroundStyle(.secondary)
        }
    }

    private var emptyText: String {
        let lists = model.profile.map { [model.items[$0]].compactMap { $0 } } ?? Array(model.items.values)
        if lists.isEmpty { return "조회한 목록이 없습니다." }
        return lists.allSatisfy(\.isEmpty) ? "표시할 항목이 없습니다." : "조건에 맞는 항목이 없습니다."
    }

    private func detail(_ row: VaultRow) -> some View {
        let starred = model.favorites.contains(row.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Label(row.kind.title, systemImage: row.kind.icon).font(.headline).foregroundStyle(accent)
                    Spacer()
                    Button(starred ? "즐겨찾기 해제" : "즐겨찾기 추가", systemImage: starred ? "star.fill" : "star") {
                        if starred { model.favorites.remove(row.id) } else { model.favorites.insert(row.id) }
                    }.labelStyle(.iconOnly)
                }
                Text(row.item.label).font(.title2.bold())
                Divider()
                LabeledContent("직원", value: row.profile)
                LabeledContent("출처", value: row.source)
                LabeledContent("사이트", value: row.item.origin.isEmpty ? "미지정" : row.item.origin)
                if row.editable { LabeledContent("항목 ID", value: row.item.id) }
                Divider()
                if !row.editable {
                    Text("읽기 전용 · \(row.source)에서 변경하세요.").foregroundStyle(.secondary)
                } else if model.profile != row.profile {
                    Button("직원 금고 열기") { model.profile = row.profile }
                } else {
                    HStack {
                        Button("수정") { operation = VaultOperation(profile: row.profile, action: .edit(row.item)) }
                        Button("삭제", role: .destructive) {
                            operation = VaultOperation(profile: row.profile, action: .remove(row.item))
                        }
                    }
                }
            }.padding(20)
        }.frame(maxWidth: .infinity)
    }
}
