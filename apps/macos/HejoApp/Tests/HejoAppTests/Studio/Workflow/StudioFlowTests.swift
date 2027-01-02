import AppKit
import Foundation
import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

/// 호출을 기록하는 가짜 조작 경계. 네트워크·키체인을 쓰지 않는다.
@MainActor
final class FakeFlowActions: StudioFlowActions {
    var flows: [(action: String, input: [String: JSONValue])] = []
    var options: [(what: String, provider: String?)] = []
    var answers: [(id: String, answers: [String: String]?, action: String?)] = []
    var pushOpened = 0
    var result: StudioDevFlowResult? = FlowFixture.decode(StudioDevFlowResult.self, #"{"ok":true,"detail":"처리했습니다."}"#)
    var models: [String: StudioDevFlowOptions] = [:]
    var reviewOptions: StudioDevFlowOptions?
    /// 개발 기본값. nil이면 읽지 못한 것이다.
    var defaults: StudioDevDefaults.Values?
    /// 있으면 열릴 때까지 기본값을 붙잡는다.
    var defaultsGate: StudioGate?
    /// 기본값을 돌려준 횟수.
    var defaultsRead = 0

    func startDefaults() async -> StudioDevDefaults.Values? {
        await defaultsGate?.wait()
        defaultsRead += 1
        return defaults
    }
    func flow(_ action: String, input: [String: JSONValue]) async -> StudioDevFlowResult? {
        flows.append((action, input)); return result
    }
    func flowOptions(what: String, provider: String?) async -> StudioDevFlowOptions? {
        options.append((what, provider))
        return what == "models" ? models[provider ?? ""] : reviewOptions
    }
    func answer(questionID: String, answers: [String: String]?, actionID: String?) async -> Bool {
        self.answers.append((questionID, answers, actionID)); return true
    }
    func openPushReview() { pushOpened += 1 }
    var proposals: [(id: String, action: String)] = []
    var grants: [String] = []
    var proposalOK = true
    /// 수락·부여 화면 열기가 일어난 순서.
    var events: [String] = []
    func proposal(_ proposalID: String, action: String) async -> Bool {
        proposals.append((proposalID, action)); events.append("proposal:" + action); return proposalOK
    }
    func openGrant(_ proposal: StudioDevProposal) { grants.append(proposal.id); events.append("grant") }
}

enum FlowFixture {
    static func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T {
        // swiftlint:disable:next force_try
        try! JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    static func flow(contract: Int = 12, mode: String = "undecided", method: String? = nil, status: String = "active",
                     progress: String = "active", brainstorm: Bool = false, wait: [String] = [], choice: String = "null",
                     held: String = "null", planReview: String = "null", reviewSelection: String = "null",
                     followUp: String = "null", pushState: String? = nil) -> StudioDevFlow {
        let method = method.map { "\"\($0)\"" } ?? "null"
        let push = pushState.map { "\"\($0)\"" } ?? "null"
        let waitJSON = String(decoding: try! JSONEncoder().encode(wait), as: UTF8.self)
        return decode(StudioDevFlow.self, """
        {"workflow_id":"wf_example_1","contract":\(contract),"mode":"\(mode)","method":\(method),"phase":"plan",
         "status":"\(status)","progress":"\(progress)","detail":"첫 작업을 기다리고 있습니다.","brainstorm":\(brainstorm),
         "federation_available":true,"start":{"scope":"엑셀 파일을 분석하는 도구를 만들어 줘","wait":\(waitJSON),"choice":\(choice)},
         "selection":null,"held":\(held),"plan_review":\(planReview),"review_selection":\(reviewSelection),
         "follow_up":\(followUp),"push_state":\(push)}
        """)
    }

    /// checking은 보관할 수 없는 작업(푸시 결과를 확인하는 중), pushed는 서버가 원격에서 확인한 작업이다.
    static func job(_ flow: StudioDevFlow?, proposals: String = "[]", attention: String = "null", checking: Bool = false,
                    pushed: Bool = false, completed: Bool = false) -> StudioDevJob {
        let flowJSON = flow.map { String(decoding: try! JSONEncoder().encode($0), as: UTF8.self) } ?? "null"
        return decode(StudioDevJob.self, """
        {"job_id":"job_example_1","request_id":"req_example_1","revision":1,"developer":"dev","beneficiary":"helper",
         "target":"tool","title":"엑셀 분석 도구","preview":"미리보기","state":"\(completed ? "completed" : "waiting")",
         "busy":false,"completed":\(completed),\(checking ? #""archived":false,"# : "")\(pushed ? #""pushed":true,"# : "")
         "capabilities":["status","flow","flow_options","question"],"model":"claude-model-example","reasoning":null,"models":[],
         "usage":null,"session":"ses_example_1","workflow":"wf_example_1","mode":"develop","topic_id":null,
         "access":"approve","runtime":"paseo","flow":\(flowJSON),"flow_note":null,"questions":[],
         "proposals":\(proposals),"attention":\(attention),"updated_at":"2026-01-01T00:00:00Z"}
        """)
    }

    /// 개발 기본값. 구현과 검증의 처음 값은 계약 예시(studio-defaults-get-ok.json)와 같다.
    static func defaults(_ method: String, build: String? = nil,
                         implement: StudioDevWorker = .init(provider: "claude", model: "model-example", thinking: "medium"),
                         review: StudioDevWorker? = .init(provider: "codex", model: "model-example-2", thinking: "high")) -> StudioDevDefaults.Values {
        .init(method: method, build: build, plan: .init(model: "model-example", thinking: "high"), implement: implement, review: review)
    }
    static let defaultModels = decode(StudioDevFlowOptions.self, """
    {"models":[{"id":"model-example","label":"Model Example","is_default":true,
      "thinking":[{"id":"low","label":"Low","is_default":false},{"id":"medium","label":"Medium","is_default":true}]}],"error":null}
    """)
    /// 계약 예시의 검증 모델이 있는 검증 후보.
    static let defaultReviews = decode(StudioDevFlowOptions.self, """
    {"providers":[{"provider":"codex","mode":"read-only","reason":null,"models":[
      {"id":"model-example-2","label":"Model Example 2","is_default":true,"thinking":[{"id":"high","label":"High","is_default":true}]}]}]}
    """)

    static let grantJSON = #"{"id":"prop_grant","kind":"grant","state":"open","title":"helper에게 도구 등록·부여","data":{"beneficiary":"helper","target":"tool","summary":"엑셀 분석 도구"}}"#
    static let trialJSON = #"{"id":"prop_trial","kind":"trial","state":"open","title":"helper에게 시험 과제 보내기","data":{"beneficiary":"helper","task":"시트 목록을 알려 줘"}}"#
    static func proposal(_ json: String) -> StudioDevProposal { decode(StudioDevProposal.self, json) }

    static let model = decode(StudioDevFlowModel.self, """
    {"id":"model-example","label":"Model Example","is_default":true,
     "thinking":[{"id":"low","label":"Low","is_default":false},{"id":"medium","label":"Medium","is_default":true}]}
    """)
    static let plain = decode(StudioDevFlowModel.self, #"{"id":"plain","label":"Plain","is_default":false,"thinking":[]}"#)
    static func catalog(_ provider: String) -> StudioFlowCatalog { StudioFlowCatalog(provider: provider, models: [model, plain], error: nil) }
    static let reviews = decode([StudioDevReviewProvider].self, """
    [{"provider":"codex","mode":"read-only","reason":null,"models":[{"id":"rev","label":"Rev","is_default":true,
      "thinking":[{"id":"high","label":"High","is_default":true}]}]},
     {"provider":"claude","mode":"default","reason":"읽기 전용 권한 모드가 아닙니다.","models":[]}]
    """)
}

@MainActor
@Suite struct StudioWorkflowLogicTests {
    typealias F = FlowFixture

    @Test func nextExecutorRequiresItsOwnProviderAndCurrentOptions() {
        var draft = StudioExecutorDraft(selection: nil, reviewSelection: nil)
        draft.provider = "codex"
        draft.model = "model-example"
        draft.thinking = "medium"
        #expect(draft.modelValid(F.catalog("codex")))
        #expect(!draft.modelValid(F.catalog("claude")))
        #expect(!draft.modelValid(nil))
        #expect(!draft.modelValid(StudioFlowCatalog(provider: "codex", models: [F.model], error: "조회 실패")))
        draft.thinking = "high"
        #expect(!draft.modelValid(F.catalog("codex")))
    }

    @Test func soloInputHasNoWorkersAndWaitPlacement() {
        var draft = StudioStartDraft(scope: "  엑셀 도구  ")
        #expect(draft.input(nil, nil) == nil)
        #expect(draft.missing(nil, nil) == ["진행 방식"])
        draft.choose("solo")
        let input = draft.input(nil, nil)
        #expect(input == ["method": .string("solo"), "build": .null, "model": .null, "review": .null,
                          "placement": .string("wait"), "scope": .string("엑셀 도구")])
        #expect(input?.keys.contains("id") == false && input?.keys.contains("requestId") == false && input?.keys.contains("version") == false)
    }

