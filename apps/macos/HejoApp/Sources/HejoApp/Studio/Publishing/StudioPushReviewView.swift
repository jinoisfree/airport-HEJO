import Foundation
import HejoCore
import Observation
import SwiftUI

/// 푸시 검토 화면의 상태. 승인 불리언을 보내거나 채팅 문장에 반응하는 경로는 없다.
/// idle → preparing → ready → confirming → pushed | unknown | failed. unknown에서는 다시 확인만 한다.
@Observable @MainActor
final class StudioPushReviewModel {
    enum Phase: Equatable {
        case idle, preparing, ready, confirming, pushed, unknown, rechecking
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var job: StudioDevJob
    private(set) var push: StudioDevPush?
    private(set) var deadline: Date?
    /// 준비 이후 대상이 바뀌어 서버가 승인을 무효로 했다(409). 다음 최종 버튼에서 지운다.
    private(set) var invalidated = false
    private(set) var notice: String?
    /// 이 화면에서 한 번이라도 확인을 보낸 승인 ID. 같은 승인으로는 다시 보내지 않는다.
    private(set) var usedApprovals = Set<String>()
    private(set) var confirmCalls = 0

    private let client: any PushReviewClient
    private let now: @MainActor () -> Date

    init(job: StudioDevJob, client: any PushReviewClient, now: @escaping @MainActor () -> Date = { Date() }) {
        self.job = job
        self.client = client
        self.now = now
    }

    static func requestID() -> String { UUID().uuidString.lowercased() }

    var targetLabel: String? { push.flatMap { StudioTargets.label(for: $0.target) } }

    func remaining(at date: Date? = nil) -> Int {
        guard let deadline else { return 0 }
        return max(0, Int((deadline.timeIntervalSince(date ?? now())).rounded(.up)))
    }

    func isExpired(at date: Date? = nil) -> Bool {
        guard let deadline else { return true }
        return (date ?? now()) >= deadline
    }

    /// 최종 버튼을 막는 사유. 하나라도 있으면 버튼을 끈다.
    func blockers(at date: Date? = nil) -> [String] {
        guard let push else { return ["검토할 대상이 없어요."] }
        var reasons = [String]()
        if StudioTargets.label(for: push.target) == nil { reasons.append("알 수 없는 게시 대상이에요.") }
        if push.commit.wholeMatch(of: /[a-f0-9]{40}/) == nil { reasons.append("전체 커밋 해시(40자)를 확인할 수 없어요.") }
        if push.checks.isEmpty { reasons.append("시험·검증 결과가 없어요.") }
        let failed = push.checks.filter { !$0.passed }.map(\.name)
        if !failed.isEmpty { reasons.append("실패한 검사: " + failed.joined(separator: ", ")) }
        if !push.conflicts.isEmpty { reasons.append("충돌: " + push.conflicts.joined(separator: ", ")) }
        if usedApprovals.contains(push.approvalID) { reasons.append("이미 사용한 승인이에요. 다시 준비해 주세요.") }
        if isExpired(at: date) { reasons.append("승인 시간이 지났어요. 다시 준비해 주세요.") }
        return reasons
    }

    func canConfirm(at date: Date? = nil) -> Bool { phase == .ready && blockers(at: date).isEmpty }

    var canPrepare: Bool {
        switch phase {
        case .idle, .ready, .failed: true
        default: false
        }
    }

    /// 아무것도 보내지 않는 준비. 서버가 정책·충돌·검증을 다시 검사하고 새 승인 ID를 준다.
    func prepare() async {
        guard canPrepare else { return }
        phase = .preparing
        push = nil
        deadline = nil
        do {
            let prepared = try await client.prepare(requestID: Self.requestID(), job: job)
            guard phase == .preparing else { return }
            guard prepared.job.jobID == job.jobID, !usedApprovals.contains(prepared.push.approvalID) else {
                phase = .failed("서버가 같은 작업의 새 승인을 돌려주지 않았어요. 다시 준비해 주세요.")
                return
            }
            job = prepared.job
            push = prepared.push
            let local = now().addingTimeInterval(30)
            let server = Self.date(prepared.push.expiresAt)
            deadline = server.map { min($0, local) }
            phase = .ready
        } catch {
            guard phase == .preparing else { return }
            phase = .failed(Self.reason(error, preparing: true))
        }
    }

    /// 사용자 최종 버튼. 한 승인으로 한 번만 보낸다. 이중 클릭은 상태 전이로 막는다.
    func confirm() async {
        guard canConfirm(), let push else { return }
        phase = .confirming
        usedApprovals.insert(push.approvalID)
        invalidated = false
        notice = nil
        confirmCalls += 1
        do {
            let result = try await client.confirm(requestID: Self.requestID(), job: job, push: push)
            job = result.job
            phase = result.push.state == "pushed" && (result.push.commit == nil || result.push.commit == push.commit)
                ? .pushed : .unknown
        } catch {
            switch PushConfirmError.classify(error) {
            case .invalidated:
                invalidated = true
                notice = "준비 이후 대상이나 작업이 바뀌어 이 승인은 무효가 됐어요. 새 대상을 확인하고 다시 승인해 주세요."
                phase = .failed("승인이 무효가 됐어요.")
                await prepare()
            case .notSent:
                phase = .failed("확인을 보내지 못했어요. 승인 중계 연결을 확인하고 다시 준비해 주세요.")
            case .rejected(let status):
                phase = .failed(status == 403
                    ? "서버가 사용자 확인 동의를 확인하지 못해 실행하지 않았어요. 다시 준비해 주세요."
                    : "서버가 요청을 거절해 실행하지 않았어요(\(status)).")
            case .unknown:
                phase = .unknown
            }
        }
    }

