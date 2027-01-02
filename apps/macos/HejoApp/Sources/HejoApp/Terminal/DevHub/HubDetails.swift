import SwiftUI
import HejoCore

extension HubItem {
    var localTime: String {
        let date = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(updated_at))
            ?? (try? Date.ISO8601FormatStyle().parse(updated_at))
        guard let date else { return "시각 미확인" }
        return date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .numeric, time: .shortened)
    }
}

@MainActor @Observable final class HubDetails {
    private var pages: [String: HubDetail] = [:]
    private var stamps: [String: HubItem] = [:]
    private struct ListedItem {
        let item: HubItem
        let access: UUID
    }
    private struct Read {
        let item: HubItem
        let access: UUID?
        let task: Task<Void, Never>
    }
    private var listedItems: [String: ListedItem]?
    private var listGeneration: UUID
    private var denied: [String: HubItem] = [:]
    private var detailMissing: [String: HubItem] = [:]
    private var sawDetailResponse = false
    private var reading: Read?
    @ObservationIgnored var onAccessDenied: (() -> Void)?
    // 결과를 보여 주는 동안 목록 갱신이 원래 카드를 밀어내지 않게 한다.
    private var pinned: (id: String, fingerprint: String, page: HubDetail)?
    private(set) var placement: UUID?
    private var answerLocked: Bool { pinned != nil || placement != nil }
    var pressing: () -> Bool = {
        NSEvent.pressedMouseButtons != 0 || [36, 49, 76].contains {
            CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0))
        }
    }

    func result(_ request: HubRequest) -> String? {
        guard let pinned, pinned.fingerprint == request.fingerprint else { return nil }
        return receipts[pinned.id]
    }

    // 모니터의 미리 읽기는 제외한다. 전환 중 잠시 비는 자리도 직전 요청과 비교한다.
    private var lastShown: [HubAnswerKey] = []

    func showing(_ keys: [HubAnswerKey]) {
        guard !keys.isEmpty, keys != lastShown else { return }
        if !lastShown.isEmpty { placement = UUID() }
        lastShown = keys
    }

    // 새 카드가 화면에 배치된 뒤부터 잰다. 판을 벗어나면 SwiftUI가 대기를 취소한다.
    func placed() async {
        guard let token = placement else { return }
        do {
            try await Task.sleep(for: .seconds(1))
            while pressing() { try await Task.sleep(for: .milliseconds(50)) }
            if !Task.isCancelled && placement == token { placement = nil }
        } catch { return }
    }

    private var failures: [String: String] = [:]
    private var retry: [String: Int] = [:]
    private var receipts: [String: String] = [:]
    var notices: [String: String] { receipts.merging(failures) { $0 + " · " + $1 } }

    struct ReadKey: Equatable {
        let item: HubItem
        let attempt: Int
    }

    func canRetry(_ item: HubItem) -> Bool {
        !unsupported && detailMissing[item.id] != item && canAddress(item) && failures[item.id] != nil && reading?.item.id != item.id
    }

    func key(_ item: HubItem) -> ReadKey {
        ReadKey(item: item, attempt: retry[item.id] ?? 0)
    }

    /// 일시 단절은 목록 제거가 아니다. 접근 번호와 보낸 결과는 두고, 상세만 버려 복구 뒤 다시 읽는다.
    func dropPages() {
        pages.removeAll()
    }

    // 기존 목록 갱신 주기를 이용한다. 읽기에 실패한 화면만 다시 시도한다.
    // 일부만 읽은 목록에서 빠진 대상은 제거로 확인된 것이 아니다.
    func listed(_ items: [HubItem], complete: Bool = true) {
        let previous = listGeneration == work.accessGeneration ? listedItems ?? [:] : [:]
        if listGeneration != work.accessGeneration {
            listGeneration = work.accessGeneration
            pages.removeAll()
            stamps.removeAll()
            failures.removeAll()
            receipts.removeAll()
            retry.removeAll()
            denied.removeAll()
            detailMissing.removeAll()
            pinned = nil
            placement = nil
            lastShown = []
        }
        var listed = complete ? [:] : previous
        for item in items {
            listed[item.id] = ListedItem(item: item, access: previous[item.id]?.access ?? UUID())
            if canRetry(item) { retry[item.id, default: 0] += 1 }
        }
        listedItems = listed
        let known = Set(previous.keys).union(pages.keys).union(failures.keys)
        for id in known where listed[id] == nil {
            pages[id] = nil
            stamps[id] = nil
            failures[id] = nil
            retry[id] = nil
            receipts[id] = nil
            denied[id] = nil
            detailMissing[id] = nil
            if pinned?.id == id { pinned = nil; placement = nil }
        }
    }

    func canAddress(_ item: HubItem) -> Bool {
        listGeneration == work.accessGeneration && item.state != "disconnected" && denied[item.id] != item &&
            (listedItems == nil || listedItems?[item.id]?.item == item)
    }

    func access(for id: String) -> UUID? {
        guard listGeneration == work.accessGeneration else { return nil }
        return listedItems?[id]?.access
    }

    /// 지금 목록의 같은 대상을 막는다. 단절 중에 온 거절도 반영한다.
    func deny(_ item: HubItem) {
        guard listGeneration == work.accessGeneration else { return }
        let id = item.id
        let item = listedItems?[id]?.item ?? item
        pages[id] = nil
        denied[id] = item
        if listedItems?[id] != nil { listedItems?[id] = ListedItem(item: item, access: UUID()) }
        receipts[id] = nil
        work.history[id] = nil
        if pinned?.id == id { pinned = nil }
        failures[id] = "이 개발 대화를 볼 수 없어요."
    }

    private func denyAccess(_ item: HubItem) {
        if let onAccessDenied { onAccessDenied() }
        else { deny(item) }
    }

    func current(_ item: HubItem) -> Bool {
        !unsupported && canAddress(item) && stamps[item.id] == item && failures[item.id] == nil &&
            pages[item.id]?.state == "connected" && reading?.item.id != item.id
    }
    private let work: HubWork
    init(work: HubWork = HubWork()) {
        self.work = work
        listGeneration = work.accessGeneration
    }
    private(set) var unsupported = false
    func value(_ question: String, for key: HubAnswerKey) -> Binding<String> {
        Binding(get: { self.work.answers[key]?[question] ?? "" },
                set: { self.work.answers[key, default: [:]][question] = $0 })
    }

    func page(_ item: HubItem) -> HubDetail? {
        guard !unsupported, detailMissing[item.id] != item, canAddress(item) else { return nil }
        if let pinned, pinned.id == item.id { return pinned.page }
        return pages[item.id]
    }

    func read(_ item: HubItem, client: PluginClient, force: Bool = false) async {
        guard !Task.isCancelled, !unsupported, detailMissing[item.id] != item, canAddress(item), force || !current(item) else { return }
        let access = listedItems?[item.id]?.access
        while !Task.isCancelled, let inFlight = reading {
            // 모니터와 상세가 함께 읽어도 같은 응답을 쓴다. 다른 대상도 전 요청이 끝난 뒤 읽는다.
            await inFlight.task.value
            if inFlight.item == item && inFlight.access == access { return }
        }
        guard !Task.isCancelled, !unsupported, detailMissing[item.id] != item, canAddress(item), listedItems?[item.id]?.access == access,
              force || !current(item) else { return }
        let task = Task { await fetch(item, access: access, client: client) }
        reading = Read(item: item, access: access, task: task)
        await task.value
    }

    private func fetch(_ item: HubItem, access: UUID?, client: PluginClient) async {
        let id = item.id
        defer { reading = nil }
        func acceptsRead() -> Bool { canAddress(item) && listedItems?[id]?.access == access }
        guard acceptsRead() else { return }
        do {
            let response = try await client.hubDetail(item)
            guard acceptsRead() else { return }
            sawDetailResponse = true
            if response.state == "connected" {
                let active = Set(response.questions.map { HubAnswerKey(item, $0) })
                for key in work.answers.keys where key.itemID == id && !active.contains(key) {
                    work.answers[key] = nil
                }
                pages[id] = response
                stamps[id] = item
                failures[id] = nil
            } else {
                failures[id] = "개발 대화 연결 끊김"
            }
        } catch HejoError.invalidRequest, HejoError.invalidValue, HejoError.http(400, _), HejoError.http(422, _) {
            guard acceptsRead() else { return }
            unsupported = true
        } catch HejoError.unauthorized, HejoError.forbidden {
            guard acceptsRead() else { return }
            denyAccess(item)
        } catch HejoError.notFound, HejoError.http(404, _), HejoError.pluginNotEnabled {
            guard acceptsRead() else { return }
            if sawDetailResponse {
                deny(item)
            } else {
                // 이전 서버는 상세 명령을 모르더라도 목록과 일반 지시를 받는다.
                detailMissing[id] = item
                failures[id] = "이 개발의 상세 내용을 확인할 수 없어요."
            }
        } catch {
            guard acceptsRead() else { return }
            failures[id] = "개발 대화 연결 끊김"
        }
    }

    func busy(_ request: HubRequest) -> Bool {
        answerLocked || work.answering || work.settled.contains(request.fingerprint)
    }

    func answer(_ request: HubRequest, item: HubItem, client: PluginClient, action: String? = nil) {
        let key = request.fingerprint
        guard !busy(request), current(item), let page = page(item), page.questions.contains(where: { $0.id == request.id && $0.fingerprint == key }) else { return }
        let answerKey = HubAnswerKey(item, request)
        let answers = action == nil ? work.answers[answerKey] : nil
        let access = listedItems?[item.id]?.access
        let generation = work.accessGeneration
        work.answering = true
        pinned = (item.id, key, page)
        receipts[item.id] = "전달 중"
        Task {
            defer { work.answering = false }
            guard generation == work.accessGeneration, listedItems?[item.id]?.access == access else { return }
            guard canAddress(item) else {
                receipts[item.id] = nil
                pinned = nil
                return
            }
            let reply: HubReceipt?
            do {
                reply = try await client.hubAnswer(item, request: request, action: action, answers: answers)
            } catch HejoError.unauthorized, HejoError.forbidden {
                if generation == work.accessGeneration, listedItems?[item.id]?.access == access { denyAccess(item) }
                return
            } catch HejoError.notFound, HejoError.http(404, _) {
                if generation == work.accessGeneration, listedItems?[item.id]?.access == access { deny(item) }
                return
            } catch { reply = nil }
            guard generation == work.accessGeneration, listedItems?[item.id]?.access == access else { return }
            let state = reply?.state ?? "unknown"
            if state != "disconnected" { work.settled.insert(key) }
            if ["accepted", "changed", "resolved"].contains(state) { work.answers[answerKey] = nil }
            receipts[item.id] = ["accepted":"답변을 전달했어요", "resolved":"이미 답한 요청이에요",
                                "changed":"내용이 바뀌었어요. 다시 확인하세요", "rejected":"답변이 거절됐어요",
                                "disconnected":"연결 끊김 · 보내지 않음"][state] ?? "전달 결과 모름 · 자동으로 다시 보내지 않아요"
            try? await Task.sleep(for: .seconds(1))
            // 답변 도중 더 새 목록을 받았다면 이전 시각으로 되돌리지 않는다.
            guard generation == work.accessGeneration, listedItems?[item.id]?.access == access else { return }
            await read(listedItems?[item.id]?.item ?? item, client: client, force: true)
            guard generation == work.accessGeneration, listedItems?[item.id]?.access == access else { return }
            placement = UUID()
            pinned = nil
        }
    }
}

