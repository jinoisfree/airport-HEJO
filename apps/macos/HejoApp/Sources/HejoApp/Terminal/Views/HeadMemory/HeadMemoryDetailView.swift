// 관제 기록부의 오른쪽(고른 기억의 상세). 시안 head-agent-ui-v4 ③ `.mdet`: 종류·금융 표시·사용자 확인 표시·줄·본문·키워드·
// 출처·유효 기간·대체·연결·사용·이력, [고치기][지우기].
import HejoCore
import SwiftUI

struct HeadMemoryDetailColumn: View {
    @Environment(\.palette) private var palette
    let model: HeadMemoryModel
    let projectName: (String?) -> String?
    /// 출처 주제로 가기(주제 id).
    let openTopic: (String) -> Void
    /// 지우기 확인을 띄운다.
    let requestDelete: (Memory) -> Void

    var body: some View {
        Group {
            if let detail = model.detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        topLine(detail.memory)
                        if model.draft != nil {
                            editor
                        } else {
                            reading(detail.memory)
                        }
                        facts(detail)
                        history(detail)
                        actions(detail.memory)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if model.detailLoading {
                VStack { Spacer(); ProgressView().controlSize(.small); Spacer() }.frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass").font(.system(size: 24)).foregroundStyle(palette.dim)
                    Text("왼쪽 목록에서 기억을 고르면 출처·연결·이력이 보여요.")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.dim)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .padding(18)
                .frame(maxWidth: .infinity)
            }
        }
        .font(.system(size: 12.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("headMemory.detail")
    }

    // MARK: 머리

    private func topLine(_ memory: Memory) -> some View {
        HStack(spacing: 8) {
            HeadMemoryKindTag(kind: memory.kind)
            if memory.sensitive { HeadMemoryLockBadge(text: "금융 · 금융 총괄 브리핑에만") }
            if memory.userConfirmed {
                HeadMemoryConfirmedBadge().accessibilityIdentifier("headMemory.confirmed")
            }
            Spacer(minLength: 4)
            Text("\(HeadMemoryText.status(memory.status)) · v\(memory.version) · 세대 \(memory.gen)")
                .font(.system(size: 11))
                .foregroundStyle(palette.dim)
                .lineLimit(1)
        }
    }

    // MARK: 읽기

    @ViewBuilder private func reading(_ memory: Memory) -> some View {
        Text(memory.line)
            .font(.system(size: 16, weight: .semibold))
            .strikethrough(memory.status == "superseded")
            .lineSpacing(3)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("headMemory.detail.line")
        if !memory.body.isEmpty {
            Text(memory.body)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(palette.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.line2, lineWidth: 1))
                .accessibilityIdentifier("headMemory.detail.body")
        }
        if !memory.keywords.isEmpty {
            HeadMemoryKeywordFlow(spacing: 4) {
                ForEach(memory.keywords, id: \.self) { keyword in
                    Text(keyword)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.dim)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1)
                        .overlay(Capsule().strokeBorder(palette.line2, lineWidth: 1))
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("headMemory.detail.keywords")
        }
    }

