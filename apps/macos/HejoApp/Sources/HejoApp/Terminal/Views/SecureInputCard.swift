// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 주제를 다시 열어도 만료 전에는 이미 제출하거나 취소한 카드가 살아나지 않게 한다.
@MainActor
final class ClosedSecureInputs {
    static let shared = ClosedSecureInputs()
    private var expirations: [String: Date] = [:]

    func close(_ item: SecureInputRequest) {
        expirations[item.id] = item.expiresAt
    }

    func contains(_ item: SecureInputRequest) -> Bool { expirations[item.id] != nil }

    func prune(now: Date) {
        expirations = expirations.filter { $0.value > now }
    }
}

/// 헤드 주제의 보안 입력 요청 상태. 입력값은 메모리에만 두고 보내기 직전에 지운다.
/// 안내 문구에는 입력값을 담지 않는다.
@MainActor @Observable
final class SecureInputBoard {
    /// 카드로 보일 대기 중인 요청(만료된 것은 뺀다).
    private(set) var items: [SecureInputRequest] = []
    /// 마지막 결과 안내. 카드가 사라진 뒤에도 남고, 새 요청이 오거나 주제를 떠나면 지운다.
    private(set) var notice: String?
    /// 취소 요청 중인 카드 id. 제출한 카드는 즉시 사라진다.
    private(set) var busy: Set<String> = []
    /// 카드마다 입력 중인 값(SecureField). 보낼 때·카드가 사라질 때·주제를 떠날 때 지운다.
    private(set) var values: [String: String] = [:]
    private let closed: ClosedSecureInputs
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var noticeGeneration = 0

    init(closed: ClosedSecureInputs = ClosedSecureInputs()) {
        self.closed = closed
    }

    nonisolated static let pollInterval: Duration = .milliseconds(1500)
    static let privacyNote = "HEJO는 입력값을 AI에 전달하거나 대화에 저장하지 않습니다. 사이트 화면에는 값이 보일 수 있습니다."
    static let staleNotice = "입력 대상이 바뀌어 보내지 않았습니다."
    static let keypadNotFoundNotice = "숫자 버튼을 확인할 수 없어 누르지 않았습니다."
    static let rejectedNotice = "입력칸의 제한 때문에 보내지 않았습니다."
    static let unconfirmedNotice = "입력됐는지 확인할 수 없습니다. 다시 보내지 마세요."
    static let cancelFailedNotice = "요청이 취소됐는지 확인할 수 없습니다."
    nonisolated static let expiredText = "만료됨"

    /// 주제를 떠나거나 화면이 사라질 때 표시 상태와 입력값을 지운다.
    func reset() {
        refreshGeneration += 1
        noticeGeneration += 1
        items = []
        values = [:]
        busy = []
        notice = nil
    }

    func value(for id: String) -> String { values[id] ?? "" }

    /// 값의 일부만 보내지 않도록 원문 그대로 검사한다. 사라진 칸의 늦은 변경은 무시한다.
    func setValue(_ text: String, for item: SecureInputRequest) {
        guard items.contains(item), !busy.contains(item.id), !closed.contains(item) else { return }
        values[item.id] = text.isEmpty ? nil : text
    }

    /// 목록을 새로 읽는다. 통신 실패면 보이던 카드를 두되 만료된 것은 뺀다.
    func refresh(now: Date = .now, _ fetch: () async throws -> [SecureInputRequest]) async {
        guard !Task.isCancelled else { return }
        refreshGeneration += 1
        let started = refreshGeneration
        let result = try? await fetch()
        guard started == refreshGeneration, !Task.isCancelled else { return }
        closed.prune(now: now)
        let known = Set(items.map(\.id))
        let next = (result ?? items).filter { !Self.isExpired($0, now: now) && !closed.contains($0) }
        // 새 요청이 오면 지난 결과 안내는 지운다.
        if next.contains(where: { !known.contains($0.id) }) {
            noticeGeneration += 1
            notice = nil
        }
        apply(next)
    }

    /// 카드의 값을 보낸다. 입력값은 보내기 전에 지운다(성공·실패 모두 남지 않는다).
    func submit(_ item: SecureInputRequest, now: Date = .now,
                _ send: (_ id: String, _ mode: SecureInputMode, _ value: String) async throws -> Void) async {
        guard !busy.contains(item.id), items.contains(item) else { return }
        guard !Self.isExpired(item, now: now), !closed.contains(item) else {
            remove(item.id)
            return
        }
        guard let value = values[item.id], SecureInputRequest.isValidValue(value, mode: item.mode) else { return }
        closed.close(item)
        remove(item.id)
        noticeGeneration += 1
        let started = noticeGeneration
        notice = nil
        do {
            try await send(item.id, item.mode, value)
            guard started == noticeGeneration else { return }
            notice = item.mode == .keypad
                ? "숫자 버튼 누름을 확인했습니다. 사이트 처리 결과는 별도로 확인합니다."
                : "입력을 확인했습니다. 사이트 처리 결과는 별도로 확인합니다."
        } catch {
            guard started == noticeGeneration else { return }
            switch (error as? HejoError)?.secureInputFailure {
            case .stale: notice = Self.staleNotice
            case .rejected: notice = Self.rejectedNotice
            case .keypadNotFound: notice = Self.keypadNotFoundNotice
            case .unconfirmed, .notFound, nil: notice = Self.unconfirmedNotice
            }
        }
    }

