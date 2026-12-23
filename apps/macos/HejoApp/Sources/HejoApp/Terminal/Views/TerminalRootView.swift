// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 터미널 화면 전체: 위쪽 막대, 왼쪽 GATES, 무빙워크, 가운데, 아래 활주로, 오른쪽 채팅(시안 v23의 영역·순서).
struct TerminalRootView: View {
    @Bindable var model: TerminalModel
    @Environment(\.colorScheme) private var colorScheme
    @Local private var finance: TerminalFinanceSheet?
    @Local private var showConnectionNotice = false

    var body: some View {
        let palette = TerminalPalette.make(isDark: colorScheme == .dark)
        Group {
            if model.presentation.mode == .light {
                LightTerminalView(model: model)
            } else {
                fullTerminal
                    .frame(minWidth: TerminalWindowPolicy.minimumContentSize().width,
                           minHeight: TerminalWindowPolicy.minimumContentSize().height)
            }
        }
        .alert("Hermes에 연결한 뒤 가계부를 열 수 있어요.", isPresented: $showConnectionNotice) {
            Button("확인", role: .cancel) {}
        }
        .onChange(of: model.phase) { _, _ in finance = nil }
        // 설정(관제실 탭)에서 헤드를 바꾸고 돌아오면 관제실 칸·관제실 구성원을 다시 읽는다.
        .onChange(of: model.navigation.showingSettings) { _, showing in if !showing { Task { await model.refreshHead() } } }
        // 금융 창은 일반 채팅 모델이 내장 금융 공간을 고른 상태로 돈다. 일반 프로젝트로 넘어가면('내 답 필요' 이동 등) 닫고,
        // 금융 공간이 골라지면('내 답 필요'가 금융 주제일 때) 연다.
        .onChange(of: model.selectedProjectID) { _, _ in syncFinance() }
        .onChange(of: model.isFinanceSelected) { _, _ in syncFinance() }
        .environment(\.palette, palette)
        .environment(\.agentAvatars, model.avatars)
        .appliesMotionPolicy(of: model)   // S5: 동작 줄이기 설정을 활주로·회전 빛·반짝임에 전달
        .foregroundStyle(palette.ink)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(0.08), lineWidth: 1))
    }

    private var fullTerminal: some View {
        // 10단계 추가 3: 창 너비에서 가운데·채팅 너비를 계산한다(채팅 너비는 사용자가 손잡이로 정한 값, 창이 바뀌면 가운데가 늘고 준다).
        GeometryReader { proxy in
            let windowWidth = proxy.size.width
            let settings = model.navigation.showingSettings
            let memory = model.showingHeadMemory && model.phase.isConnected
            let skills = model.showingSkillMarket && !settings && finance == nil
            let hidden = settings || finance != nil || memory || skills
            let blocked = model.phase.isConnected && model.overlay != nil
            ZStack(alignment: .top) {
                GridBackground()
                VStack(spacing: 0) {
                    TopBarView(model: model, showingFinance: finance != nil, showingSkills: skills, openFinance: {
                        if !blocked { select(.finance) }
                    })
                    if model.phase.isConnected, !model.isHeadSelected || hidden,
                       !model.vaultApproval.items.isEmpty {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            if let pending = model.vaultApproval.pendingSummary(at: Int(context.date.timeIntervalSince1970)) {
                                Button {
                                    select(.chat)
                                    Task { await model.enterHead() }
                                } label: {
                                    Label("헤드에서 금고 승인 요청 \(pending.count)건 확인 · 가장 빠른 만료까지 \(VaultApprovalRequest.remainingText(pending.seconds))",
                                          systemImage: "lock.shield").monospacedDigit()
                                }
                                .buttonStyle(.bordered).disabled(blocked)
                                .accessibilityIdentifier("vault.pending.openHead")
                            }
                        }
                    }
                    HStack(alignment: .top, spacing: 0) {
                        TerminalNavigationRail(selection: finance != nil ? .finance : settings ? .settings : skills ? .skills : .chat, select: select)
                            .disabled(blocked)
                            .padding(.vertical, 16)
                        ZStack {
                            // 비활성 상태에도 같은 채팅 뷰와 스크롤 위치를 유지한다.
                            chat(windowWidth: windowWidth)
                                // AppKit의 드롭 검색은 SwiftUI의 투명도와 클릭 차단을 무시한다.
                                // 크기와 스크롤 상태를 유지한 채 창의 드롭 영역 밖에 배치한다.
                                .offset(x: hidden ? windowWidth : 0)
                                .disabled(hidden || !model.phase.isConnected)
                                .allowsHitTesting(!hidden && model.phase.isConnected)
                                .accessibilityHidden(hidden || !model.phase.isConnected)
                            if let sheet = finance {
                                FinancePanel(terminal: model, client: sheet.client, profiles: sheet.profiles,
                                             hire: model.navigation.context?.hire).id(sheet.id)
                            } else if settings, let context = model.navigation.context {
                                SettingsRootView(context: context)
                                    .padding(.top, 16)
                                    .padding(.trailing, TerminalColumnLayout.rightInset)
                                    .padding(.bottom, 24)
                            } else if skills, model.phase.isConnected, let market = model.skillMarket {
                                SkillMarketView(model: market)
                                    .padding(.top, 16)
                                    .padding(.trailing, TerminalColumnLayout.rightInset)
                                    .padding(.bottom, 24)
                            } else if memory {
                                // 관제 기록부(헤드 기억 화면): 채팅 칸 자리를 덮는다. 닫으면 보던 채팅으로 돌아온다.
                                HeadMemoryPanel(terminal: model)
                            } else {
                                ConnectionGateView(model: model)
                            }
                        }
                    }
                }
                OverlayHost(model: model)
            }
            .onChange(of: windowWidth, initial: true) { _, width in model.resizeTerminal(contentWidth: width) }
        }
    }

    private func syncFinance() {
        guard model.presentation.mode == .full else { return }
        if model.isFinanceSelected {
            if finance == nil {
                model.navigation.showChat()
                finance = TerminalFinanceSheet(model)
            }
        } else {
            finance = nil
        }
    }

    /// 금융 창을 닫는다: 일반 채팅을 금융 창에 들어가기 전에 보던 프로젝트·주제로 되돌린다.
    private func closeFinance() {
        finance = nil
        model.leaveFinance()
    }

    private func select(_ item: TerminalNavigationRail.Item) {
        // 스킬 장터에서 쓰던 키나 글이 있으면 먼저 묻는다.
        if item != .skills, model.showingSkillMarket, let market = model.skillMarket {
            market.requestLeave { open(item) }
        } else {
            open(item)
        }
    }

    private func open(_ item: TerminalNavigationRail.Item) {
        if item != .skills { model.closeSkillMarket() }
        switch item {
        case .chat: closeFinance(); model.closeHeadMemory(); model.navigation.showChat()
        case .settings: closeFinance(); model.navigation.openSettings()
        case .skills:
            closeFinance()
            model.closeHeadMemory()
            model.navigation.showChat()
            model.openSkillMarket()
        case .finance:
            guard finance == nil else { return }
            model.closeHeadMemory()
            model.navigation.showChat()
            finance = TerminalFinanceSheet(model)
            showConnectionNotice = finance == nil
        }
    }

    private func chat(windowWidth: CGFloat) -> some View {
        let columns = model.columns(windowWidth: windowWidth)
        return HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: TerminalColumnLayout.columnGap) {
                    GatesView(model: model).frame(width: TerminalColumnLayout.gatesWidth)
                    // 무빙워크는 커지면 가운데 영역 위로 겹쳐 뜨므로 그 위에 그린다.
                    MovingBeltView(model: model).frame(width: TerminalColumnLayout.movingWalkWidth).zIndex(1)
                    CenterView(model: model).frame(width: columns.center)
                }
                RunwayView(model: model).frame(width: columns.runway, height: RunwayLayout.height)
            }
            ChatWidthHandle(model: model, windowWidth: windowWidth)
            ChatView(model: model).frame(width: columns.chat)
        }
        .padding(.top, 16)
        .padding(.trailing, TerminalColumnLayout.rightInset)
        .padding(.bottom, 24)
    }
}