    /// 결과 불명에서만 쓴다. 실행하지 않고 원격 반영만 확인한다.
    func recheck() async {
        guard phase == .unknown else { return }
        phase = .rechecking
        do {
            let result = try await client.recheck(job: job)
            job = result.job
            switch result.push.state {
            case "pushed":
                phase = .pushed
            case "not_pushed":
                // 기존 승인은 폐기한다. 새 승인 ID를 받고 사용자가 최종 버튼을 다시 눌러야 한다.
                notice = "원격에 반영되지 않았어요. 기존 승인은 폐기했어요. 다시 확인하고 승인해 주세요."
                push = nil
                deadline = nil
                phase = .idle
                await prepare()
            default:
                phase = .unknown
            }
        } catch {
            phase = .unknown
        }
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    private static func reason(_ error: any Error, preparing: Bool) -> String {
        if let error = error as? HejoError {
            switch error {
            case .conflict: return "작업이 바뀌었거나 이미 처리 중이에요. 상태를 확인해 주세요."
            case .forbidden: return "이 작업을 푸시할 권한이 없거나 대상 정책이 막았어요."
            case .connectionFailed: return "서버에 연결할 수 없어요."
            case .http(let status, _) where status == 503: return "개발 세션에 연결할 수 없어요."
            default: break
            }
        }
        return preparing ? "푸시 대상을 준비하지 못했어요." : "요청을 처리하지 못했어요."
    }
}

/// 채팅 상단 Push에서 시트로 띄우는 검토 화면. 최종 버튼만 실행을 요청한다.
struct StudioPushReviewView: View {
    // Command Line Tools SDK에서는 @State가 매크로라 State를 직접 보관한다(SettingsLocal과 같은 이유).
    private let storage: State<StudioPushReviewModel>
    private var model: StudioPushReviewModel { storage.wrappedValue }
    private let onDone: (StudioDevJob) -> Void

    init(job: StudioDevJob, client: any PushReviewClient, onDone: @escaping (StudioDevJob) -> Void) {
        storage = State(initialValue: StudioPushReviewModel(job: job, client: client))
        self.onDone = onDone
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 10) {
                Text("푸시 검토").font(.headline)
                if let notice = model.notice { Text(notice).foregroundStyle(.orange) }
                if let push = model.push { details(push, at: context.date) }
                status(at: context.date)
                actions(at: context.date)
            }
            .padding()
            .frame(minWidth: 520, alignment: .leading)
        }
        .task { if model.phase == .idle { await model.prepare() } }
        .onChange(of: model.phase) { _, phase in
            if phase == .pushed { onDone(model.job) }
        }
    }

    @ViewBuilder private func details(_ push: StudioDevPush, at date: Date) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            row("대상", model.targetLabel ?? "알 수 없는 대상")
            row("원격", push.remote)
            row("브랜치", push.branch)
            row("커밋", push.commit)
            row("기준", push.base.isEmpty ? "빈 원격(최초 커밋)" : push.base)
            row("남은 시간", model.isExpired(at: date) ? "만료" : "\(model.remaining(at: date))초")
        }
        .textSelection(.enabled)
        Text("변경 파일 \(push.files.count)개").font(.subheadline)
        ScrollView {
            VStack(alignment: .leading) {
                ForEach(push.files, id: \.self) { Text(verbatim: $0).font(.caption.monospaced()) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 120)
        Text(verbatim: push.summary).foregroundStyle(.secondary).textSelection(.enabled)
        Text("시험·검증").font(.subheadline)
        ForEach(push.checks, id: \.self) { check in
            Label(check.name, systemImage: check.passed ? "checkmark.circle" : "xmark.octagon")
                .foregroundStyle(check.passed ? Color.primary : Color.red)
        }
        Text(push.conflicts.isEmpty ? "충돌 없음" : "충돌 \(push.conflicts.count)건").font(.subheadline)
        ForEach(push.conflicts, id: \.self) { Text(verbatim: $0).foregroundStyle(.red) }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(verbatim: value).font(.body.monospaced())
        }
    }

    @ViewBuilder private func status(at date: Date) -> some View {
        switch model.phase {
        case .idle, .preparing: ProgressView("대상과 검사 결과를 다시 확인하고 있어요.")
        case .confirming: ProgressView("한 번만 실행을 요청했어요. 결과를 기다리고 있어요.")
        case .rechecking: ProgressView("원격 반영 여부를 확인하고 있어요.")
        case .pushed: Text("원격 반영을 확인했어요.")
        case .unknown: Text("실행 결과를 확인하지 못했어요. 다시 실행하지 않아요. 원격 반영 여부만 다시 확인할 수 있어요.")
        case .failed(let reason): Text(reason).foregroundStyle(.red)
        case .ready:
            ForEach(model.blockers(at: date), id: \.self) { Text($0).foregroundStyle(.red) }
        }
    }

    @ViewBuilder private func actions(at date: Date) -> some View {
        HStack {
            if model.phase == .unknown {
                Button("다시 확인") { Task { await model.recheck() } }
            } else {
                if model.canPrepare, model.phase != .idle {
                    Button("다시 준비") { Task { await model.prepare() } }
                }
                Spacer()
                Button("푸시 승인") { Task { await model.confirm() } }
                    .disabled(!model.canConfirm(at: date))
            }
        }
    }
}
