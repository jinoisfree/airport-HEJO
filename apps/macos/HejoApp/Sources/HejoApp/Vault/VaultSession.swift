import AppKit
import HejoCore
import SwiftUI

/// 설정 > 금고 탭이 보이는 금고 세션. 예전 별도 창(HEJO Vault)의 수명 규칙을 그대로 옮겼다.
/// 탭이 사라지거나, 화면 잠금·잠자기·세션 전환이 오거나, 서버 연결이 바뀌거나, 권한이 거부되면
/// 표시 정보와 진행 중인 요청을 함께 버린다(`VaultCoordinator.close()`).
@MainActor @Observable
final class VaultSession: NSObject {
    private(set) var model: VaultCoordinator?
    /// 금고가 닫혀 있는 까닭(로그인 필요·권한 거부·연결 변경). 다시 열면 지운다.
    private(set) var notice: String?
    // 잠금 응답 전에 금고를 다시 열더라도 진행 중인 직원 조회를 차단한다.
    @ObservationIgnored private var headLocks: [String: Int] = [:]
    @ObservationIgnored var protectionChanged: ((Bool) -> Void)?
    /// 탭을 다시 열 때 지금의 연결과 헤드를 읽는다. 터미널 모델이 건다.
    @ObservationIgnored var currentClient: @MainActor () -> PluginClient? = { nil }
    @ObservationIgnored var currentHead: @MainActor () -> String? = { nil }
    /// 금고 탭을 품은 창(터미널 창). 금고 시트가 열려 있는지 판단한다.
    @ObservationIgnored weak var hostWindow: NSWindow?
    private(set) var visible = false
    private var inactive = Set<Notification.Name>()
    var protected: Bool { !inactive.isEmpty }
    /// 승인 창(직원 금고 · 승인 요청)의 시트. 같은 창에 붙지만 금고의 편집·확인 시트로 세지 않는다.
    @ObservationIgnored weak var approvalWindow: NSWindow?
    /// 금고 탭이 보이는 동안 창에 붙은 시트는 승인 창이 아니면 금고의 편집·확인 시트다.
    private var openSheet: NSWindow? {
        guard visible, let sheet = hostWindow?.attachedSheet, sheet !== approvalWindow else { return nil }
        return sheet
    }
    var hasOpenSheet: Bool { openSheet != nil }

    static let loginRequired = "먼저 HEJO에 로그인해 주세요."
    static let accessDenied = "금고 권한이 확인되지 않아 닫았습니다. 연결과 로그인을 확인한 뒤 다시 열어 주세요."
    static let connectionChanged = "서버 연결이 바뀌어 금고를 닫았습니다. 다시 열어 주세요."
    private static let workspacePairs = [
        NSWorkspace.screensDidSleepNotification: NSWorkspace.screensDidWakeNotification,
        NSWorkspace.willSleepNotification: NSWorkspace.didWakeNotification,
        NSWorkspace.sessionDidResignActiveNotification: NSWorkspace.sessionDidBecomeActiveNotification
    ]
    private static let locked = Notification.Name("com.apple.screenIsLocked")
    private static let unlocked = Notification.Name("com.apple.screenIsUnlocked")

    override init() {
        super.init()
        let center = NSWorkspace.shared.notificationCenter
        for (off, on) in Self.workspacePairs {
            for name in [off, on] {
                center.addObserver(self, selector: #selector(sessionChanged(_:)), name: name, object: nil)
            }
        }
        for name in [Self.locked, Self.unlocked] {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(sessionChanged(_:)), name: name, object: nil,
                suspensionBehavior: .deliverImmediately)
        }
    }

    @objc func sessionChanged(_ notification: Notification) {
        let name = notification.name
        let wasProtected = protected
        // 화면이 켜져도 세션 잠금과 시스템 잠자기가 각각 해제될 때까지 기다린다.
        if name == Self.locked || Self.workspacePairs[name] != nil {
            inactive.insert(name)
        } else if name == Self.unlocked {
            inactive.remove(Self.locked)
        } else if let pair = Self.workspacePairs.first(where: { $0.value == name }) {
            inactive.remove(pair.key)
        }
        guard protected != wasProtected else { return }
        if protected { close() }
        protectionChanged?(protected)
    }

    /// 금고를 준비한다. 화면은 설정 > 금고 탭이 보인다(여는 쪽이 탭으로 이동한다).
    /// `employee`가 있으면 그 직원의 보안 화면을 고른다(헤드 승인 화면에서 연다).
    func show(client: PluginClient?, head: String?, employee: String? = nil) {
        guard !protected else { return }
        if employee != nil, model?.head != head, !hasOpenSheet { close() }
        if let model {
            if let employee, !hasOpenSheet {
                model.requestSecurity(for: employee)
            }
            return
        }
        guard let client else {
            notice = Self.loginRequired
            return
        }
        let model = VaultCoordinator(client: client, head: head)
        for profile in headLocks.keys { model.headLockChanged(profile, pending: true) }
        if let employee { model.requestSecurity(for: employee) }
        model.onAccessDenied = { [weak self, weak model] in
            guard let self, let model, self.model === model else { return }
            self.close()
            self.notice = Self.accessDenied
        }
        notice = nil
        self.model = model
    }