/// 금융 화면에는 연결과 담당 후보만 전달한다.
struct TerminalFinanceSheet: Identifiable {
    let id = UUID()
    let client: PluginClient
    let profiles: [String]

    @MainActor init?(_ model: TerminalModel) {
        guard model.phase.isConnected, let client = model.pluginClient else { return nil }
        self.client = client
        profiles = model.selectedProject?.members.map(\.profile) ?? []
    }
}

// MARK: 위쪽 막대

private struct FinanceQuestionCount: View {
    let client: PluginClient
    let open: () -> Void
    @Local private var count = 0

    var body: some View {
        HStack {
            if count > 0 {
                Button("모아 질문 \(count)", action: open)
                    .help("금융 화면에서 입금 출처 확인")
            }
        }
        .task {
            while !Task.isCancelled {
                let result = try? await client.finance(.questionCount)
                guard !Task.isCancelled else { return }
                count = Int(result?.rows.first?["count"] ?? "") ?? 0
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }
}

struct TopBarView: View {
    let model: TerminalModel
    var showingFinance = false
    var showingSkills = false
    var openFinance: (() -> Void)? = nil
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 16) {
            // 빨강(닫기 T2)·노랑(이전 크기 T7)·초록(최대화 T6). macOS 신호등과 같은 순서이고 원끼리 8pt다.
            HStack(spacing: 8) {
                Button { model.submit(.closeTerminal) } label: {
                    Circle().fill(Color(hex: 0xFF5F57)).frame(width: 12, height: 12)
                }
                .buttonStyle(.hejo)
                .help("터미널 닫기")
                .accessibilityLabel("터미널 닫기")

                Button { model.submit(.restoreTerminalSize) } label: {
                    Circle().fill(Color(hex: 0xFEBC2E)).frame(width: 12, height: 12)
                }
                .buttonStyle(.hejo)
                .help("이전 크기로")
                .accessibilityLabel("이전 크기로")

                Button { model.submit(.maximizeTerminal) } label: {
                    Circle().fill(Color(hex: 0x28C840)).frame(width: 12, height: 12)
                }
                .buttonStyle(.hejo)
                .help("창 최대화")
                .accessibilityLabel("창 최대화")
            }

            HStack(spacing: 0) {
                Text("HEJO").font(.system(size: 15, weight: .bold))
                Text(".").font(.system(size: 15, weight: .bold)).foregroundStyle(palette.accent)
                Text(" 터미널").font(.system(size: 15, weight: .bold))
            }

            if model.presentation.mode == .light {
                Spacer(minLength: 0)
                Button { model.submit(.toggleLightPin) } label: {
                    Image(systemName: model.presentation.pinned ? "pin.fill" : "pin")
                        .foregroundStyle(model.presentation.pinned ? palette.accent : palette.ink)
                        .frame(width: 28, height: 30)
                }
                .buttonStyle(.hejo)
                .help(model.presentation.pinned ? "고정 해제" : "항상 위에 표시")
                .accessibilityLabel("항상 위에 표시")
                .accessibilityValue(model.presentation.pinned ? "켬" : "끔")
                .accessibilityIdentifier("terminal.light.pin")
            } else {
                if showingFinance {
                    Text("금융").foregroundStyle(palette.accent)
                } else if showingSkills {
                    Text("스킬 장터").foregroundStyle(palette.accent)
                } else if model.navigation.showingSettings, let context = model.navigation.context {
                    SettingsCrumb(navigation: context.navigation)
                } else {
                    crumb
                }

                Spacer(minLength: 8)

                if !showingFinance, model.phase.isConnected, let client = model.pluginClient, let openFinance {
                    FinanceQuestionCount(client: client, open: openFinance)
                }
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    Text(TerminalFormat.clock(timeline.date))
                        .font(.mono(15, .medium))
                        .foregroundStyle(palette.accent)
                }

                connection

                attention
            }
            modeButton
        }
        .padding(.horizontal, 24)
        .frame(height: 56)
        .background(palette.background.opacity(0.88))
        .overlay(alignment: .bottom) { Rectangle().fill(palette.line2).frame(height: 1) }
        .background(WindowDragHandle())
    }

    private var modeButton: some View {
        let light = model.presentation.mode == .light
        let title = light ? "전체 모드로 전환" : "라이트 모드로 전환"
        return Button { model.submit(.switchTerminalMode) } label: {
            Image(systemName: light ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                .frame(width: 28, height: 30)
        }
        .buttonStyle(.hejo)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("terminal.mode")
        .disabled(model.overlay != nil || model.presentation.switching)
    }

    /// 경로 `프로젝트 › 주제`. 아직 고른 것이 없으면 안내.
    private var crumb: some View {
        HStack(spacing: 8) {
            if let project = model.selectedProject {
                let code = model.gateLabel(of: project.id)
                (Text(code + " " + project.name).fontWeight(.semibold).foregroundStyle(palette.ink))
                if let topic = model.selectedTopic {
                    Text("›").foregroundStyle(palette.dim)
                    Text(topic.title).fontWeight(.semibold).foregroundStyle(palette.ink).lineLimit(1)
                }
            } else {
                Text("프로젝트를 고르세요").foregroundStyle(palette.dim)
            }
        }
        .lineLimit(1)
    }

    private var connection: some View {
        let text = model.connectionText
        return HStack(spacing: 6) {
            Circle().fill(color(for: text.tone)).frame(width: 6, height: 6)
            Text(text.label)
        }
        .font(.system(size: 12))
        .foregroundStyle(palette.dim)
        .accessibilityElement(children: .combine)
    }

    private func color(for tone: ConnectionStatusText.Tone) -> Color {
        switch tone {
        case .ok: return palette.ok
        case .neutral: return palette.dim
        case .warning: return palette.accent
        case .error: return TerminalPalette.error
        }
    }

    private var attention: some View {
        let count = model.attentionCount
        return Button {
            let jump: @MainActor () -> Void = {
                model.navigation.showChat()
                model.submit(.jumpToNextAttention)
            }
            if model.showingSkillMarket, let market = model.skillMarket { market.requestLeave(jump) } else { jump() }
        } label: {
            Text("내 답 필요 \(count)")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(count > 0 ? TerminalPalette.amberInk : palette.dim)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(count > 0 ? palette.accent : palette.room, in: Capsule())
                .overlay(Capsule().strokeBorder(count > 0 ? .clear : palette.line, lineWidth: 1))
        }
        .buttonStyle(.hejo)
        .disabled(count == 0 || model.overlay != nil || !model.phase.isConnected)
        .help("답이 필요한 주제로 차례로 이동")
    }
}