extension HubRequest.Question {
    /// 현재 답을 그대로 읽는다. 직접 입력이나 중복·구분자 충돌로 행을 특정할 수 없으면 표시하지 않는다.
    func selectedLabels(for answer: String) -> Set<String> {
        guard !answer.isEmpty else { return [] }
        let separator = ", "
        let parts = multi_select ? answer.components(separatedBy: separator) : [answer]
        let selected = Set(parts)
        guard !selected.contains(""), selected.count == parts.count else { return [] }
        let bounded = separator + answer + separator
        var remaining = selected
        for option in options {
            let label = option.label
            if multi_select && label.contains(separator) && bounded.contains(separator + label + separator) {
                return []
            }
            if selected.contains(label), remaining.remove(label) == nil { return [] }
        }
        return remaining.isEmpty ? selected : []
    }
}

struct HubRequestView: View {
    let request: HubRequest
    let item: HubItem
    let details: HubDetails
    let client: PluginClient
    @Local private var expanded = false


    private func value(_ question: String) -> Binding<String> {
        details.value(question, for: HubAnswerKey(item, request))
    }

    var body: some View {
        let content = HubPermission(request).body
        let short = content.count <= 600 && content.filter { $0 == "\n" }.count < 16
        VStack(alignment: .leading, spacing: 10) {
            Text(details.result(request) ?? (request.kind == "question" ? "질문" : "허락 요청")).foregroundStyle(.orange).bold()
            let title = HubPermission.visible(request.title)
            if request.kind == "question" || !content.hasPrefix(title + "\n") {
                Text(title).font(.headline)
            }
            if request.masked { Text("비밀 값 일부를 가렸어요.").foregroundStyle(.orange) }
            if !request.blocked.isEmpty { Text(request.blocked).foregroundStyle(.orange) }
            if request.kind != "question" {
                Text(content).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(short || expanded ? nil : 8).fixedSize(horizontal: false, vertical: true)
                if !short { Button(expanded ? "접기" : "전체 내용 펼치기") { expanded.toggle() } }
            } else if request.blocked.isEmpty {
                ForEach(request.questions.indices, id: \.self) { i in
                    let q = request.questions[i]
                    let answer = value(q.question)
                    let selected = q.selectedLabels(for: answer.wrappedValue)
                    Text(HubPermission.visible(q.question)).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(q.options.indices, id: \.self) { n in
                        let option = q.options[n]
                        let marked = selected.contains(option.label)
                        Button {
                            if q.multi_select {
                                var values = answer.wrappedValue.components(separatedBy: ", ").filter { !$0.isEmpty }
                                if values.contains(option.label) { values.removeAll { $0 == option.label } }
                                else { values.append(option.label) }
                                answer.wrappedValue = values.joined(separator: ", ")
                            } else { answer.wrappedValue = option.label }
                        } label: {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "checkmark")
                                    .opacity(marked ? 1 : 0)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: HubPermission.visible(option.label)).font(.body)
                                    if let description = option.description, !description.isEmpty {
                                        Text(verbatim: HubPermission.visible(description))
                                            .font(.body).foregroundStyle(.secondary)
                                    }
                                }
                                .lineLimit(nil).multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.body)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .studioChoice(selected: marked)
                    }
                    TextField("직접 답하기", text: answer, axis: .vertical).textFieldStyle(.roundedBorder)
                }
                Button("답 보내기") { details.answer(request, item: item, client: client) }
                    .disabled(!details.current(item) || request.questions.contains { value($0.question).wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            }
            ForEach(request.actions) { action in
                Button(HubPermission.visible(action.label)) { details.answer(request, item: item, client: client, action: action.id) }
                    .disabled(!details.current(item) || (action.behavior == "allow" && (request.masked || request.detail.isEmpty || !request.blocked.isEmpty || !(short || expanded))))
            }
        }
        .disabled(details.busy(request))
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary).allowsHitTesting(false)
        }
    }
}

struct HubDetailReader: ViewModifier {
    let item: HubItem
    let active: Bool
    let details: HubDetails
    let client: PluginClient
    @Local private var visible = false
    func body(content: Content) -> some View {
        content.onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else { return false }
            return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
        } action: { visible = $0 }
        .task(id: active && visible ? details.key(item) : nil) {
            if active && visible { await details.read(item, client: client) }
        }
    }
}