    @Test func emptyOrLongScopeBlocksStart() {
        var draft = StudioStartDraft(scope: "   ")
        draft.choose("solo")
        #expect(draft.input(nil, nil) == nil)
        #expect(draft.missing(nil, nil) == ["요청 범위"])
        draft.scope = String(repeating: "가", count: 16001)
        #expect(draft.scopeTooLong && draft.input(nil, nil) == nil)
    }

    @Test func parallelNeedsModelOfChosenProductAndReviewDecision() {
        var draft = StudioStartDraft(scope: "범위")
        draft.choose("parallel")
        #expect(draft.missing(nil, nil) == ["구현 제품", "구현 모델", "검증"])
        draft.chooseProvider("claude")
        draft.model = StudioModelDraft(provider: "claude", model: "model-example", thinking: nil)
        // 다른 제품의 목록이면 모델이 유효하지 않다.
        #expect(!draft.modelValid(F.catalog("codex")))
        #expect(!draft.modelValid(F.catalog("claude")))      // 추론 미선택
        draft.model?.thinking = "medium"
        #expect(draft.modelValid(F.catalog("claude")))
        #expect(draft.missing(F.catalog("claude"), F.reviews) == ["검증"])
        draft.review.enabled = false
        let input = draft.input(F.catalog("claude"), F.reviews)
        #expect(input?["method"] == .string("parallel"))
        #expect(input?["build"] == .null)
        #expect(input?["model"] == .object(["provider": .string("claude"), "model": .string("model-example"), "thinking": .string("medium")]))
        #expect(input?["review"] == .null)
        #expect(input?["placement"] == .string("wait"))
    }

    @Test func crossNeedsBuildModelAndPlacementAndCarriesReview() {
        var draft = StudioStartDraft(scope: "범위")
        draft.choose("cross")
        draft.chooseProvider("codex")
        draft.model = StudioModelDraft(provider: "codex", model: "plain", thinking: "")
        draft.review = StudioReviewDraft(enabled: true, provider: "codex", model: "rev", thinking: "high")
        let catalog = F.catalog("codex")
        #expect(draft.missing(catalog, F.reviews) == ["구현 방식", "다른 작업과 겹칠 때"])
        #expect(draft.input(catalog, F.reviews) == nil)
        draft.build = "parallel"
        #expect(draft.before(catalog, F.reviews) && !draft.ready(catalog, F.reviews))
        draft.placement = "worktree"
        let input = draft.input(catalog, F.reviews)
        #expect(input?["build"] == .string("parallel"))
        #expect(input?["model"] == .object(["provider": .string("codex"), "model": .string("plain"), "thinking": .string("")]))
        #expect(input?["review"] == .object(["provider": .string("codex"), "model": .string("rev"), "thinking": .string("high")]))
        #expect(input?["placement"] == .string("worktree"))
    }

    @Test func reviewModelMustBeListedAndProviderEnabled() {
        var review = StudioReviewDraft(enabled: true, provider: "claude", model: "rev", thinking: "high")
        #expect(!review.complete(F.reviews))                 // 꺼진 제품
        review.provider = "codex"
        #expect(review.complete(F.reviews))
        review.thinking = "none"
        #expect(!review.complete(F.reviews))
        #expect(StudioReviewDraft.available(F.reviews))
        #expect(!StudioReviewDraft.available([]))
        #expect(StudioReviewDraft(enabled: false).complete(nil))
    }

    @Test func newMethodClearsChoicesButKeepsScope() {
        var draft = StudioStartDraft(scope: "범위")
        draft.choose("cross"); draft.build = "single"; draft.chooseProvider("codex"); draft.placement = "wait"
        draft.choose("solo")
        #expect(draft.build == nil && draft.provider == nil && draft.placement == nil && draft.scope == "범위")
    }

    @Test func thinkingChoicesMirrorPlugin() {
        #expect(StudioFlowThinkingOptions.choices(F.plain) == [.init(id: "", label: "추론 없음", isDefault: true)])
        #expect(StudioFlowThinkingOptions.choices(F.model).map(\.label) == ["Low", "Medium (기본)"])
        #expect(StudioFlowThinkingOptions.defaultID(F.model) == "medium")
        #expect(StudioFlowThinkingOptions.choices(nil).isEmpty)
    }

    @Test func labels() {
        let cross = StudioDevFlowChoice(method: "cross", build: "parallel", model: nil, review: nil, placement: "wait")
        #expect(StudioFlowNames.choiceLabel(cross) == "교차개발 · 병렬모델구현")
        #expect(StudioFlowNames.workerLabel(StudioDevWorker(provider: "claude", model: "", thinking: nil)) == "Claude Code · 기존 세션 설정 · 모델 기본값")
        #expect(StudioFlowNames.workerLabel(provider: "codex", model: "m", thinking: "low") == "Codex · m · low")
        #expect(StudioFlowNames.workerLabel(provider: "other", model: "m", thinking: nil) == "other · m · 모델 기본값")
        #expect(StudioFlowNames.methodLabel(F.flow()) == "방식 미정")
        #expect(StudioFlowNames.methodLabel(F.flow(brainstorm: true)) == "브레인스토밍")
        #expect(StudioFlowNames.methodLabel(F.flow(mode: "federated", method: "parallel")) == "병렬개발")
        #expect(StudioFlowNames.statusLine(F.flow(), push: .none) == "방식 미정 · 방식 선택 전 · 첫 작업을 기다리고 있습니다.")
        #expect(StudioFlowNames.stateLabel(F.flow(mode: "federated", status: "needs_input"), push: .none) == "답변 필요")
        #expect(StudioFlowNames.stateLabel(F.flow(mode: "federated", progress: "pushed"), push: .pushed) == "푸시 완료")
        #expect(StudioFlowNames.stateLabel(F.flow(mode: "federated"), push: .none) == "기획·설계")
        #expect(StudioStartDraft.guessProvider(model: "claude-model-example") == "claude")
        #expect(StudioStartDraft.guessProvider(model: "unknown") == nil)
    }

