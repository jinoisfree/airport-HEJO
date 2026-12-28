import SwiftUI

/// 설정 > 에이전트 관리 > AI 개발실의 승인 기기(이 Mac과 아이폰) 등록과 해제.
struct StudioDevicesCard: View {
    @ObservedObject private var agents: AgentSettingsModel
    @StateObject private var model: StudioDevicesModel
    @SettingsLocal private var phoneValue = ""

    init(agents: AgentSettingsModel) {
        self.agents = agents
        _model = StateObject(wrappedValue: StudioDevicesModel(agents: agents))
    }

    var body: some View {
        SettingsCard("승인 기기") {
            HStack {
                Text(status).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if model.loading { ProgressView().controlSize(.small) }
            }
            .settingsAnchor(.studioDevices)
            Text("푸시, 도구·스킬 부여, 계정 연결은 등록한 기기에서 승인한 것만 서버가 받아요. 처음 한 번만 등록하면 돼요. 등록한 Mac에서 헤드에게 푸시하라고 말하면 다시 묻지 않고 승인해요.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if canRegister { steps }
            if let message = model.message { Text(message).font(.callout).foregroundStyle(.orange) }
            HStack {
                if model.device != nil {
                    Button("이 Mac 해제", role: .destructive) { Task { await model.unregister() } }
                        .studioControl("settings.studio.devices.unregister", "이 Mac 해제")
                }
                if !canRegister { checkButton }
            }
            if let devices = model.ticket?.devices {
                Divider()
                phone
                Divider()
                Text("등록된 기기").font(.headline)
                if devices.isEmpty { Text("아직 없어요.").foregroundStyle(.secondary) }
                ForEach(devices) { device in
                    let name = model.name(of: device)
                    HStack {
                        Text(verbatim: name).monospacedDigit()
                        Spacer()
                        Button("해제 명령 복사") { model.copyRemoval(of: device.id) }
                            .accessibilityLabel("\(name) 해제 명령 복사")
                    }
                }
            }
        }
        .task(id: agents.studioServerGeneration) { await model.load() }
    }

    private var canRegister: Bool { model.enrollment == nil || model.enrollment == .notRegistered }

    private var status: String {
        switch model.enrollment {
        case .ready: "이 Mac은 등록돼 있어요. 여기서 승인할 수 있어요."
        case .notRegistered: "이 Mac은 아직 등록되지 않았어요."
        case .tooManyDevices: StudioEnrollment.tooManyDevices.reason ?? ""
        case nil: model.loading ? "등록 상태를 확인하고 있어요." : "등록 상태를 확인하지 못했어요."
        }
    }

    @ViewBuilder private var steps: some View {
        step(1, model.device == nil ? "이 Mac에 승인 열쇠를 만들어요." : "이 Mac에 승인 열쇠를 만들었어요.") {
            Button("이 Mac 등록") { Task { await model.register() } }
                .disabled(model.device != nil || model.loading)
                .studioControl("settings.studio.devices.register", "이 Mac 등록")
        }
        step(2, "서버에서 실행할 명령을 복사해요.") {
            Button("명령 복사") { model.copyRegistration() }
                .disabled(model.device == nil || model.ticket == nil || model.loading)
                .studioControl("settings.studio.devices.copy", "등록 명령 복사")
        }
        step(3, "HEJO 서버가 있는 Mac의 터미널에 붙여 넣고, 그 Mac의 로그인 암호를 입력해요. 입력하는 암호는 화면에 보이지 않아요.") {
            EmptyView()
        }
        step(4, "등록됐는지 확인해요.") { checkButton }
    }

    @ViewBuilder private var phone: some View {
        Text("아이폰 등록").font(.headline)
        Text("아이폰은 헤드에게 말로 지시한 푸시에만 쓸 수 있어요. 아이폰에서 연 HEJO의 계정에서 ‘이 아이폰에서 푸시 허용’을 누르고, 복사한 등록 값을 여기에 붙여 넣으세요.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        HStack {
            TextField("아이폰 등록 값", text: $phoneValue)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                .studioControl("settings.studio.devices.phone", "아이폰 등록 값")
            Button("명령 복사") { model.copyPhoneRegistration(phoneValue) }
                .disabled(phoneValue.isEmpty || model.loading)
                .studioControl("settings.studio.devices.phone.copy", "아이폰 등록 명령 복사")
        }
    }

    private var checkButton: some View {
        Button("확인") { Task { await model.check() } }
            .disabled(model.loading)
            .studioControl("settings.studio.devices.check", "등록 확인")
    }

    private func step(_ number: Int, _ text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("\(number).").foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            action()
        }
    }
}

/// 이 Mac이 승인할 수 없을 때의 까닭과 등록 화면을 여는 단추.
struct StudioEnrollmentNotice: View {
    let enrollment: StudioEnrollment
    let open: () -> Void

    var body: some View {
        if let reason = enrollment.reason {
            VStack(alignment: .leading, spacing: 6) {
                Text(reason).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Button("승인 기기 설정 열기", action: open)
                    .studioControl("studio.enrollment.open", "승인 기기 설정 열기")
            }
        }
    }
}