    // MARK: 고치기

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldTitle("목차 줄")
            TextField("목차 한 줄", text: draftBinding(\.line))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("headMemory.edit.line")
            fieldTitle("본문")
            TextField("본문(비워도 돼요)", text: draftBinding(\.body), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(4...12)
                .accessibilityIdentifier("headMemory.edit.body")
            fieldTitle("키워드(쉼표로 나눠요)")
            TextField("정산, 결제일", text: draftBinding(\.keywords))
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("headMemory.edit.keywords")
            if model.canEditRemind { remindEditor }
        }
    }

    /// 다시 볼 날(V7.8): 날짜·시:분을 고르거나 비운다. 날짜를 붙일 수 없는 종류(요약·모순)에서는 보이지 않는다.
    @ViewBuilder private var remindEditor: some View {
        fieldTitle("다시 볼 날")
        if let date = model.draft?.remindAt {
            HStack(spacing: 8) {
                DatePicker(
                    "다시 볼 날",
                    selection: Binding(
                        get: { date },
                        set: { value in
                            guard model.draft != nil else { return }
                            model.draft?.remindAt = value
                        }),
                    displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.stepperField)
                    .accessibilityLabel("다시 볼 날")
                    .accessibilityIdentifier("headMemory.edit.remindAt")
                Button { model.clearRemind() } label: { HeadMemoryButtonLabel(title: "비우기") }
                    .buttonStyle(.hejo)
                    .accessibilityLabel("다시 볼 날 비우기")
                    .accessibilityIdentifier("headMemory.edit.remindClear")
                Spacer(minLength: 0)
            }
        } else {
            HStack(spacing: 8) {
                Button { model.beginRemind() } label: { HeadMemoryButtonLabel(title: "다시 볼 날 정하기") }
                    .buttonStyle(.hejo)
                    .accessibilityIdentifier("headMemory.edit.remindSet")
                if model.detail?.memory.remindAt != nil {
                    Text("저장하면 다시 볼 날이 지워져요")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.dim)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func fieldTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(palette.dim)
    }

    private func draftBinding(_ path: WritableKeyPath<HeadMemoryDraft, String>) -> Binding<String> {
        Binding(
            get: { model.draft?[keyPath: path] ?? "" },
            set: { value in
                guard var draft = model.draft else { return }
                draft[keyPath: path] = value
                model.draft = draft
            })
    }

    // MARK: 출처·유효·대체·연결·사용

    private func facts(_ detail: MemoryDetail) -> some View {
        let memory = detail.memory
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
            if !detail.sources.isEmpty {
                GridRow {
                    term("출처")
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(detail.sources.enumerated()), id: \.offset) { index, source in
                            sourceRow(source, index: index)
                        }
                    }
                }
            }
            if let validity = HeadMemoryText.validity(from: memory.validFrom, to: memory.validTo) {
                GridRow { term("유효"); Text(validity) }
            }
            if memory.remindAt != nil {
                GridRow {
                    term("다시 볼 날")
                    Text(HeadMemoryText.time(memory.remindAt))
                        .accessibilityIdentifier("headMemory.detail.remindAt")
                }
            }
            if let replacement = memory.supersededBy {
                GridRow {
                    term("대체됨")
                    Button { Task { await model.select(replacement) } } label: {
                        Text("새 기억 보기 →").underline()
                    }
                    .buttonStyle(.hejo)
                    .accessibilityIdentifier("headMemory.detail.supersededBy")
                }
            }
            if !detail.links.isEmpty {
                GridRow {
                    term("연결")
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(detail.links.enumerated()), id: \.offset) { index, link in
                            linkRow(link, memoryID: memory.id, index: index)
                        }
                    }
                }
            }
            GridRow {
                term("사용")
                Text(memory.lastUsedAt == nil
                     ? "\(memory.useCount)회"
                     : "\(memory.useCount)회 · 마지막 \(HeadMemoryText.time(memory.lastUsedAt))")
            }
            GridRow { term("만듦"); Text(HeadMemoryText.time(memory.createdAt)) }
        }
    }

    private func term(_ text: String) -> some View {
        // `다시 볼 날`처럼 긴 이름도 한 줄에 두도록 최소 폭만 정한다(열은 가장 긴 이름에 맞춰진다).
        Text(text).foregroundStyle(palette.dim).lineLimit(1).fixedSize().frame(minWidth: 52, alignment: .leading)
    }

    private func sourceRow(_ source: MemorySource, index: Int) -> some View {
        let topic = model.topics[source.topicID]
        let place = [projectName(topic?.projectID), topic.map { "\($0.flightCode) \($0.title)" }]
            .compactMap { $0 }.joined(separator: " › ")
        let range = source.seqFrom == source.seqTo ? "#\(source.seqFrom)" : "#\(source.seqFrom)–#\(source.seqTo)"
        let people = source.profiles.isEmpty ? "" : " · " + source.profiles.joined(separator: ", ")
        return Button { openTopic(source.topicID) } label: {
            Text("\(place.isEmpty ? "주제" : place) 메시지 \(range)\(people)")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .underline()
        }
        .buttonStyle(.hejo)
        .help("이 주제로 가기")
        .accessibilityIdentifier("headMemory.source.\(index)")
    }

    private func linkRow(_ link: MemoryLink, memoryID: String, index: Int) -> some View {
        let outgoing = link.fromID == memoryID
        let other = outgoing ? link.toID : link.fromID
        let note = link.note.isEmpty ? "" : " (\(link.note))"
        return Button { Task { await model.select(other) } } label: {
            Text("\(outgoing ? "→" : "←") \(HeadMemoryText.relation(link.relation))\(note)")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.hejo)
        .help("이어진 기억 보기")
        .accessibilityIdentifier("headMemory.link.\(index)")
    }

    // MARK: 이력

    @ViewBuilder private func history(_ detail: MemoryDetail) -> some View {
        if !detail.history.isEmpty {
            Text("이력").font(.mono(10, .medium)).tracking(1.4).foregroundStyle(palette.dim)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(detail.history.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle()
                            .fill(entry.reason == "user_edit" ? palette.accent : palette.background)
                            .overlay(Circle().strokeBorder(
                                entry.reason == "user_edit" ? palette.accent : palette.line, lineWidth: 1.5))
                            .frame(width: 8, height: 8)
                        Text("v\(entry.version) \(HeadMemoryText.reason(entry.reason))")
                        Text(HeadMemoryText.time(entry.createdAt)
                             + (entry.runID == nil ? "" : (model.runs.contains { $0.runID == entry.runID } ? " · 이번 실행" : "")))
                            .font(.system(size: 11))
                            .foregroundStyle(palette.dim)
                    }
                    .font(.system(size: 12))
                }
                Text("지금 판 v\(detail.memory.version)")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.dim)
            }
            .padding(.leading, 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("headMemory.history")
        }
    }

    // MARK: 동작

    private func actions(_ memory: Memory) -> some View {
        HStack(spacing: 8) {
            if model.draft != nil {
                Button { Task { await model.saveEdit() } } label: {
                    HeadMemoryButtonLabel(title: "저장", prominent: true)
                }
                .buttonStyle(.hejo)
                .disabled(model.busy)
                .accessibilityIdentifier("headMemory.save")
                Button { model.cancelEdit() } label: { HeadMemoryButtonLabel(title: "취소") }
                    .buttonStyle(.hejo)
                    .accessibilityIdentifier("headMemory.cancelEdit")
            } else {
                Button { model.beginEdit() } label: { HeadMemoryButtonLabel(title: "고치기", prominent: true) }
                    .buttonStyle(.hejo)
                    .disabled(model.busy)
                    .accessibilityIdentifier("headMemory.edit")
                Button { requestDelete(memory) } label: { HeadMemoryButtonLabel(title: "지우기", destructive: true) }
                    .buttonStyle(.hejo)
                    .disabled(model.busy)
                    .accessibilityIdentifier("headMemory.delete")
            }
            Text("고치면 '내가 확인' 표시가 붙고 자동 정리가 바꾸지 않아요")
                .font(.system(size: 11))
                .foregroundStyle(palette.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }
}

/// 키워드 칩을 폭에 맞춰 줄바꿈해 놓는다.
struct HeadMemoryKeywordFlow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