    /// '푸시 완료'는 서버가 원격에서 확인한 값(`pushed`)으로만 말한다. 흐름이 올렸다고 보고한 것과 결과를 기다리는 것은 확인 중이다.
    @Test func pushedIsSaidOnlyFromTheServersCheck() {
        func line(_ job: StudioDevJob) -> String { job.flow.map { StudioFlowNames.statusLine($0, push: job.pushProgress) } ?? "" }
        let detail = " · 첫 작업을 기다리고 있습니다."
        let said = F.flow(mode: "general", status: "completed", progress: "pushed", pushState: "pushed")
        #expect(line(F.job(said)) == "일반개발 · 푸시 결과 확인 중", "흐름의 설명도 완료를 말하므로 붙이지 않는다")
        #expect(line(F.job(said, pushed: true)) == "일반개발 · 푸시 완료" + detail)
        let done = F.flow(mode: "general", progress: "done")
        #expect(line(F.job(done)) == "일반개발 · 구현 완료 · 미푸시" + detail)
        #expect(line(F.job(done, checking: true)) == "일반개발 · 푸시 결과 확인 중")
        // 서버 터미널에서 올린 커밋을 확인한 뒤 다시 연 작업: 흐름은 모르고 서버만 안다.
        #expect(line(F.job(done, pushed: true)) == "일반개발 · 푸시 완료" + detail)
        // 다시 열고 새 일을 시작했다: 옛 푸시 기록이 남아 있어도 지금 하는 일을 말한다.
        let again = F.flow(mode: "general", pushState: "pushed")
        for pushed in [false, true] { #expect(line(F.job(again, pushed: pushed)) == "일반개발 · 진행 중" + detail) }
    }

    @Test func planReviewDecisionsAndProgress() {
        let choice = StudioDevFlowChoice(method: "cross", build: "single",
                                         model: StudioDevWorker(provider: "codex", model: "m", thinking: "low"),
                                         review: StudioDevWorker(provider: "claude", model: "r", thinking: "high"), placement: "wait")
        let reviewing = F.flow(mode: "federated", method: "cross", held: #"{"id":3,"summary":"계획"}"#,
                               planReview: #"{"stage":"reviewing","round":1,"max_rounds":20,"verdict":null,"outcome":null,"error":null}"#)
        #expect(StudioPlanReviewLogic.skippable(reviewing, choice: choice))
        #expect(!StudioPlanReviewLogic.limit(reviewing))
        #expect(StudioPlanReviewLogic.progress(reviewing.planReview!, selection: nil, hasPlan: true)
                == "검증 1/20회 · 검증 중 · 판정: 아직 없음\n최종 결과: 아직 없음")
        #expect(StudioPlanReviewLogic.input(kind: "extra", held: reviewing.held)
                == ["enabled": .bool(true), "extra": .bool(true), "holdId": .number(3)])
        let passed = F.flow(mode: "federated", method: "cross",
                            planReview: #"{"stage":"passed","round":2,"max_rounds":20,"verdict":"APPROVED","outcome":"passed","error":null}"#)
        #expect(!StudioPlanReviewLogic.skippable(passed, choice: choice))
        let solo = StudioDevFlowChoice(method: "solo", build: nil, model: nil, review: nil, placement: "wait")
        #expect(StudioPlanReviewLogic.review(reviewing, choice: solo) == nil)
    }

    @Test func executorInputForStartCard() {
        let flow = F.flow(contract: 8, mode: "federated", held: #"{"id":2,"summary":"계획"}"#)
        var draft = StudioExecutorDraft(selection: nil, reviewSelection: nil)
        #expect(draft.provider == "codex")
        #expect(draft.chooses(flow, reviews: F.reviews) == ["계획 검증 받을지", "구현 모델", "다른 작업과 겹칠 때 방법"])
        draft.model = "plain"; draft.thinking = ""; draft.placement = "wait"; draft.review.enabled = false
        #expect(draft.chooses(flow, reviews: F.reviews).isEmpty)
        #expect(draft.input(flow) == ["provider": .string("codex"), "model": .string("plain"), "thinking": .string(""),
                                      "holdId": .number(2), "start": .bool(true), "placement": .string("wait"),
                                      "review": .object(["enabled": .bool(false)])])
        #expect(draft.input(flow, unverified: true)["unverified"] == .bool(true))
    }

    @Test func followUpButtonsAndInput() {
        let flow = F.flow(mode: "federated", status: "needs_input", followUp: """
        {"generation":2,"stage":"scope","round":1,"max_rounds":5,"hash":"abcdef0123456789","reason":"범위가 바뀜","action":"",
         "step":1,"steps":["재검토 요청 저장","검토자 수신","계획 보완 중","통과 기록","구현 담당 수신"],
         "waiting":true,"skippable":false,"renewable":true,"blocked_verdict":false}
        """)
        let pin = StudioFollowUpPin(data: ["generation": .number(2), "stage": .string("scope"), "hash": .string("abcdef0123456789")])!
        #expect(pin.matches(flow.followUp))
        #expect(StudioFollowUpLogic.result(flow, pin: pin) == nil)
        #expect(StudioFollowUpLogic.buttons(flow.followUp!).map(\.action) == ["approve", "reject", "retry", "renew", "cancel"])
        #expect(StudioFollowUpLogic.title(flow.followUp!) == "후속 계획 검토 · 세대 2 · 1/5회 · abcdef012345")
        #expect(StudioFollowUpLogic.input(action: "approve", pin: pin)
                == ["action": .string("approve"),
                    "expect": .object(["generation": .number(2), "stage": .string("scope"), "hash": .string("abcdef0123456789")])])
        let old = StudioFollowUpPin(data: ["generation": .number(1), "stage": .string("limit"), "hash": .string("x")])
        #expect(StudioFollowUpLogic.result(flow, pin: old) == "이 카드의 대기는 끝났습니다(현재 세대 2). 최신 카드나 자동 작업 화면에서 확인하세요.")
        #expect(StudioFollowUpLogic.result(F.flow(), pin: pin) == "후속 계획 검토가 끝났습니다.")
        #expect(StudioFollowUpLogic.result(nil, pin: pin) == "작업을 찾을 수 없습니다.")
        #expect(StudioFollowUpPin(data: [:]) == nil)
    }

    @Test func reportGeneralAndPlacementData() {
        let report = StudioFlowReport(data: ["status": .string("result"), "summary": .string("요약"), "next": .string("다음"),
                                             "checks": .array([.string("a"), .string("b"), .string("c"), .string("d")])])
        #expect(report.label == "실행 결과 · 검토 대기")
        #expect(report.checksPreview == "검증 4건\na\nb\nc\n나머지 검증은 상세에서 확인")
        let empty = StudioFlowReport(data: ["checks": .number(1)])
        #expect(empty.label == "안내" && empty.checks.isEmpty && empty.checksPreview == nil)
        let general = StudioGeneralAgentCard(data: [
            "choice": .object(["provider": .string("codex"), "model": .string("m"), "thinking": .string("low")]),
            "message": .string("일반개발로 진행합니다."),
        ])
        #expect(general.lines == ["일반개발 설정 · Codex · m · low"])
        #expect(StudioPlacementCard(data: ["number": .number(7), "title": .string("앞 작업")]).head == "#7")
        #expect(StudioPlacementCard(data: [:]).number == nil)
    }

