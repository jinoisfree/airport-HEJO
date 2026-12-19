import AppKit
import HejoCore
import SwiftUI

@MainActor
final class VaultWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var model: VaultCoordinator?
    // 잠금 응답 전에 창을 다시 열더라도 진행 중인 직원 조회를 차단한다.
    private var headLocks: [String: Int] = [:]
    var hasOpenSheet: Bool { window?.attachedSheet != nil }
    var protectionChanged: ((Bool) -> Void)?
    private var inactive = Set<Notification.Name>()
    var protected: Bool { !inactive.isEmpty }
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

    func show(client: PluginClient?, head: String?, employee: String? = nil) {
        guard !protected else { return }
        if employee != nil, model?.head != head, !hasOpenSheet { close() }
        if let window {
            if let employee, window.attachedSheet == nil {
                model?.requestSecurity(for: employee)
            }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let client else {
            let alert = NSAlert()
            alert.messageText = "먼저 HEJO에 로그인해 주세요."
            alert.runModal()
            return
        }
        let model = VaultCoordinator(client: client, head: head)
        for profile in headLocks.keys { model.headLockChanged(profile, pending: true) }
        if let employee { model.requestSecurity(for: employee) }
        model.onAccessDenied = { [weak self, weak model] in
            guard let model, self?.model === model else { return }
            self?.close()
        }
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 720),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "HEJO Vault"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: VaultRoot(model: model))
        window.contentMinSize = NSSize(width: 960, height: 630)
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func headLockChanged(_ profile: String, pending: Bool) {
        let count = (headLocks[profile] ?? 0) + (pending ? 1 : -1)
        headLocks[profile] = count > 0 ? count : nil
        model?.headLockChanged(profile, pending: count > 0)
    }

    func close() {
        if let window, let sheet = window.attachedSheet { window.endSheet(sheet) }
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        model?.close()
        model = nil
        window?.contentView = nil
        window = nil
    }
}

struct VaultRoot: View {
    @Bindable var model: VaultCoordinator

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Label("HEJO Vault", systemImage: "lock.shield.fill")
                    .font(.title2.bold()).padding(.horizontal, 10)
                Picker("보기", selection: $model.security) {
                    Text("보관함").tag(false)
                    Text("보안과 복구").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                Button { model.security = false; model.profile = nil } label: {
                    Label("전체 보기", systemImage: "tray.2")
                }.padding(.horizontal, 8)
                Divider()
                HStack {
                    Text("직원별 금고").font(.headline)
                    Spacer()
                    if model.loadingAgents { ProgressView().controlSize(.small) }
                    Button { Task { await model.loadAgents() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }.help("직원 목록 새로고침").accessibilityLabel("직원 목록 새로고침")
                }
                if let error = model.rosterError {
                    Text(error).foregroundStyle(.secondary)
                } else if !model.loadingAgents && model.agents.isEmpty {
                    Text("등록된 직원이 없습니다.").foregroundStyle(.secondary)
                }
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
                Text("Hermes 자체 도구는 HEJO 승인 없이 로그인을 조회하고 입력할 수 있습니다.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain).padding(16).frame(width: 210).background(.bar)
            Divider()
            Group {
                if model.security {
                    if let profile = model.profile {
                        VaultSecurityView(model: model, profile: profile).id(model.securityRevision)
                    } else {
                        ContentUnavailableView("직원을 선택해 주세요", systemImage: "lock.shield",
                            description: Text("직원별 비밀번호 관리자와 복구 방법을 확인합니다."))
                    }
                } else {
                    VaultLibrary(model: model).id(model.profile)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.tint(.teal)
        .disabled(model.openingEmployee)
        .task(id: model.rosterRevision) { await model.loadAgents() }
    }
}
