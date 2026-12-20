// 관제 기록부의 왼쪽(종류·상태 거르기)과 가운데(검색칸·항목 목록). 시안 head-agent-ui-v4 ③ `.mf`·`.mlist`.
import HejoCore
import SwiftUI

// MARK: 종류 색

/// 종류 표의 색(시안 `.k-sum`·`.k-dec`…). 모르는 종류는 흐린 색.
enum HeadMemoryKindStyle {
    static func fill(_ kind: String) -> Color? {
        switch kind {
        case "topic_summary": Color(hex: 0x6E96DC, opacity: 0.18)
        case "project_summary": Color(hex: 0x8CAAD2, opacity: 0.18)
        case "decision": Color(hex: 0xF2B01E, opacity: 0.18)
        case "open_item": Color(hex: 0x4CC38A, opacity: 0.18)
        case "user_fact": Color(hex: 0xAA82DC, opacity: 0.2)
        case "record": Color(hex: 0x3FB4C8, opacity: 0.18)
        case "conflict": Color(hex: 0xFF7B72, opacity: 0.18)
        default: nil
        }
    }

    static func ink(_ kind: String, dark: Bool) -> Color? {
        switch kind {
        case "topic_summary": Color(hex: dark ? 0x8FB4F0 : 0x2F5FAE)
        case "project_summary": Color(hex: dark ? 0xB4C6DD : 0x3E5878)
        case "decision": Color(hex: dark ? 0xF2C45A : 0x8A5C00)
        case "open_item": Color(hex: dark ? 0x6FD6A3 : 0x1F8A5B)
        case "user_fact": Color(hex: dark ? 0xC3A6EC : 0x6B3FA8)
        case "record": Color(hex: dark ? 0x6CCFE0 : 0x0E7490)
        case "conflict": Color(hex: dark ? 0xFF9A92 : 0xC2410C)
        default: nil
        }
    }
}

/// 종류 표(`결정`). 모르는 종류는 글자 그대로.
struct HeadMemoryKindTag: View {
    @Environment(\.palette) private var palette
    let kind: String

    var body: some View {
        Text(HeadMemoryText.kind(kind))
            .font(.system(size: 10.5, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(HeadMemoryKindStyle.ink(kind, dark: palette.isDark) ?? palette.dim)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(HeadMemoryKindStyle.fill(kind) ?? palette.line2, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// 금융 표시(자물쇠). 시안 `.lock`.
struct HeadMemoryLockBadge: View {
    var text = "금융"

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "lock").font(.system(size: 8, weight: .semibold))
            Text(text)
        }
        .font(.system(size: 10))
        .foregroundStyle(Color(hex: 0xE9B44C))
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(hex: 0xE9B44C, opacity: 0.35), lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("금융 표시")
    }
}

/// 사용자 확인 표시(`✓ 내가 확인`).
struct HeadMemoryConfirmedBadge: View {
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 3) {
            Text("✓").fontWeight(.bold).foregroundStyle(palette.ok)
            Text("내가 확인")
        }
        .font(.system(size: 11))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("내가 확인한 기억")
    }
}

// MARK: 왼쪽: 거르기

struct HeadMemoryFilterColumn: View {
    @Environment(\.palette) private var palette
    let model: HeadMemoryModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                sectionTitle("종류", first: true)
                row(title: "전체", swatch: nil, count: model.kindCounts[""], selected: model.kind == nil, id: "all") {
                    await model.setKind(nil)
                }
                ForEach(HeadMemoryModel.kinds, id: \.self) { kind in
                    row(title: HeadMemoryText.kind(kind), swatch: kind, count: model.kindCounts[kind],
                        selected: model.kind == kind, id: kind) {
                        await model.setKind(kind)
                    }
                }
                sectionTitle("상태", first: false)
                ForEach(HeadMemoryModel.StatusFilter.allCases, id: \.self) { filter in
                    row(title: filter.title, swatch: nil, count: nil, selected: model.statusFilter == filter,
                        id: "status.\(filter.rawValue)") {
                        await model.setStatusFilter(filter)
                    }
                }
                Text("보관·대체된 기억은 '보관·대체 포함'에서 보여요. 지운 기억은 어디에도 나오지 않아요.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 14)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("headMemory.filters")
    }

    private func sectionTitle(_ text: String, first: Bool) -> some View {
        Text(text)
            .font(.mono(10, .medium))
            .tracking(1.4)
            .foregroundStyle(palette.dim)
            .padding(.horizontal, 6)
            .padding(.top, first ? 0 : 10)
            .padding(.bottom, 4)
    }