    @Test func questionAnswersMapQuestionToLabels() {
        let questions = F.decode([StudioDevQuestion].self, """
        [{"question":"어떤 형식?","header":"형식","multi_select":false,"options":[{"label":"CSV","description":null},{"label":"XLSX","description":"엑셀"}]},
         {"question":"무엇을 포함?","header":null,"multi_select":true,"options":[{"label":"합계","description":null},{"label":"평균","description":null}]}]
        """)
        var draft = StudioQuestionDraft(count: 2)
        #expect(draft.answers(questions) == nil)
        draft.toggle(0, label: "CSV", multi: false)
        draft.toggle(0, label: "XLSX", multi: false)
        draft.toggle(1, label: "평균", multi: true)
        draft.toggle(1, label: "합계", multi: true)
        #expect(draft.answers(questions) == ["어떤 형식?": "XLSX", "무엇을 포함?": "합계, 평균"])
        draft.toggle(0, label: StudioQuestionDraft.otherLabel, multi: false)
        #expect(draft.answers(questions) == nil)            // 기타를 골랐는데 글이 없다
        draft.other[0] = " JSON "
        #expect(draft.answers(questions)?["어떤 형식?"] == "JSON")
    }
}

@MainActor
@Suite struct StudioWorkflowCommandTests {
    typealias F = FlowFixture

    @Test func brainstormUsesSelectMode() async {
        let fake = FakeFlowActions()
        _ = await StudioFlowCommands.brainstorm(fake)
        #expect(fake.flows.count == 1)
        #expect(fake.flows[0].action == "select_mode" && fake.flows[0].input == ["mode": .string("brainstorm")])
    }

    @Test func beginAndPlacementAndFollowUpSendAllowlistedActions() async {
        let fake = FakeFlowActions()
        var draft = StudioStartDraft(scope: "범위")
        draft.choose("solo")
        _ = await StudioFlowCommands.begin(draft.input(nil, nil)!, fake)
        _ = await StudioFlowCommands.placement("worktree", fake)
        _ = await StudioFlowCommands.planReview("skip", held: nil, fake)
        let pin = StudioFollowUpPin(data: ["generation": .number(1), "stage": .string("limit"), "hash": .string("h")])!
        _ = await StudioFlowCommands.followUp("extra", pin: pin, fake)
        #expect(fake.flows.map(\.action) == ["begin_development", "select_placement", "select_plan_review", "follow_up"])
        #expect(fake.flows[1].input == ["placement": .string("worktree")])
        #expect(fake.flows[2].input == ["enabled": .bool(true), "skip": .bool(true)])
        let forbidden: Set<String> = ["id", "requestId", "version", "approved"]
        #expect(fake.flows.allSatisfy { Set($0.input.keys).isDisjoint(with: forbidden) })
    }

    @Test func pushCardOnlyOpensReview() {
        let fake = FakeFlowActions()
        StudioFlowCommands.openPush(fake)
        #expect(fake.pushOpened == 1 && fake.flows.isEmpty)
    }

    @Test func modelOptionsAreReadLazilyPerProvider() async {
        let fake = FakeFlowActions()
        fake.models["claude"] = F.decode(StudioDevFlowOptions.self, """
        {"models":[{"id":"model-example","label":"Model Example","is_default":true,"thinking":[]}],"error":null}
        """)
        let catalog = await StudioFlowCommands.models("claude", fake)
        #expect(catalog.ready && catalog.provider == "claude")
        let missing = await StudioFlowCommands.models("codex", fake)
        #expect(!missing.ready && missing.error != nil)
        _ = await StudioFlowCommands.reviewOptions(fake)
        #expect(fake.options.map(\.what) == ["models", "models", "review_options"])
        #expect(fake.options.map(\.provider) == ["claude", "codex", nil])
    }

    @Test func questionAnswersAndActions() async {
        let fake = FakeFlowActions()
        let request = F.decode(StudioDevQuestionRequest.self, """
        {"id":"q1","kind":"question","title":"질문","questions":[{"question":"어떤 형식?","header":null,"multi_select":false,
          "options":[{"label":"CSV","description":null}]}],"actions":[]}
        """)
        var draft = StudioQuestionDraft(count: 1)
        #expect(await StudioFlowCommands.answer(request, draft: draft, fake) == false)   // 답이 없으면 보내지 않는다
        draft.toggle(0, label: "CSV", multi: false)
        #expect(await StudioFlowCommands.answer(request, draft: draft, fake))
        let tool = F.decode(StudioDevQuestionRequest.self, """
        {"id":"t1","kind":"tool","title":null,"questions":[],"actions":[{"id":"allow","label":"허용","behavior":"allow"},
          {"id":"deny","label":"거부","behavior":"deny"}]}
        """)
        #expect(await StudioFlowCommands.act(tool, action: "deny", fake))
        #expect(await StudioFlowCommands.act(tool, action: "other", fake) == false)
        #expect(fake.answers.count == 2)
        #expect(fake.answers[0].id == "q1" && fake.answers[0].answers == ["어떤 형식?": "CSV"] && fake.answers[0].action == nil)
        #expect(fake.answers[1].id == "t1" && fake.answers[1].answers == nil && fake.answers[1].action == "deny")
        #expect(StudioQuestionNames.title(tool) == "도구 사용 권한")
    }
}

/// 카드가 어떤 kind·data에도 그려지는지(멈추지 않는지) 본다. 버튼을 누르지 않는다.
@MainActor
@Suite struct StudioWorkflowCardRenderTests {
    typealias F = FlowFixture

    private func render(_ view: some View) {
        let host = NSHostingView(rootView: view.frame(width: 420))
        host.frame = NSRect(x: 0, y: 0, width: 420, height: 800)
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize
    }

