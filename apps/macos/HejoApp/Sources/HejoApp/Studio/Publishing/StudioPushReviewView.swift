import Foundation
import HejoCore
import Observation
import SwiftUI

extension StudioDevJob {
    /// 푸시를 보내는 중이거나 결과를 확인하는 중이다(계약 6절 **푸시 완료**). 보관 칸이 없는 이전 서버의 응답으로는 알 수 없다.
    var isCheckingPush: Bool { archived == false && !can("archive") }
}

/// 푸시 검토 화면의 상태. 승인 불리언을 보내거나 채팅 문장에 반응하는 경로는 없다.
/// idle → preparing → ready → confirming → pushed | unknown | failed. unknown에서는 아무것도 하지 않고 서버의 확인을 기다린다.
@Observable @MainActor
final class StudioPushReviewModel {
    enum Phase: Equatable {
        case idle, preparing, ready, confirming, pushed, unknown
        case failed(String)
    }

    static let checkingNote = "푸시 결과를 확인하고 있어요. 1분마다 확인해 알려 드려요"
    static let finishedNote = "푸시가 확인되지 않은 채 완료 처리된 작업이에요. 푸시하려면 작업을 다시 열어 주세요."

    private(set) var phase: Phase = .idle
    private(set) var job: StudioDevJob
    private(set) var review: StudioPushReview?
    /// 누른 승인을 푸시하지 않은 까닭. 새로 준비한 내용 위에 보인다.
    private(set) var notice: String?
    /// 서버가 받았거나 받았는지 모르는 승인 번호. 같은 승인으로는 다시 보내지 않는다.
    private var spent = Set<String>()

    private let client: any PushReviewClient
    private let now: @MainActor () -> Date

    init(job: StudioDevJob, client: any PushReviewClient, now: @escaping @MainActor () -> Date = { Date() }) {
        self.job = job
        self.client = client
        self.now = now
    }

    var targetLabel: String? { review.flatMap { StudioTargets.label(for: $0.push.target) } }

    /// 서버의 검사 이름을 화면에 쓸 말로 바꾼다.
    static func checkLabel(_ name: String) -> String {
        switch name {
        case "policy": "정해진 저장소와 브랜치"
        case "conflicts": "원격과 작업 폴더의 상태"
        case "paths": "바뀐 파일의 범위"
        case "changes": "올릴 새 커밋"
        default: "그 밖의 검사"
        }
    }

    /// 서버가 준 이유(push.reasons)와 기기 등록 말고 최종 버튼을 막는 것.
    var blockers: [String] {
        guard let push = review?.push else { return [] }
        var out = [String]()
        if targetLabel == nil { out.append("알 수 없는 게시 대상이에요.") }
        if push.checks.isEmpty { out.append("검사 결과가 없어요.") }
        let failed = push.checks.filter { !$0.passed }.map { Self.checkLabel($0.name) }
        if !failed.isEmpty { out.append("통과하지 못한 검사: " + failed.joined(separator: ", ")) }
        if let approval = push.approval {
            if approval.commit.wholeMatch(of: /[a-f0-9]{40}/) == nil { out.append("전체 커밋 해시(40자)를 확인할 수 없어요.") }
            if spent.contains(approval.approvalID) {
                out.append("이미 한 번 보낸 승인이에요. 창을 닫고 작업 상태를 확인한 뒤 다시 열어 주세요.")
            }
            if now() >= approval.expiresAt { out.append("승인할 수 있는 시간이 지났어요. 다시 준비해 주세요.") }
        } else if push.reasons.isEmpty {
            out.append("승인할 내용을 받지 못했어요. 다시 준비해 주세요.")
        }
        return out
    }

    var canConfirm: Bool {
        guard phase == .ready, let review, review.push.approval != nil else { return false }
        return review.enrollment == .ready && review.push.reasons.isEmpty && review.push.conflicts.isEmpty && blockers.isEmpty
    }

    var canPrepare: Bool {
        switch phase {
        case .idle, .ready, .failed: true
        default: false
        }
    }

    /// 아무것도 보내지 않는 준비. 서버가 원격을 새로 읽고 모든 검사를 다시 한다.
    func prepare() async {
        guard canPrepare else { return }
        notice = nil
        await load()
    }

    private func load() async {
        phase = .preparing
        review = nil
        do {
            guard try await refresh() else { return }
            let prepared = try await client.prepare(requestID: UUID().uuidString.lowercased(), job: job)
            guard prepared.job.jobID == job.jobID else { throw HejoError.unexpected("다른 작업의 푸시 검토") }
            job = prepared.job
            review = prepared
            phase = .ready
        } catch {
            phase = .failed(Self.reason(error))
        }
    }

