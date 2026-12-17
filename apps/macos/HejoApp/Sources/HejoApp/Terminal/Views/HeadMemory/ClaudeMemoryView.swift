import HejoCore
import SwiftUI

struct ClaudeMemoryView: View {
    @Environment(\.palette) private var palette
    @Local private var model: ClaudeMemoryModel
    @Local private var search = ""
    let openSettings: () -> Void

    init(service: any HeadMemoryService, openSettings: @escaping () -> Void) {
        _model = Local(wrappedValue: ClaudeMemoryModel(service: service))
        self.openSettings = openSettings
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("클로드 기억 검색", text: $search)
                    .onSubmit { refresh() }
                    .accessibilityIdentifier("claudeMemory.search")
                Button(action: refresh) {
                    HeadMemoryButtonLabel(title: "검색", systemImage: "magnifyingglass")
                }
                Button(action: { search = ""; refresh() }) {
                    HeadMemoryButtonLabel(title: "전체 새로고침", systemImage: "arrow.clockwise")
                }
                Button(action: openSettings) {
                    HeadMemoryButtonLabel(title: "관제실 설정")
                }
            }
            .buttonStyle(.hejo)
            .padding(14)
            if let error = model.error {
                Text(error).foregroundStyle(TerminalPalette.error).padding(.bottom, 10)
            }
            Divider()
            HStack(spacing: 0) {
                list.frame(minWidth: 220, maxWidth: 370, maxHeight: .infinity)
                Divider()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await model.reload(search) }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("hejo.claudeMemorySettingsChanged"))) { _ in
            refresh()
        }
        .onDisappear { model.clear() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("claudeMemory.panel")
    }

    private func refresh() {
        model.clear()
        Task { await model.reload(search) }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(model.items) { item in
                    Button { Task { await model.select(item.id) } } label: {
                        summary(item)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(model.selectedID == item.id ? palette.accent.opacity(0.12) : Color.clear)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
                if model.loading {
                    ProgressView().controlSize(.small).padding()
                } else if model.nextCursor != nil {
                    Button { Task { await model.loadMore() } } label: {
                        HeadMemoryButtonLabel(title: "다음 페이지")
                    }
                    .buttonStyle(.hejo)
                    .padding()
                } else if model.items.isEmpty, model.error == nil {
                    Text(model.labels.isEmpty ? "관제실 설정에서 클로드 기억 폴더를 켜 주세요." : "표시할 기억이 없어요.")
                        .foregroundStyle(palette.dim)
                        .padding()
                }
            }
        }
    }

    private func summary(_ item: ClaudeMemoryItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(ClaudeMemoryModel.typeLabel(item.type)).fontWeight(.semibold)
                Text(verbatim: model.labels[item.folderID] ?? "").foregroundStyle(palette.dim)
            }
            .lineLimit(1)
            .font(.system(size: 12))
            Text(verbatim: item.description).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var detail: some View {
        if model.detailLoading {
            ProgressView().controlSize(.small)
        } else if let item = model.detail {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    summary(item)
                    Divider()
                    Text(verbatim: item.body ?? "").textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            .id(item.id)
            .accessibilityIdentifier("claudeMemory.detail")
        } else {
            Text("기억을 선택하면 본문을 읽을 수 있어요.").foregroundStyle(palette.dim)
        }
    }
}