    @Test func everyKindRenders() {
        let fake = FakeFlowActions()
        let flows: [StudioDevFlow?] = [
            nil, F.flow(), F.flow(brainstorm: true), F.flow(contract: 5), F.flow(wait: ["구현이 이미 시작됐습니다"]),
            F.flow(mode: "general", method: "solo",
                   choice: #"{"method":"solo","build":null,"model":null,"review":null,"placement":"wait"}"#),
            F.flow(contract: 8, mode: "federated", planReview: #"{"stage":"limit","round":20,"max_rounds":20,"verdict":"BLOCKED","outcome":null,"error":null}"#),
        ]
        let cards: [StudioDevCard] = [
            .init(kind: "mode-picker", id: "c1", data: [:]),
            .init(kind: "executor-picker", id: "c2", data: [:]),
            .init(kind: "placement-picker", id: "c3", data: ["number": .number(3), "title": .string("앞 작업")]),
            .init(kind: "follow-up-wait", id: "c4", data: ["generation": .number(1), "stage": .string("limit"), "hash": .string("h")]),
            .init(kind: "push-approval", id: "c5", data: [:]),
            .init(kind: "general-agent", id: "c6", data: ["choice": .string("이상한 값"), "message": .null]),
            .init(kind: "executor-coordination", id: "c7", data: [:]),
            .init(kind: "report", id: "c8", data: ["status": .string("input"), "summary": .string("요약"), "next": .string("답해 주세요")]),
            .init(kind: "unknown", id: "c9", data: ["plugin_kind": .string("future-card")]),
            .init(kind: "brand-new-kind", id: "c10", data: ["x": .array([.null])]),
        ]
        for flow in flows {
            let job = F.job(flow)
            for card in cards { render(StudioFlowCardView(card: card, job: job, actions: fake)) }
            if let flow { render(StudioFlowStatusLine(flow: flow, push: job.pushProgress)) }
        }
        let request = F.decode(StudioDevQuestionRequest.self, """
        {"id":"q1","kind":"plan","title":null,"questions":[],"actions":[{"id":"allow","label":"승인","behavior":"allow"}]}
        """)
        render(StudioQuestionCardView(request: request, actions: fake))
        #expect(fake.flows.isEmpty && fake.answers.isEmpty && fake.pushOpened == 0)   // 그리기만으로는 아무것도 보내지 않는다
    }

    @Test func leadViewsRenderWithoutSending() {
        let fake = FakeFlowActions()
        let accepted = F.grantJSON.replacingOccurrences(of: #""state":"open""#, with: #""state":"accepted""#)
        let job = F.job(F.flow(), proposals: "[\(accepted),\(F.trialJSON)]", attention: #""start""#)
        let cards: [StudioDevCard] = [
            .init(kind: "mode-picker", id: "c1", data: [:]),
            .init(kind: "proposal", id: "p1", data: ["proposal_id": .string("prop_grant")]),
            .init(kind: "proposal", id: "p2", data: ["proposal_id": .string("prop_trial")]),
            .init(kind: "proposal", id: "p3", data: ["proposal_id": .string("prop_missing")]),
            .init(kind: "proposal", id: "p4", data: [:]),
        ]
        for card in cards { render(StudioFlowCardView(card: card, job: job, actions: fake)) }
        render(StudioRelayLine(item: StudioDevTimelineItem(seq: 5, kind: "relay", actor: "system", summary: "시작 카드가 도착했어요")))
        for value in ["start", "question", "review", "push", "unknown"] { render(StudioAttentionBadge(attention: value)) }
        render(StudioAttentionBadge(attention: nil))
        #expect(fake.flows.isEmpty && fake.proposals.isEmpty && fake.grants.isEmpty)
    }
}

@MainActor
@Suite struct StudioWorkflowLeadTests {
    typealias F = FlowFixture

    // MARK: 시작 카드의 처음 값(개발 기본값)

    @Test func withoutDefaultsTheUserPicksFromTheMethod() {
        #expect(StudioStartDraft.initial(scope: "범위", defaults: nil) == StudioStartDraft(scope: "범위"))
    }

    @Test func contractExampleFillsEveryBoxOfParallelDevelopment() throws {
        let example = try ConsentFixtures.example("studio-defaults-get-ok")
        let defaults = F.decode(StudioDevDefaults.self, try ConsentFixtures.text(example.response)).values
        let draft = StudioStartDraft.initial(scope: "범위", defaults: defaults)
        #expect(draft.input(F.catalog("claude"), F.defaultReviews.providers) == [
            "method": .string("parallel"), "build": .null, "placement": .string("wait"), "scope": .string("범위"),
            "model": .object(["provider": .string("claude"), "model": .string("model-example"), "thinking": .string("medium")]),
            "review": .object(["provider": .string("codex"), "model": .string("model-example-2"), "thinking": .string("high")]),
        ])
    }

    @Test func soloDefaultsIgnoreTheKeptWorkers() {
        let draft = StudioStartDraft.initial(scope: "범위", defaults: F.defaults("solo"))
        #expect(draft.input(nil, nil) == ["method": .string("solo"), "build": .null, "model": .null, "review": .null,
                                          "placement": .string("wait"), "scope": .string("범위")])
    }

    /// 기본값에는 다른 작업과 겹칠 때의 방법이 없다. 그것만 사용자가 고른다.
    @Test func crossDefaultsLeaveOnlyThePlacementToPick() {
        let codex = StudioDevWorker(provider: "codex", model: "plain", thinking: "")
        let draft = StudioStartDraft.initial(scope: "범위", defaults: F.defaults("cross", build: "single", implement: codex, review: nil))
        #expect(draft.build == "single" && draft.review.enabled == false)
        #expect(draft.missing(F.catalog("codex"), nil) == ["다른 작업과 겹칠 때"])
    }

    /// 목록에 없는 모델이나 추론은 다른 것으로 바꾸지 않고 다시 고르게 한다.
    @Test(arguments: [("gone", "medium"), ("model-example", "gone")])
    func defaultsMissingFromTheListsAreLeftToPick(model: String, thinking: String) {
        let defaults = F.defaults("parallel", implement: .init(provider: "claude", model: model, thinking: thinking))
        let draft = StudioStartDraft.initial(scope: "범위", defaults: defaults)
        #expect(draft.missing(F.catalog("claude"), F.defaultReviews.providers) == ["구현 모델"])
        #expect(draft.input(F.catalog("claude"), F.defaultReviews.providers) == nil)
        // 검증 후보(F.reviews)에 기본값의 검증 모델이 없다.
        let review = StudioStartDraft.initial(scope: "범위", defaults: F.defaults("parallel"))
        #expect(review.missing(F.catalog("claude"), F.reviews) == ["검증 모델"])
    }

    @Test func attentionLabels() {
        #expect(StudioLeadNames.attention("start") == "시작 선택 필요")
        #expect(StudioLeadNames.attention("question") == "질문 답변 필요")
        #expect(StudioLeadNames.attention("review") == "검토 선택 필요")
        #expect(StudioLeadNames.attention("push") == "푸시 승인 대기")
        #expect(StudioLeadNames.attention("other") == nil && StudioLeadNames.attention(nil) == nil)
    }

    @Test func proposalLookupAndDetails() {
        let job = F.job(F.flow(), proposals: "[\(F.grantJSON),\(F.trialJSON)]")
        let grant = StudioProposalLogic.find(StudioDevCard(kind: "proposal", id: "x", data: ["proposal_id": .string("prop_grant")]), in: job)
        #expect(grant?.id == "prop_grant")
        #expect(StudioProposalLogic.find(StudioDevCard(kind: "proposal", id: "x", data: ["proposal_id": .string("nope")]), in: job) == nil)
        #expect(StudioProposalLogic.find(StudioDevCard(kind: "proposal", id: "x", data: [:]), in: job) == nil)
        #expect(StudioProposalLogic.kindLabel(grant!) == "등록·부여 제안")
        #expect(StudioProposalLogic.details(grant!).map(\.label) == ["받는 직원", "대상", "요약"])
        let trial = F.proposal(F.trialJSON)
        #expect(StudioProposalLogic.kindLabel(trial) == "시험 과제 제안")
        #expect(StudioProposalLogic.details(trial) == [.init(label: "받는 직원", value: "helper"), .init(label: "과제", value: "시트 목록을 알려 줘")])
        #expect(StudioProposalLogic.acceptLabel(grant!) == "등록·부여 진행")
        #expect(StudioProposalLogic.acceptLabel(trial) == "시험 과제 보내기")
        #expect(StudioProposalLogic.stateLine(trial) == nil)
    }

    @Test func grantAcceptThenOpensGrant() async {
        let fake = FakeFlowActions()
        #expect(await StudioFlowCommands.acceptProposal(F.proposal(F.grantJSON), fake))
        #expect(fake.events == ["proposal:accept", "grant"])
        #expect(fake.proposals.map(\.id) == ["prop_grant"] && fake.grants == ["prop_grant"])
    }

    @Test func failedGrantAcceptDoesNotOpenGrant() async {
        let fake = FakeFlowActions()
        fake.proposalOK = false
        #expect(await StudioFlowCommands.acceptProposal(F.proposal(F.grantJSON), fake) == false)
        #expect(fake.events == ["proposal:accept"] && fake.grants.isEmpty)
    }

    @Test func trialAcceptOnlyAccepts() async {
        let fake = FakeFlowActions()
        #expect(await StudioFlowCommands.acceptProposal(F.proposal(F.trialJSON), fake))
        #expect(fake.events == ["proposal:accept"] && fake.grants.isEmpty)
    }