    /// 카드를 취소한다. 없는 요청(404)이면 카드만 지운다.
    func cancel(_ item: SecureInputRequest, _ send: (_ id: String) async throws -> Void) async {
        guard items.contains(item), !busy.contains(item.id), !closed.contains(item) else { return }
        values[item.id] = nil
        noticeGeneration += 1
        let started = noticeGeneration
        busy.insert(item.id)
        notice = nil
        defer { busy.remove(item.id) }
        do {
            try await send(item.id)
        } catch {
            if (error as? HejoError)?.secureInputFailure != .notFound {
                if started == noticeGeneration { notice = Self.cancelFailedNotice }
                return
            }
        }
        closed.close(item)
        remove(item.id)
    }

    private func remove(_ id: String) {
        apply(items.filter { $0.id != id })
    }

    /// 보이는 목록을 바꾸고 사라진 카드의 입력값을 지운다.
    private func apply(_ next: [SecureInputRequest]) {
        items = next
        let ids = Set(next.map(\.id))
        values = values.filter { ids.contains($0.key) }
    }

    nonisolated static func isExpired(_ item: SecureInputRequest, now: Date) -> Bool {
        now >= item.expiresAt
    }

    /// 남은 시간 문구("남은 시간 4:59"). 지났으면 "만료됨".
    nonisolated static func remainingText(expires: Int, now: Date) -> String {
        let seconds = Int((TimeInterval(expires) - now.timeIntervalSince1970).rounded(.up))
        guard seconds > 0 else { return expiredText }
        return "남은 시간 \(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}

/// 헤드 주제에서 입력창 위에 놓이는 보안 입력 카드 목록. 이 뷰가 보이는 동안만 목록을 읽는다
/// (주제를 떠나거나 창이 닫히면 뷰가 사라지며 폴링이 멈추고 상태를 지운다).
struct SecureInputCards: View {
    let client: PluginClient
    let topicID: String
    @Environment(\.palette) private var palette
    @Local private var board = SecureInputBoard(closed: .shared)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.frame(height: 0)
            ForEach(board.items) { item in
                SecureInputCard(board: board, item: item, submit: { submit(item) }, cancel: { cancel(item) })
            }
            if let notice = board.notice {
                Text(notice)
                    .font(.system(size: 12)).foregroundStyle(palette.cardSubtle)
                    .accessibilityIdentifier("chat.secureInput.notice")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, board.items.isEmpty && board.notice == nil ? 0 : 20)
        .padding(.bottom, board.items.isEmpty && board.notice == nil ? 0 : 6)
        .task(id: topicID) {
            board.reset()
            while !Task.isCancelled {
                await board.refresh { try await client.secureInputs(topicID: topicID) }
                do { try await Task.sleep(for: SecureInputBoard.pollInterval) }
                catch { return }
            }
        }
        .onDisappear { board.reset() }
    }

    private func submit(_ item: SecureInputRequest) {
        Task {
            await board.submit(item) { id, mode, value in
                try await client.submitSecureInput(id: id, mode: mode, value: value)
            }
        }
    }

    private func cancel(_ item: SecureInputRequest) {
        Task {
            await board.cancel(item) { id in try await client.cancelSecureInput(id: id) }
        }
    }
}

/// 보안 입력 카드 한 장: 자물쇠, 설명, 사이트 출처, 남은 시간, 숨김 입력 칸, 입력·취소.
struct SecureInputCard: View {
    let board: SecureInputBoard
    let item: SecureInputRequest
    let submit: () -> Void
    let cancel: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let expired = SecureInputBoard.isExpired(item, now: context.date)
            let busy = board.busy.contains(item.id)
            let value = board.value(for: item.id)
            let valid = SecureInputRequest.isValidValue(value, mode: item.mode)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").foregroundStyle(palette.accent)
                    Text("보안 입력 · \(item.label)")
                        .font(.system(size: 13, weight: .bold)).lineLimit(2)
                    Spacer(minLength: 8)
                    Text(SecureInputBoard.remainingText(expires: item.expires, now: context.date))
                        .font(.mono(11)).foregroundStyle(palette.cardSubtle)
                        .accessibilityIdentifier("chat.secureInput.remaining")
                }
                if !item.origin.isEmpty {
                    Text(verbatim: item.origin)
                        .font(.mono(11)).foregroundStyle(palette.cardSubtle)
                        .lineLimit(1).truncationMode(.middle)
                        .accessibilityIdentifier("chat.secureInput.origin")
                }
                HStack(spacing: 8) {
                    SecureField(item.mode == .keypad ? "숫자 입력" : "값 입력", text: binding)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(nil)
                        .autocorrectionDisabled(true)
                        .privacySensitive()
                        .onSubmit(submit)
                        .accessibilityIdentifier("chat.secureInput.field")
                    Button("입력", action: submit)
                        .disabled(busy || !valid)
                        .accessibilityIdentifier("chat.secureInput.submit")
                    Button("취소", action: cancel)
                        .disabled(busy)
                        .accessibilityIdentifier("chat.secureInput.cancel")
                }
                .disabled(expired || busy)
                if !value.isEmpty && !valid {
                    Text(item.mode == .keypad ? "숫자 0~9만 1~12자리 입력하세요." : "제어 문자 없이 1~64자로 입력하세요.")
                        .font(.caption).foregroundStyle(palette.cardSubtle)
                }
                Text(SecureInputBoard.privacyNote)
                    .font(.caption).foregroundStyle(palette.cardSubtle)
            }
            .font(.system(size: 12)).foregroundStyle(palette.cardInk)
            .padding(12)
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.accent, lineWidth: 1.5))
            .bubbleWidth(.card)
            .accessibilityIdentifier("chat.secureInput.card")
        }
    }

    private var binding: Binding<String> {
        Binding(get: { board.value(for: item.id) }, set: { board.setValue($0, for: item) })
    }
}