    /// 작업의 지금 상태를 읽는다. 작업이 끝났거나 결과를 확인하는 중이면 그 상태로 바꾸고 false다.
    /// 손으로 완료 처리한 작업은 푸시가 끝난 것이 아니다.
    private func refresh() async throws -> Bool {
        let current = try await client.status(jobID: job.jobID)
        guard current.jobID == job.jobID else { throw HejoError.unexpected("다른 작업의 상태") }
        job = current
        if job.completed {
            phase = job.pushProgress == .pushed ? .pushed : .failed(Self.finishedNote)
        } else if job.isCheckingPush {
            phase = .unknown
        } else {
            return true
        }
        return false
    }

    /// 사용자 최종 버튼. 화면에 보인 승인 하나를 한 번만 보낸다. 이중 클릭은 상태로 막는다.
    /// 보내지 않은 것이 확인되면 새로 준비만 하고, 다시 보내려면 사용자가 버튼을 다시 눌러야 한다.
    func confirm() async {
        guard canConfirm, let review, let approval = review.push.approval else { return }
        phase = .confirming
        notice = nil
        do {
            let result = try await client.confirm(review)
            job = result.job
            phase = job.pushProgress == .pushed ? .pushed : .unknown
        } catch {
            switch PushConfirmError.classify(error) {
            case .invalidated(let reasons):
                spent.insert(approval.approvalID)
                notice = (["승인한 뒤 상태가 바뀌어 푸시하지 않았어요."] + reasons.map(\.title)).joined(separator: " ")
                await load()
            case .rejected(status: 403):
                notice = "서버가 이 Mac의 승인을 확인하지 못해 푸시하지 않았어요. 승인 기기 등록과 이 Mac의 날짜·시간을 확인해 주세요."
                await load()
            case .notEnrolled(let enrollment):
                self.review = StudioPushReview(job: review.job, push: review.push, enrollment: enrollment, serverID: review.serverID)
                phase = .ready
            case .notSent:
                phase = .failed("승인을 보내지 못해 푸시하지 않았어요. 서버 연결을 확인하고 다시 준비해 주세요.")
            case .rejected:
                phase = .failed("서버가 요청을 받지 않아 푸시하지 않았어요. 다시 준비해 주세요.")
            case .unknown:
                spent.insert(approval.approvalID)
                phase = .unknown
                // 응답을 잃었으면 상태로 한 번 확인한다. 그래도 모르면 서버의 확인을 기다린다.
                if (try? await refresh()) == true {
                    notice = "서버와 연결에 문제가 있어 푸시하지 않았어요. 새로 확인한 내용을 보고 다시 승인해 주세요."
                    await load()
                }
            }
        }
    }

    private static func reason(_ error: any Error) -> String {
        switch error as? HejoError {
        case .unauthorized: "다시 로그인해야 해요."
        case .forbidden: "이 작업을 푸시할 권한이 없어요."
        case .conflict: "작업이 바뀌었거나 다른 일을 처리하고 있어요. 잠시 뒤 다시 준비해 주세요."
        case .connectionFailed: "서버에 연결할 수 없어요. 연결을 확인하고 다시 준비해 주세요."
        case .http(status: 503, _), .hermesUnavailable: "개발 세션에 연결할 수 없어요. 잠시 뒤 다시 준비해 주세요."
        default: "푸시할 내용을 확인하지 못했어요. 다시 준비해 주세요."
        }
    }
}

/// 상단 Push와 푸시 승인 카드에서 시트로 띄우는 검토 화면. 최종 버튼만 실행을 요청한다.
struct StudioPushReviewView: View {
    // Command Line Tools SDK에서는 @State가 매크로라 State를 직접 보관한다(SettingsLocal과 같은 이유).
    private let storage: State<StudioPushReviewModel>
    private var model: StudioPushReviewModel { storage.wrappedValue }
    private let clipboard: any SettingsClipboard
    private let openDevices: () -> Void
    private let close: () -> Void
    /// 부른 화면이 지금 승인을 막는 이유. 내용은 그대로 두고 최종 버튼만 끈다.
    private let hold: @MainActor () -> String?
    @SettingsLocal private var openingDevices = false

    init(job: StudioDevJob, client: any PushReviewClient, clipboard: any SettingsClipboard = SystemSettingsClipboard(),
         openDevices: @escaping () -> Void, close: @escaping () -> Void,
         hold: @escaping @MainActor () -> String? = { nil }) {
        storage = State(initialValue: StudioPushReviewModel(job: job, client: client))
        self.clipboard = clipboard
        self.openDevices = openDevices
        self.close = close
        self.hold = hold
    }