    @Test func dismissSendsDismissOnly() async {
        let fake = FakeFlowActions()
        #expect(await StudioFlowCommands.dismissProposal(F.proposal(F.grantJSON), fake))
        #expect(fake.proposals.count == 1 && fake.proposals[0].id == "prop_grant" && fake.proposals[0].action == "dismiss")
        #expect(fake.grants.isEmpty)
    }

    @Test func closedProposalsAreReadOnly() async {
        let fake = FakeFlowActions()
        let accepted = F.proposal(F.grantJSON.replacingOccurrences(of: #""state":"open""#, with: #""state":"accepted""#))
        let dismissed = F.proposal(F.trialJSON.replacingOccurrences(of: #""state":"open""#, with: #""state":"dismissed""#))
        #expect(StudioProposalLogic.acceptLabel(accepted) == nil && StudioProposalLogic.acceptLabel(dismissed) == nil)
        #expect(StudioProposalLogic.stateLine(accepted)?.hasPrefix("수락함") == true)
        #expect(StudioProposalLogic.stateLine(dismissed) == "닫은 제안")
        #expect(await StudioFlowCommands.acceptProposal(accepted, fake) == false)
        #expect(await StudioFlowCommands.dismissProposal(dismissed, fake) == false)
        let unknown = F.proposal(#"{"id":"p9","kind":"future","state":"open","title":"t","data":{}}"#)
        #expect(await StudioFlowCommands.acceptProposal(unknown, fake) == false)   // 모르는 종류는 닫기만
        #expect(fake.events.isEmpty)
    }

    @Test func relayLineShowsSummary() {
        let item = StudioDevTimelineItem(seq: 5, kind: "relay", actor: "system", summary: "시작 카드가 도착했어요")
        let host = NSHostingView(rootView: StudioRelayLine(item: item).frame(width: 300))
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 40)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height > 0)
        #expect(StudioRelayLine(item: item).item.summary == "시작 카드가 도착했어요")
    }
}

/// 푸시 승인 카드가 실제 창에서 보이는 것.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioPushCardTests {
    @Test func cardHidesTheButtonWhileThePushIsChecked() async throws {
        for (capabilities, checking) in [(["status"], true), (StudioFixture.workspaceCapabilities, false)] {
            let job = StudioFixture.workspaceJob("w", capabilities: capabilities)
            let window = RowInteraction.show(StudioPushApprovalCard(job: job, actions: FakeFlowActions()).frame(width: 420),
                                             size: CGSize(width: 440, height: 240))
            defer { RowInteraction.close(window) }
            try #require(await waitUntil(timeout: .seconds(10)) { !RowInteraction.find(window, identifier: "studio.flow.push").isEmpty })
            #expect(RowInteraction.find(window, identifier: "studio.flow.push.review").isEmpty == checking)
            let texts = RowInteraction.nodes(window).compactMap(\.text)
            #expect(texts.contains("푸시 결과를 확인하고 있어요. 1분마다 확인해 알려 드려요") == checking, "\(texts)")
        }
    }

    /// 카드와 채팅 상단의 상태 줄은 같은 근거를 쓴다: 서버가 확인하기 전에는 흐름이 뭐라 하든 마쳤다고 하지 않는다.
    @Test func cardAndStatusLineWaitForTheServersCheck() async throws {
        typealias F = FlowFixture
        let said = F.flow(mode: "general", status: "completed", progress: "pushed", pushState: "pushed")
        let again = F.flow(mode: "general", progress: "done", pushState: "pushed")
        let checking = "푸시 결과를 확인하고 있어요. 1분마다 확인해 알려 드려요", pushed = "이 대상의 푸시를 마쳤습니다."
        let cases: [(name: String, job: StudioDevJob, card: String?, line: String?)] = [
            ("흐름만 올렸다고 함", F.job(said), checking, "푸시 결과 확인 중"),
            ("서버가 확인한 뒤 다시 엶", F.job(said, pushed: true), pushed, "푸시 완료"),
            ("다시 열고 새 커밋을 만듦", F.job(again), nil, "미푸시"),
            ("푸시가 확인되어 완료", F.job(nil, pushed: true, completed: true), pushed, nil),
            ("손으로 완료 처리", F.job(nil, completed: true), nil, nil),
        ]
        for (name, job, card, line) in cases {
            let view = VStack { StudioPaseoFlowHeader(job: job); StudioPushApprovalCard(job: job, actions: FakeFlowActions()) }
            let window = RowInteraction.show(view.frame(width: 420), size: CGSize(width: 440, height: 300))
            defer { RowInteraction.close(window) }
            try #require(await waitUntil(timeout: .seconds(10)) { !RowInteraction.find(window, identifier: "studio.flow.push").isEmpty })
            let texts = RowInteraction.nodes(window).compactMap(\.text)
            #expect([checking, pushed].filter(texts.contains) == [card].compactMap { $0 }, "\(name): \(texts)")
            #expect(RowInteraction.find(window, identifier: "studio.flow.push.review").isEmpty == (card != nil), "\(name)")
            let status = RowInteraction.find(window, identifier: "studio.flow.status").compactMap(\.text)
            #expect(status.contains { $0.contains(line ?? "") } == (line != nil), "\(name): \(status)")
        }
    }
}

/// 확인만으로 끝난 작업(`no_push`)의 시작 카드. 실제 창에 띄워 보이는 것과 누른 결과를 본다.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioFinishedStartTests {
    typealias F = FlowFixture
    static let finished = "studio.flow.start.finished", resume = "studio.flow.start.resume"
    static let begin = "studio.flow.start.begin", solo = "studio.flow.start.method.solo"
    static let chosen = #"{"method":"solo","build":null,"model":null,"review":null,"placement":"wait"}"#

    /// 비행 일지처럼 스크롤되는 자리. 카드가 커져도 창은 같은 크기다.
    fileprivate struct Slot: View {
        static let size = CGSize(width: 600, height: 820)
        let job: StudioDevJob
        let actions: FakeFlowActions
        var body: some View {
            ScrollView {
                StudioFlowStartCard(job: job, actions: actions, card: "c1")
            }
            .frame(width: Self.size.width, height: Self.size.height)
        }
    }

    /// 실제 창에 띄운 시작 카드 하나. 따로 정하지 않으면 개발 기본값은 단독개발이다.
    @MainActor
    fileprivate final class Card {
        let fake = FakeFlowActions()
        let window: NSWindow
        private let host: NSHostingView<Slot>

        init(_ job: StudioDevJob, prepare: (FakeFlowActions) -> Void = { $0.defaults = FlowFixture.defaults("solo") }) throws {
            prepare(fake)
            window = RowInteraction.show(Slot(job: job, actions: fake), size: Slot.size)
            host = try #require(window.contentView as? NSHostingView<Slot>)
        }
        func close() { RowInteraction.close(window) }
        /// 같은 자리의 카드가 새로 받은 작업을 그린다.
        func update(_ job: StudioDevJob) { host.rootView = Slot(job: job, actions: fake) }

        var texts: [String] { RowInteraction.nodes(window).compactMap(\.text) }
        /// 화면에 있는 시작 카드 부품의 식별자.
        var parts: Set<String> {
            Set(RowInteraction.nodes(window).compactMap(\.identifier).filter { $0.hasPrefix("studio.flow") })
        }
        /// 고른 칩의 식별자.
        var picked: Set<String> { Set(RowInteraction.nodes(window).filter(\.isSelected).compactMap(\.identifier)) }
        func enabled(_ identifier: String) -> Bool {
            StudioViewLabels.nodes(window).first { $0.identifier == identifier }?.enabled == true
        }
        func settles(_ condition: () -> Bool) async -> Bool {
            await waitFor { host.layoutSubtreeIfNeeded(); return condition() }
        }
        func shows(_ identifier: String) async -> Bool { await settles { parts.contains(identifier) } }

        private func visibleButton(_ identifier: String) -> AXNode? {
            let visible = window.convertToScreen(window.contentLayoutRect)
            return RowInteraction.find(window, identifier: identifier).first { node in
                let frame = node.frame
                return !frame.isEmpty && visible.contains(CGPoint(x: frame.midX, y: frame.midY))
            }
        }

        private func scrollToEnd() throws {
            func findScroll(in view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView { return scroll }
                for child in view.subviews {
                    if let scroll = findScroll(in: child) { return scroll }
                }
                return nil
            }
            host.layoutSubtreeIfNeeded()
            let scroll = try #require(findScroll(in: host))
            let document = try #require(scroll.documentView)
            let clip = scroll.contentView
            let bottom = document.isFlipped ? max(document.bounds.minY, document.bounds.maxY - clip.bounds.height) : document.bounds.minY
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: bottom))
            scroll.reflectScrolledClipView(clip)
        }