    private func row(
        title: String, swatch: String?, count: Int?, selected: Bool, id: String,
        action: @escaping @MainActor () async -> Void
    ) -> some View {
        Button { Task { await action() } } label: {
            HStack(spacing: 8) {
                if let swatch {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(HeadMemoryKindStyle.ink(swatch, dark: palette.isDark) ?? palette.dim)
                        .frame(width: 8, height: 8)
                }
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if let count { Text("\(count)").font(.mono(11, .medium)).foregroundStyle(palette.dim) }
            }
            .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(selected ? palette.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(swatch != nil || id == "all" ? "headMemory.kind.\(id)" : "headMemory.\(id)")
    }
}

// MARK: 가운데: 검색·목록

struct HeadMemoryListColumn: View {
    @Environment(\.palette) private var palette
    let model: HeadMemoryModel
    let projectName: (String?) -> String?
    @Local private var searchedQuery = ""

    var body: some View {
        VStack(spacing: 0) {
            searchField
            summary
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.items) { memory in
                        row(memory)
                        Rectangle().fill(palette.line2).frame(height: 1).padding(.horizontal, 8)
                    }
                    if model.hasMore {
                        Button { Task { await model.loadMore() } } label: {
                            HeadMemoryButtonLabel(title: "더 보기 (\(model.items.count)/\(model.total))")
                        }
                        .buttonStyle(.hejo)
                        .disabled(model.loading)
                        .padding(.vertical, 10)
                        .accessibilityIdentifier("headMemory.more")
                    }
                    if model.loaded, model.items.isEmpty {
                        Text(emptyText)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.dim)
                            .multilineTextAlignment(.center)
                            .padding(24)
                            .accessibilityIdentifier("headMemory.empty")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        // 검색어는 잠깐 멈춘 뒤 다시 읽는다(Return은 바로).
        .task(id: model.query) {
            guard model.query != searchedQuery else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            searchedQuery = model.query
            await model.reload()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("headMemory.list")
    }

    private var emptyText: String {
        model.query.trimmingCharacters(in: .whitespaces).isEmpty
            ? "아직 이 조건의 기억이 없어요. 헤드가 대화를 정리하면 여기에 쌓여요."
            : "'\(model.query)'에 맞는 기억이 없어요."
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(palette.dim)
            TextField("기억 찾기(줄·본문·키워드)", text: Binding(get: { model.query }, set: { model.query = $0 }))
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .onSubmit {
                    searchedQuery = model.query
                    Task { await model.reload() }
                }
                .accessibilityIdentifier("headMemory.search")
            if !model.query.isEmpty {
                Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(palette.dim) }
                    .buttonStyle(.hejo)
                    .accessibilityLabel("검색어 지우기")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(palette.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(palette.line, lineWidth: 1))
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 6)
    }

    private var summary: some View {
        HStack(spacing: 6) {
            Text([model.kind.map(HeadMemoryText.kind) ?? "전체", model.statusFilter.title, "\(model.total)건"]
                .joined(separator: " · "))
            if model.loading { ProgressView().controlSize(.mini) }
            Spacer()
        }
        .font(.system(size: 11))
        .foregroundStyle(palette.dim)
        .padding(.horizontal, 18)
        .padding(.bottom, 6)
        .accessibilityIdentifier("headMemory.summary")
    }

    private func row(_ memory: Memory) -> some View {
        let selected = model.selectedID == memory.id
        return Button { Task { await model.select(memory.id) } } label: {
            HStack(spacing: 10) {
                HeadMemoryKindTag(kind: memory.kind)
                    .frame(width: 74, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(memory.line)
                            .font(.system(size: 12.5, weight: .medium))
                            .strikethrough(memory.status == "superseded")
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if memory.sensitive { HeadMemoryLockBadge() }
                    }
                    Text(secondary(memory))
                        .font(.system(size: 11))
                        .foregroundStyle(palette.dim)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing(memory)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.dim)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(selected ? palette.accent.opacity(0.12) : .clear)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(palette.accent).frame(width: 3) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.hejo(.row))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .opacity(memory.isCurrent ? 1 : 0.55)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("headMemory.row.\(memory.id)")
    }

    private func secondary(_ memory: Memory) -> String {
        var parts: [String] = []
        if let name = projectName(memory.projectID) { parts.append(name) }
        if let validity = HeadMemoryText.validity(from: memory.validFrom, to: memory.validTo) {
            parts.append(validity)
        } else {
            parts.append(HeadMemoryText.time(memory.updatedAt))
        }
        if let remind = HeadMemoryText.remind(memory.remindAt) { parts.append(remind) }
        if !memory.isCurrent { parts.append(HeadMemoryText.status(memory.status)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func trailing(_ memory: Memory) -> some View {
        if memory.userConfirmed {
            HeadMemoryConfirmedBadge()
        } else if memory.status != "active" {
            Text(HeadMemoryText.status(memory.status))
        } else {
            Text("\(memory.useCount)회 사용")
        }
    }
}
