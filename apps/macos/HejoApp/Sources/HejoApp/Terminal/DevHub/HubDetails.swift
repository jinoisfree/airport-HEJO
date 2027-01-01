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
    private var loading: [String: UUID] = [:]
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
        !unsupported && item.state != "disconnected" && failures[item.id] != nil && loading[item.id] == nil
    }

    func key(_ item: HubItem) -> ReadKey {
        ReadKey(item: item, attempt: retry[item.id] ?? 0)
    }

    // 기존 목록 갱신 주기를 이용한다. 읽기에 실패한 화면만 다시 시도한다.
    func listed(_ items: [HubItem]) {
        for item in items where failures[item.id] != nil && loading[item.id] == nil {
            retry[item.id, default: 0] += 1
        }
    }

    func current(_ item: HubItem) -> Bool {
        !unsupported && stamps[item.id] == item && failures[item.id] == nil &&
            pages[item.id]?.state == "connected" && loading[item.id] == nil
    }
    private let work: HubWork
    init(work: HubWork = HubWork()) { self.work = work }
    private(set) var unsupported = false
    func value(_ question: String, for key: HubAnswerKey) -> Binding<String> {
        Binding(get: { self.work.answers[key]?[question] ?? "" },
                set: { self.work.answers[key, default: [:]][question] = $0 })
    }

    func page(_ item: HubItem) -> HubDetail? {
        if let pinned, pinned.id == item.id { return pinned.page }
        return item.state != "disconnected" ? pages[item.id] : nil
    }

    func read(_ item: HubItem, client: PluginClient, force: Bool = false) async {
        let id = item.id
        guard !unsupported, item.state != "disconnected",
              force || stamps[id] != item || (loading[id] == nil && !current(item)) else { return }
        let token = UUID()
        loading[id] = token
        stamps[id] = item
        defer {
            if loading[id] == token {
                loading[id] = nil
                if Task.isCancelled { stamps[id] = nil }
            }
        }
        do {
            let response = try await client.hubDetail(item)
            guard !Task.isCancelled, loading[id] == token else { return }
            if response.state == "connected" {
                let active = Set(response.questions.map { HubAnswerKey(item, $0) })
                for key in work.answers.keys where key.itemID == id && !active.contains(key) {
                    work.answers[key] = nil
                }
                pages[id] = response
                failures[id] = nil
            } else {
                failures[id] = "개발 대화 연결 끊김"
            }
        } catch HejoError.invalidRequest, HejoError.invalidValue {
            guard !Task.isCancelled, loading[id] == token else { return }
            unsupported = true
        } catch HejoError.unauthorized, HejoError.forbidden, HejoError.notFound {
            guard !Task.isCancelled, loading[id] == token else { return }
            pages[id] = nil
            if pinned?.id == id { pinned = nil }
            failures[id] = "이 개발 대화를 볼 수 없어요."
        } catch {
            guard !Task.isCancelled, loading[id] == token else { return }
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
        work.answering = true
        pinned = (item.id, key, page)
        receipts[item.id] = "전달 중"
        Task {
            let reply = try? await client.hubAnswer(item, request: request, action: action, answers: answers)
            let state = reply?.state ?? "unknown"
            if state != "disconnected" { work.settled.insert(key) }
            if ["accepted", "changed", "resolved"].contains(state) { work.answers[answerKey] = nil }
            receipts[item.id] = ["accepted":"답변을 전달했어요", "resolved":"이미 답한 요청이에요",
                                "changed":"내용이 바뀌었어요. 다시 확인하세요", "rejected":"답변이 거절됐어요",
                                "disconnected":"연결 끊김 · 보내지 않음"][state] ?? "전달 결과 모름 · 자동으로 다시 보내지 않아요"
            try? await Task.sleep(for: .seconds(1))
            // 답변 도중 더 새 목록을 받았다면 이전 시각으로 되돌리지 않는다.
            await read(stamps[item.id] ?? item, client: client, force: true)
            placement = UUID()
            pinned = nil
            work.answering = false
        }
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
                    Text(HubPermission.visible(q.question)).bold()
                    ForEach(q.options.indices, id: \.self) { n in
                        let option = q.options[n]
                        Button(HubPermission.visible(option.label)) {
                            if q.multi_select {
                                var values = answer.wrappedValue.components(separatedBy: ", ").filter { !$0.isEmpty }
                                if values.contains(option.label) { values.removeAll { $0 == option.label } }
                                else { values.append(option.label) }
                                answer.wrappedValue = values.joined(separator: ", ")
                            } else { answer.wrappedValue = option.label }
                        }
                        if let description = option.description { Text(HubPermission.visible(description)).font(.caption) }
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