        /// 부하로 누름이 유실되면 다시 누른다.
        func press(_ identifier: String, until done: () -> Bool) async throws {
            for _ in 0..<5 where !done() {
                if identifier == StudioFinishedStartTests.begin, visibleButton(identifier) == nil {
                    try scrollToEnd()
                    try #require(await settles { visibleButton(identifier) != nil }, "보이는 시작 버튼 없음 \(identifier)")
                }
                let node = try #require(visibleButton(identifier), "창 안에서 버튼을 찾지 못함 \(identifier)")
                await RowInteraction.click(window, node)
                for _ in 0..<100 where !done() {
                    try await Task.sleep(for: .milliseconds(10))
                    host.layoutSubtreeIfNeeded()
                }
            }
            let frames = RowInteraction.find(window, identifier: identifier).map(\.frame)
            try #require(done(), "누른 버튼 \(identifier), 창 \(window.frame), 버튼 \(frames)")
        }
        /// 시작 화면을 펴고 기본값이 채워지기를 기다린다.
        func expand() async throws {
            try #require(await shows(StudioFinishedStartTests.resume))
            try await press(StudioFinishedStartTests.resume) { parts.contains(StudioFinishedStartTests.begin) }
            try #require(await shows("studio.flow.start.scope"))
        }
    }

    private static func job(_ progress: String, choice: String = "null", id: String = "job_example_1") -> StudioDevJob {
        let job = F.job(F.flow(progress: progress, choice: choice))
        // swiftlint:disable:next force_try
        let json = String(decoding: try! JSONEncoder().encode(job), as: UTF8.self)
        return F.decode(StudioDevJob.self, json.replacingOccurrences(of: "job_example_1", with: id))
    }

    @Test("T-1.1 푸시할 것 없이 끝났으면 완료 상자와 단추만 보인다")
    func finishedCardShowsOnlyNoticeAndButton() async throws {
        let card = try Card(Self.job("no_push"))
        defer { card.close() }
        #expect(await card.shows(Self.resume))
        #expect(card.parts == [Self.finished, Self.resume])
        #expect(card.texts.contains("확인 완료 · 푸시할 것이 없어요"), "\(card.texts)")
        #expect(card.texts.contains("이어서 개발 시작"), "\(card.texts)")
    }

    @Test("T-1.2a 단추를 누르면 시작 화면이 나오고 아무 명령도 가지 않는다")
    func resumeOpensStartFormWithoutSending() async throws {
        let card = try Card(Self.job("no_push"))
        defer { card.close() }
        try #require(await card.shows(Self.resume))
        #expect(card.fake.flows.isEmpty)
        try await card.expand()
        #expect(card.parts.isSuperset(of: ["studio.flow.start", Self.solo, "studio.flow.start.scope", Self.begin]))
        #expect(card.parts.isDisjoint(with: [Self.finished, Self.resume]))
        #expect(card.fake.flows.isEmpty && card.fake.options.isEmpty && card.fake.answers.isEmpty && card.fake.pushOpened == 0)
    }

    @Test("T-1.2b 이어서 시작하면 begin_development가 지금과 같은 내용으로 한 번 간다")
    func resumedStartSendsSameCommandOnce() async throws {
        let card = try Card(Self.job("no_push"))
        defer { card.close() }
        try await card.expand()
        try await card.press(Self.begin) { !card.fake.flows.isEmpty }
        #expect(await card.shows("studio.flow.start.saved"))                    // 받아들여지면 완료 상자로 돌아가지 않는다
        #expect(card.fake.flows.map(\.action) == ["begin_development"])
        #expect(card.fake.flows.first?.input == ["method": .string("solo"), "build": .null, "model": .null, "review": .null,
                                                 "placement": .string("wait"), "scope": .string("엑셀 파일을 분석하는 도구를 만들어 줘")])
    }

    @Test("T-1.3 no_push가 아니면 시작 화면이, 이미 골랐으면 그 선택이 바로 보인다", arguments: ["plan", "active", "done"])
    func otherProgressAndChosenStartAreUnchanged(progress: String) async throws {
        let card = try Card(Self.job(progress))
        defer { card.close() }
        #expect(await card.shows(Self.begin))
        #expect(card.parts.isDisjoint(with: [Self.finished, Self.resume]))
        for value in [progress, "no_push"] {
            let chosen = try Card(Self.job(value, choice: Self.chosen))
            defer { chosen.close() }
            #expect(await chosen.shows("studio.flow.start.saved"))
            #expect(chosen.parts.isDisjoint(with: [Self.finished, Self.resume, Self.begin]))
        }
    }

    @Test("펼친 시작 화면은 다시 끝나거나 다른 작업이 되면 남지 않는다")
    func expansionEndsWithItsWork() async throws {
        let card = try Card(Self.job("no_push"))
        defer { card.close() }
        try await card.expand()
        card.update(Self.job("no_push"))                                        // 같은 상태를 다시 받은 것으로는 닫히지 않는다
        #expect(await card.shows(Self.begin))
        #expect(!card.parts.contains(Self.finished))

        card.update(Self.job("active"))
        #expect(await card.shows(Self.begin))
        card.update(Self.job("no_push"))
        #expect(await card.shows(Self.finished))
        #expect(!card.parts.contains(Self.begin))

        try await card.expand()
        card.update(Self.job("no_push", id: "job_example_2"))
        #expect(await card.shows(Self.finished))
        #expect(!card.parts.contains(Self.begin))
    }
}

/// 시작 카드의 처음 값은 개발 기본값이다. 실제 창에 띄워 보이는 것과 누른 결과를 본다.
@MainActor
@Suite(.serialized, .oneWindow) struct StudioStartDefaultsTests {
    typealias F = FlowFixture
    private typealias Card = StudioFinishedStartTests.Card
    static let start = "studio.flow.start.", begin = start + "begin", note = start + "defaults"
    static let scope = JSONValue.string("엑셀 파일을 분석하는 도구를 만들어 줘")

    private static func fill(_ fake: FakeFlowActions) {
        fake.defaults = F.defaults("parallel")
        fake.models["claude"] = F.defaultModels
        fake.reviewOptions = F.defaultReviews
    }