    var body: some View {
        // 시간에 따라 바뀌는 것은 승인의 만료(24시간)뿐이다.
        TimelineView(.everyMinute) { _ in
            VStack(alignment: .leading, spacing: 10) {
                Text("푸시 검토").font(.headline)
                if let notice = model.notice {
                    Text(verbatim: notice).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let review = model.review {
                    // 이유가 많아도 아래 단추가 화면 밖으로 밀리지 않게 내용만 스크롤한다.
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(review.push.reasons.enumerated()), id: \.offset) { _, reason in blocked(reason) }
                            StudioEnrollmentNotice(enrollment: review.enrollment) {
                                openingDevices = true
                                close()
                            }
                            details(review.push)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 480)
                    // 준비하는 동안의 작은 창에 머물지 않고 내용만큼 커진다.
                    .fixedSize(horizontal: false, vertical: true)
                }
                status.fixedSize(horizontal: false, vertical: true)
                if let reason = hold() {
                    Text(verbatim: reason).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                actions
            }
            .padding()
            .frame(width: 560, alignment: .leading)
        }
        .task { if model.phase == .idle { await model.prepare() } }
        .onChange(of: model.phase) { _, phase in
            if phase == .pushed { close() }
        }
        // 시트가 떠 있는 동안에는 등록 화면이 열리지 않아 닫힌 뒤에 연다.
        .onDisappear { if openingDevices { openDevices() } }
    }

    @ViewBuilder private func details(_ push: StudioDevPush) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            // 승인이 있으면 서명할 제목을 보인다.
            row("작업", push.approval?.title ?? model.job.title)
            row("대상", model.targetLabel ?? "알 수 없는 대상")
            row("원격", push.remote)
            row("브랜치", push.branch)
            row("커밋", push.commit ?? "확인할 수 없음")
            row("기준", push.base ?? "빈 원격(최초 커밋)")
        }
        .textSelection(.enabled)
        Text("변경 파일 \(push.files.count)개").font(.subheadline)
        ScrollView {
            VStack(alignment: .leading) {
                ForEach(push.files, id: \.self) { Text(verbatim: $0).font(.caption.monospaced()) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 120)
        Text(verbatim: push.summary).foregroundStyle(.secondary).textSelection(.enabled)
        Text("푸시 전 검사").font(.subheadline)
        ForEach(push.checks, id: \.self) { check in
            Label(StudioPushReviewModel.checkLabel(check.name) + (check.passed ? "" : " · 통과하지 못했어요"),
                  systemImage: check.passed ? "checkmark.circle" : "xmark.octagon")
                .foregroundStyle(check.passed ? Color.primary : Color.red)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(verbatim: value).font(.body.monospaced())
        }
    }

    /// 막힌 이유 하나. 문장은 서버가 준 그대로다.
    private func blocked(_ reason: StudioDevPushReason) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: reason.title).foregroundStyle(.red)
            Text(verbatim: reason.action)
            if let say = reason.say {
                Text("Paseo 대화에 이 문장을 보내세요.").font(.caption).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: say).textSelection(.enabled)
                    Spacer()
                    Button("복사") { clipboard.copy(say) }
                        .studioControl("studio.push.copy", "보낼 문장 복사")
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .idle, .preparing: ProgressView("푸시할 내용을 새로 확인하고 있어요.")
        case .confirming: ProgressView("푸시를 한 번 요청했어요. 결과를 기다리고 있어요.")
        case .pushed: Text("푸시가 끝났어요.")
        case .unknown: Text(StudioPushReviewModel.checkingNote)
        case .failed(let reason): Text(reason).foregroundStyle(.red)
        case .ready: ForEach(model.blockers, id: \.self) { Text($0).foregroundStyle(.red) }
        }
    }

    private var actions: some View {
        let canApprove = model.phase != .unknown && model.phase != .pushed
        return HStack {
            if model.canPrepare, model.phase != .idle {
                Button("다시 준비") { Task { await model.prepare() } }
                    .studioControl("studio.push.prepare", "다시 준비")
            }
            Spacer()
            if canApprove {
                Text("푸시만 해요. 릴리스는 하지 않아요").font(.caption).foregroundStyle(.secondary)
            }
            Button("닫기", action: close)
                .keyboardShortcut(.cancelAction)
                .studioControl("studio.push.close", "닫기")
            if canApprove {
                Button("푸시 승인") { Task { await model.confirm() } }
                    .disabled(!model.canConfirm || hold() != nil)
                    .studioControl("studio.push.approve", "푸시 승인")
            }
        }
    }
}
