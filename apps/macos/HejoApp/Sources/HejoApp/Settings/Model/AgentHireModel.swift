// HEJO v1 10단계 추가 4(갈래 S). S26 설정 창 '직원' 탭의 '＋ 새 직원 고용' 시트 모델.
// 터미널에 있던 고용 화면(템플릿 5개 → 기본 도구 안내 → 이름·표시 이름 → 고용)을 옮겼다. 달라진 점은 하나: `project_id`를 보내지 않는다
// (고용만 하고 어느 프로젝트에도 넣지 않는다). 끝나면 직원 목록을 다시 읽고 새 직원을 선택한다.
import Foundation

@MainActor
final class AgentHireModel: ObservableObject {
    private let api: any SettingsServerAPI
    private let agents: AgentSettingsModel

    /// 시트가 열려 있는지.
    @Published var isPresented = false
    @Published private(set) var templates: [SettingsHireTemplate] = []
    /// 템플릿 목록을 읽는 중이 끝났는지(읽기 실패여도 `true`).
    @Published private(set) var loaded = false
    @Published var selectedTemplate: String?
    @Published var name = ""
    @Published var displayName = ""
    @Published private(set) var failure: String?
    @Published private(set) var result: SettingsHireResult?
    @Published private(set) var busy = false
    /// 시트를 닫은 뒤에도 직원 탭에 남는 안내(방금 고용한 직원은 아직 어느 프로젝트에도 없다).
    @Published private(set) var notice: String?

    init(api: any SettingsServerAPI, agents: AgentSettingsModel) {
        self.api = api
        self.agents = agents
    }

    var selectedTemplateInfo: SettingsHireTemplate? { templates.first { $0.id == selectedTemplate } }
    var toolsetsLine: String? { HireRules.toolsetsLine(for: selectedTemplateInfo) }
    var canSubmit: Bool { HireRules.canSubmit(template: selectedTemplate, name: name, busy: busy) }

    /// '＋ 새 직원 고용'을 눌렀다: 입력을 비우고 시트를 열고 템플릿을 읽는다.
    func begin() async {
        name = ""; displayName = ""; failure = nil; result = nil; notice = nil; busy = false
        templates = []; selectedTemplate = nil; loaded = false
        isPresented = true
        do {
            templates = try await api.hireTemplates()
            selectedTemplate = templates.first?.id
        } catch {
            failure = Self.text(error)
        }
        loaded = true
    }

    /// 취소·닫기.
    func dismiss() { isPresented = false }

    /// '고용'. 성공하면 직원 목록을 다시 읽고 새 직원을 선택한다. 실패하면 사유를 보이고 입력은 그대로 둔다.
    func submit() async {
        guard canSubmit, let template = selectedTemplate else { return }
        busy = true; failure = nil
        defer { busy = false }
        do {
            let hired = try await api.hire(
                template: template, name: HireRules.normalizedName(name), displayName: HireRules.normalizedDisplayName(displayName))
            result = hired
            notice = HireText.hired(hired.displayName) + " " + HireText.enterProjectNotice
            await agents.loadAgents()
            if agents.agents.contains(where: { $0.profile == hired.profile }) { await agents.select(hired.profile) }
        } catch {
            failure = Self.text(error)
        }
    }

    private static func text(_ error: Error) -> String {
        (error as? SettingsAPIError)?.displayText ?? "서버에 요청하지 못했어요."
    }
}