    @Test func defaultsAreShownAndOneClickStartsWithThem() async throws {
        let card = try Card(F.job(F.flow()), prepare: Self.fill)
        defer { card.close() }
        try #require(await card.settles { card.enabled(Self.begin) }, "\(card.texts)")
        #expect(card.picked == [Self.start + "method.parallel", Self.start + "provider.claude", Self.start + "model.model-example",
                                Self.start + "thinking.medium", "studio.flow.review.on", "studio.flow.review.provider.codex",
                                "studio.flow.review.model.model-example-2", "studio.flow.review.thinking.high"])
        #expect(!card.parts.contains(Self.note))
        #expect(card.fake.flows.isEmpty && card.fake.defaultsRead == 1)          // 채우기만으로는 시작하지 않는다

        try await card.press(Self.begin) { !card.fake.flows.isEmpty }
        #expect(await card.shows(Self.start + "saved"))
        #expect(card.fake.flows.map(\.action) == ["begin_development"])
        #expect(card.fake.flows.first?.input == [
            "method": .string("parallel"), "build": .null, "placement": .string("wait"), "scope": Self.scope,
            "model": .object(["provider": .string("claude"), "model": .string("model-example"), "thinking": .string("medium")]),
            "review": .object(["provider": .string("codex"), "model": .string("model-example-2"), "thinking": .string("high")]),
        ])
    }

    @Test func lateDefaultsDoNotReplaceWhatTheUserPicked() async throws {
        let gate = StudioGate()
        let card = try Card(F.job(F.flow())) { Self.fill($0); $0.defaultsGate = gate }
        defer { card.close() }
        try #require(await card.shows(Self.note))
        #expect(card.texts.contains("개발 기본값을 불러오는 중…") && card.picked.isEmpty)
        try await card.press(Self.start + "method.solo") { card.picked == [Self.start + "method.solo"] }
        #expect(!card.parts.contains(Self.note))

        await gate.open()
        try #require(await card.settles { card.fake.defaultsRead == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(await card.settles { card.picked == [Self.start + "method.solo"] })
        try await card.press(Self.begin) { !card.fake.flows.isEmpty }
        #expect(card.fake.flows.first?.input["method"] == .string("solo"))
    }

    @Test func cardStartsWithoutDefaults() async throws {
        let card = try Card(F.job(F.flow())) { _ in }
        defer { card.close() }
        #expect(await card.settles { card.texts.contains("개발 기본값을 불러오지 못했어요. 직접 골라 시작할 수 있어요.") })
        #expect(card.picked.isEmpty && !card.enabled(Self.begin))
        try await card.press(Self.start + "method.solo") { card.enabled(Self.begin) }
        try await card.press(Self.begin) { !card.fake.flows.isEmpty }
        #expect(card.fake.flows.first?.input["method"] == .string("solo"))
    }

    @Test func modelMissingFromTheListIsLeftToPickAndTheRestStays() async throws {
        let card = try Card(F.job(F.flow())) {
            Self.fill($0)
            $0.defaults = F.defaults("parallel", implement: .init(provider: "claude", model: "gone", thinking: "medium"))
        }
        defer { card.close() }
        try #require(await card.settles { card.texts.contains("먼저 고를 것: 구현 모델") }, "\(card.texts)")
        #expect(!card.enabled(Self.begin) && !card.picked.contains { $0.hasPrefix(Self.start + "model.") })
        try await card.press(Self.start + "model.model-example") { card.parts.contains(Self.start + "thinking.low") }
        try await card.press(Self.start + "thinking.low") { card.enabled(Self.begin) }
        try await card.press(Self.begin) { !card.fake.flows.isEmpty }
        let input = try #require(card.fake.flows.first?.input)
        #expect(input["model"] == .object(["provider": .string("claude"), "model": .string("model-example"), "thinking": .string("low")]))
        #expect(input["review"] == .object(["provider": .string("codex"), "model": .string("model-example-2"), "thinking": .string("high")]))
    }

    /// 기본값이 검증을 켜므로, 검증 후보를 한 번 읽지 못한 것으로 막히면 안 된다.
    @Test func failedReviewListCanBeReadAgain() async throws {
        let card = try Card(F.job(F.flow())) { Self.fill($0); $0.reviewOptions = nil }
        defer { card.close() }
        try #require(await card.shows("studio.flow.review.retry"))
        #expect(!card.enabled(Self.begin) && !card.texts.contains("검증 후보를 불러오는 중…"), "\(card.texts)")
        card.fake.reviewOptions = F.defaultReviews
        try await card.press("studio.flow.review.retry") { card.enabled(Self.begin) }
        #expect(!card.parts.contains("studio.flow.review.retry"))
    }

    /// 헤드가 맡긴 개발은 서버가 시작한다. 열려 있던 시작 화면은 시작한 값으로 바뀐다.
    @Test func startByTheServerReplacesTheOpenForm() async throws {
        let card = try Card(F.job(F.flow()), prepare: Self.fill)
        defer { card.close() }
        try #require(await card.settles { card.enabled(Self.begin) })
        card.update(F.job(F.flow(mode: "federated", method: "parallel", choice: """
        {"method":"parallel","build":null,"model":{"provider":"claude","model":"model-example","thinking":"medium"},
         "review":{"provider":"codex","model":"model-example-2","thinking":"high"},"placement":"wait"}
        """)))
        #expect(await card.shows(Self.start + "saved"))
        #expect(!card.parts.contains(Self.begin))
        let texts = card.texts
        for text in ["병렬개발 · 시작 설정", "하위 에이전트 · Claude Code · model-example · medium", "계획 검증 · Codex · model-example-2 · high"] {
            #expect(texts.contains(text), "\(text) 없음: \(texts)")
        }
        #expect(card.fake.flows.isEmpty)
    }
}

/// T-A11(REQ-5): 계약 12 시작 화면의 '개발 시작'은 flow.start.wait(이전 카드용 판정)를 보지 않는다.
@MainActor
@Suite struct StudioFlowStartButtonTests {
    typealias F = FlowFixture
    static let alreadyStarted = "구현이 이미 시작됐습니다"

    @Test func startButtonIgnoresWaitSendsOnceAndRetriesAfterRejection() async throws {
        let fake = FakeFlowActions()
        let flow = F.flow(wait: [Self.alreadyStarted])
        let draft = StudioStartDraft.initial(scope: flow.start.scope, defaults: F.defaults("solo"))
        #expect(StudioStartBegin.enabled(draft, nil, nil, busy: false))      // 앞 상자를 다 골랐으면 wait와 무관하게 켜진다
        #expect(!StudioStartBegin.enabled(draft, nil, nil, busy: true))
        #expect(!StudioStartBegin.enabled(StudioStartDraft(scope: flow.start.scope), nil, nil, busy: false))

        fake.result = F.decode(StudioDevFlowResult.self, #"{"ok":false,"detail":"같은 폴더에서 다른 구현이 진행 중입니다."}"#)
        let rejected = try #require(await StudioStartBegin.send(draft, nil, nil, fake))
        #expect(fake.flows.map(\.action) == ["begin_development"])            // 한 번만 보냈다
        #expect(rejected.message == "같은 폴더에서 다른 구현이 진행 중입니다." && rejected.choice == nil)
        #expect(StudioStartBegin.enabled(draft, nil, nil, busy: false))      // 거절 뒤 다시 누를 수 있다

        fake.result = F.decode(StudioDevFlowResult.self, #"{"ok":true,"detail":"시작했습니다."}"#)
        let accepted = try #require(await StudioStartBegin.send(draft, nil, nil, fake))
        #expect(fake.flows.map(\.action) == ["begin_development", "begin_development"])
        #expect(accepted.choice?.method == "solo" && accepted.choice?.placement == "wait")
        #expect(await StudioStartBegin.send(StudioStartDraft(scope: "범위"), nil, nil, fake) == nil)   // 다 고르지 않으면 보내지 않는다
        #expect(fake.flows.count == 2)
    }
}
