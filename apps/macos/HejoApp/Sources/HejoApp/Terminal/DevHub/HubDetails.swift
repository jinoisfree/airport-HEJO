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
    private var answering: Set<String> = []
    private var settled: Set<String> = []
    private(set) var notices: [String: String] = [:]
    private(set) var unsupported = false
    var drafts: [String: [String:String]] = [:]

    func page(_ item: HubItem) -> HubDetail? {
        stamps[item.id] == item && item.state != "disconnected" ? pages[item.id] : nil
    }

    func read(_ item: HubItem, client: PluginClient, force: Bool = false) async {
        let id = item.id
        guard !unsupported, item.state != "disconnected",
              force || stamps[id] != item || (loading[id] == nil && pages[id] == nil) else { return }
        let token = UUID()
        loading[id] = token
        stamps[id] = item
        pages[id] = nil
        defer { if loading[id] == token { loading[id] = nil } }
        do {
            let response = try await client.hubDetail(item)
            guard loading[id] == token else { return }
            pages[id] = response
        } catch HejoError.invalidRequest, HejoError.invalidValue {
            unsupported = true
        } catch HejoError.notFound {
            notices[id] = "상세 내용을 불러올 수 없어요. 이전 서버에서는 일반 지시만 보낼 수 있어요."
        } catch {
            if loading[id] == token && !Task.isCancelled && notices[id] == nil { notices[id] = "개발 대화 연결 끊김" }
        }
    }

    func busy(_ request: HubRequest) -> Bool {
        answering.contains(request.fingerprint) || settled.contains(request.fingerprint)
    }

    func answer(_ request: HubRequest, item: HubItem, client: PluginClient, action: String? = nil) {
        let key = request.fingerprint
        guard !busy(request), page(item)?.questions.contains(where: { $0.fingerprint == key }) == true else { return }
        let answers = action == nil ? drafts[key] : nil
        answering.insert(key)
        notices[item.id] = "전달 중"
        Task {
            let reply = try? await client.hubAnswer(item, request: request, action: action, answers: answers)
            answering.remove(key)
            let state = reply?.state ?? "unknown"
            if state != "disconnected" { settled.insert(key) }
            notices[item.id] = ["accepted":"답변을 전달했어요", "resolved":"이미 답한 요청이에요",
                                "changed":"내용이 바뀌었어요. 다시 확인하세요", "rejected":"답변이 거절됐어요",
                                "disconnected":"연결 끊김 · 보내지 않음"][state] ?? "전달 결과 모름 · 자동으로 다시 보내지 않아요"
            await read(item, client: client, force: true)
        }
    }
}

struct HubRequestView: View {
    let request: HubRequest
    let item: HubItem
    let details: HubDetails
    let client: PluginClient
    @Local private var expanded = false

    private var short: Bool { request.detail.count <= 600 }

    private func value(_ question: String) -> Binding<String> {
        Binding(get: { details.drafts[request.fingerprint]?[question] ?? "" },
                set: { details.drafts[request.fingerprint, default: [:]][question] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(request.kind == "question" ? "질문" : "허락 요청").foregroundStyle(.orange).bold()
            Text(request.title).font(.headline)
            if !request.blocked.isEmpty { Text(request.blocked).foregroundStyle(.orange) }
            if request.kind != "question" {
                Text(request.detail).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .lineLimit(short || expanded ? nil : 8).fixedSize(horizontal: false, vertical: true)
                if !short { Button(expanded ? "접기" : "전체 내용 펼치기") { expanded.toggle() } }
            } else if request.blocked.isEmpty {
                ForEach(request.questions.indices, id: \.self) { i in
                    let q = request.questions[i]
                    let answer = value(q.question)
                    Text(q.question).bold()
                    ForEach(q.options.indices, id: \.self) { n in
                        let option = q.options[n]
                        Button(option.label) {
                            if q.multi_select {
                                var values = answer.wrappedValue.components(separatedBy: ", ").filter { !$0.isEmpty }
                                if values.contains(option.label) { values.removeAll { $0 == option.label } }
                                else { values.append(option.label) }
                                answer.wrappedValue = values.joined(separator: ", ")
                            } else { answer.wrappedValue = option.label }
                        }
                        if let description = option.description { Text(description).font(.caption) }
                    }
                    TextField("직접 답하기", text: answer, axis: .vertical).textFieldStyle(.roundedBorder)
                }
                Button("답 보내기") { details.answer(request, item: item, client: client) }
                    .disabled(request.questions.contains { value($0.question).wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            }
            ForEach(request.actions) { action in
                Button(action.label) { details.answer(request, item: item, client: client, action: action.id) }
                    .disabled(action.behavior == "allow" && (request.masked || !request.blocked.isEmpty || !(short || expanded)))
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
        .task(id: active && visible ? item : nil) {
            if active && visible { await details.read(item, client: client) }
        }
    }
}