    /// 지금의 연결과 헤드로 연다(탭이 나타날 때·'다시 열기').
    func open() {
        show(client: currentClient(), head: currentHead())
    }

    func headLockChanged(_ profile: String, pending: Bool) {
        let count = (headLocks[profile] ?? 0) + (pending ? 1 : -1)
        headLocks[profile] = count > 0 ? count : nil
        model?.headLockChanged(profile, pending: count > 0)
    }

    /// 금고 탭이 화면에 나타났다.
    func appear(in window: NSWindow? = nil) {
        if let window { hostWindow = window }
        visible = true
        if model == nil { open() }
    }

    /// 금고 탭이 화면에서 사라졌다(다른 탭·채팅으로 이동). 예전 창 닫기와 같이 모두 버린다.
    func disappear() {
        visible = false
        close()
        notice = nil
    }

    /// 금고를 닫는다. `reason`은 열려 있던 금고를 닫았을 때만 탭에 안내로 남긴다.
    func close(reason: String? = nil) {
        guard let model else { return }
        if let sheet = openSheet { hostWindow?.endSheet(sheet) }
        model.close()
        self.model = nil
        if let reason { notice = reason }
    }
}

struct VaultRoot: View {
    @Bindable var model: VaultCoordinator
    /// 이 폭보다 좁으면 직원 목록을 위쪽 선택기로 바꾼다.
    static let compactWidth: CGFloat = 820

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < Self.compactWidth
            Group {
                if compact {
                    VStack(spacing: 0) {
                        topBar
                        Divider()
                        content(compact: true)
                    }
                } else {
                    HStack(spacing: 0) {
                        sidebar
                        Divider()
                        content(compact: false)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .tint(.teal)
        .disabled(model.openingEmployee)
        .task(id: model.rosterRevision) { await model.loadAgents() }
    }

    private var viewPicker: some View {
        Picker("보기", selection: $model.security) {
            Text("보관함").tag(false)
            Text("보안과 복구").tag(true)
        }.pickerStyle(.segmented).labelsHidden()
    }

    private var refreshButton: some View {
        Button { Task { await model.loadAgents() } } label: {
            Image(systemName: "arrow.clockwise")
        }.help("직원 목록 새로고침").accessibilityLabel("직원 목록 새로고침")
    }

    @ViewBuilder private var rosterStatus: some View {
        if let error = model.rosterError {
            Text(error).foregroundStyle(.secondary)
        } else if !model.loadingAgents && model.agents.isEmpty {
            Text("등록된 직원이 없습니다.").foregroundStyle(.secondary)
        }
    }

    private var hermesCaption: some View {
        Text("Hermes 자체 도구는 HEJO 승인 없이 로그인을 조회하고 입력할 수 있습니다.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// 좁은 폭: 보기 전환과 직원 선택을 위쪽 한 줄에 둔다.
    private var topBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                viewPicker.frame(maxWidth: 220)
                Picker("직원", selection: $model.profile) {
                    Text("전체 직원").tag(nil as String?)
                    ForEach(model.agents) { agent in
                        Text(agent.displayName == agent.profile ? agent.profile : "\(agent.displayName) · \(agent.profile)")
                            .tag(Optional(agent.profile))
                    }
                }
                .frame(maxWidth: 280)
                .accessibilityIdentifier("vault.employeePicker")
                if model.loadingAgents { ProgressView().controlSize(.small) }
                refreshButton.buttonStyle(.borderless)
                Spacer(minLength: 0)
            }
            rosterStatus
            hermesCaption
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    /// 넓은 폭: 왼쪽 좁은 직원 목록.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            viewPicker
            Button { model.security = false; model.profile = nil } label: {
                Label("전체 보기", systemImage: "tray.2")
            }.padding(.horizontal, 8)
            Divider()
            HStack {
                Text("직원별 금고").font(.headline)
                Spacer()
                if model.loadingAgents { ProgressView().controlSize(.small) }
                refreshButton
            }
            rosterStatus
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(model.agents) { agent in
                        Button { model.profile = agent.profile } label: {
                            HStack {
                                Image(systemName: model.head == agent.profile ? "crown" : "person")
                                VStack(alignment: .leading) {
                                    Text(agent.displayName).fontWeight(.medium)
                                    Text(agent.profile).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1)
                                Spacer()
                                if model.loading.contains(agent.profile) { ProgressView().controlSize(.small) }
                                if let count = model.items[agent.profile]?.count {
                                    Text(String(count)).monospacedDigit()
                                }
                            }.padding(9).contentShape(Rectangle())
                                .background(Color.teal.opacity(model.profile == agent.profile ? 0.18 : 0),
                                            in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            hermesCaption
        }
        .buttonStyle(.plain).padding(14).frame(width: 200).background(.bar)
    }

    @ViewBuilder private func content(compact: Bool) -> some View {
        Group {
            if model.security {
                if let profile = model.profile {
                    VaultSecurityView(model: model, profile: profile).id(model.securityRevision)
                } else {
                    ContentUnavailableView("직원을 선택해 주세요", systemImage: "lock.shield",
                        description: Text("직원별 비밀번호 관리자와 복구 방법을 확인합니다."))
                }
            } else {
                VaultLibrary(model: model, compact: compact).id(model.profile)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