private struct SettingsCrumb: View {
    @ObservedObject var navigation: SettingsNavigation
    var body: some View {
        Text("설정　›　" + navigation.selected.menuTitle)
            .fontWeight(.semibold)
    }
}

// MARK: 연결 안 됨·인증 필요

/// 연결되지 않았을 때 화면 위에 뜨는 카드. 연결 안 됨과 인증 필요를 구별해 보여 주고 조용한 빈 화면을 만들지 않는다.
struct ConnectionGateView: View {
    @Bindable var model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var provider = ""
    @Local private var username = ""
    @Local private var password = ""
    @Local private var loginError: String?
    @Local private var busy = false
    @Local private var address = ""
    @Local private var addressError: String?
    @Local private var addressLoaded = false

    var body: some View {
        if !model.phase.isConnected {
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea()
                card.frame(width: 380).padding(24)
                    .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 16))
                    .foregroundStyle(palette.cardInk)
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
            }
        }
    }

    @ViewBuilder private var card: some View {
        switch model.phase {
        case .connecting:
            VStack(spacing: 12) {
                ProgressView()
                Text("Hermes에 연결하는 중…").font(.system(size: 14, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
        case .authRequired(let reason):
            VStack(alignment: .leading, spacing: 12) {
                Text("로그인이 필요해요").font(.system(size: 17, weight: .bold))
                Text(reason == .credentialRejected
                    ? "저장된 인증 정보를 Hermes가 거부했어요. 다시 로그인해 주세요."
                    : "저장된 인증 정보가 없어요. 로그인해 주세요.")
                    .font(.system(size: 13)).foregroundStyle(palette.cardSubtle)
                if model.authProviders.isEmpty {
                    Text("로컬 Hermes의 세션 토큰은 다시 읽어서 시도해요.").font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                    Button("다시 연결") { model.submit(.reconnect) }.keyboardShortcut(.defaultAction)
                } else {
                    loginForm
                }
                addressForm
            }
        case .disconnected(let error):
            VStack(alignment: .leading, spacing: 12) {
                Text(model.connectionText.label).font(.system(size: 17, weight: .bold))
                Text(error.description).font(.system(size: 13)).foregroundStyle(palette.cardSubtle)
                Button("다시 연결") { model.submit(.reconnect) }.keyboardShortcut(.defaultAction)
                addressForm
            }
        case .connected:
            EmptyView()
        }
    }

    /// 서버 주소 입력. 다른 Mac의 Hermes(Tailscale 안 https 주소)에 연결할 때 쓴다. 비루프백은 https만 받는다.
    private var addressForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("서버 주소").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.cardSubtle)
            HStack {
                TextField("https://호스트:포트", text: $address).textFieldStyle(.roundedBorder).onSubmit(submitAddress)
                Button("연결", action: submitAddress).disabled(busy || address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let addressError { Text(addressError).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
        }
        .onAppear {
            if !addressLoaded { address = model.currentAddress; addressLoaded = true }
        }
    }

    private func submitAddress() {
        busy = true
        Task {
            addressError = await model.perform(.changeAddress(address))
            busy = false
        }
    }

    private var loginForm: some View {
        let providers = model.authProviders.filter(\.supportsPassword)
        return VStack(alignment: .leading, spacing: 8) {
            if providers.count > 1 {
                Picker("로그인 방식", selection: $provider) {
                    ForEach(providers) { Text($0.displayName).tag($0.name) }
                }
            }
            TextField("아이디", text: $username).textFieldStyle(.roundedBorder)
            SecureField("비밀번호", text: $password).textFieldStyle(.roundedBorder).onSubmit(submit)
            if let loginError { Text(loginError).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            Button("로그인", action: submit)
                .keyboardShortcut(.defaultAction)
                .disabled(busy || username.isEmpty || password.isEmpty || providers.isEmpty)
            if providers.isEmpty {
                Text("비밀번호로 로그인할 수 있는 방식이 없어요.").font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
            }
        }
    }

    private func submit() {
        let providers = model.authProviders.filter(\.supportsPassword)
        guard let chosen = providers.first(where: { $0.name == provider }) ?? providers.first else { return }
        busy = true
        Task {
            loginError = await model.perform(.login(provider: chosen.name, username: username, password: password))
            password = ""
            busy = false
        }
    }
}
