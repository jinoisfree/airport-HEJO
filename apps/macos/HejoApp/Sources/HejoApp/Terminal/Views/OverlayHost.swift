// v23 기준, 최종 UI 확정본 (design-drafts/hejo-mockup-v23.html)
import HejoCore
import SwiftUI

/// 새 프로젝트·새 주제·직원 고용 카드(시안의 어두운 스크림 위 카드). 시트 대신 화면 안 겹침으로 띄워
/// 포커스를 빼앗지 않는 패널에서도 동작한다.
struct OverlayHost: View {
    @Bindable var model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        if let overlay = model.overlay, model.phase.isConnected {
            ZStack {
                Color(hex: 0x060A12, opacity: 0.6).ignoresSafeArea().onTapGesture { model.overlay = nil }
                Group {
                    switch overlay {
                    case .newProject: NameCard(title: "새 프로젝트", prompt: "프로젝트 이름", limit: ContractConstants.projectNameMaxChars, model: model) { await model.createProject(name: $0) }
                    case .newTopic: NameCard(title: "새 주제", prompt: "주제 제목", limit: ContractConstants.topicTitleMaxChars, model: model) { await model.createTopic(title: $0) }
                    case .hire: HireCard(model: model)
                    }
                }
                .padding(24)
                .frame(width: overlay == .hire ? 520 : 380)
                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 18))
                .foregroundStyle(palette.cardInk)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
            }
            .padding(.top, 56)
        }
    }
}

/// 이름 하나를 받는 카드(새 프로젝트·새 주제 공용).
private struct NameCard: View {
    let title: String
    let prompt: String
    let limit: Int
    let model: TerminalModel
    let create: (String) async -> String?
    @Local private var name = ""
    @Local private var failure: String?
    @Local private var busy = false
    @FocusState private var focused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 17, weight: .bold))
            TextField(prompt, text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(submit)
            Text("\(trimmed.count) / \(limit)").font(.system(size: 11)).foregroundStyle(.secondary)
            if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            HStack {
                Spacer()
                Button("취소") { model.overlay = nil }.keyboardShortcut(.cancelAction)
                Button("만들기", action: submit).keyboardShortcut(.defaultAction)
                    .disabled(busy || trimmed.isEmpty || trimmed.count > limit)
            }
        }
        .onAppear { focused = true }
    }

    private func submit() {
        guard !busy, !trimmed.isEmpty, trimmed.count <= limit else { return }
        busy = true
        Task {
            failure = await create(trimmed)
            busy = false
            if failure == nil { model.overlay = nil }
        }
    }
}

/// 직원 고용 카드: 역할 템플릿 고르기 → 이름 → 고용. 연결이 필요한 도구는 목록으로만 보여 준다.
private struct HireCard: View {
    let model: TerminalModel
    @Environment(\.palette) private var palette
    @Local private var templates: [HireTemplate] = []
    @Local private var loaded = false
    @Local private var selected: String?
    @Local private var name = ""
    @Local private var displayName = ""
    @Local private var failure: String?
    @Local private var result: HireResult?
    @Local private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("직원 고용").font(.system(size: 17, weight: .bold))
            if let result { hired(result) } else { form }
        }
        .task {
            switch await model.loadHireTemplates() {
            case .success(let list): templates = list; selected = list.first?.id
            case .failure(let error): failure = error.description
            }
            loaded = true
        }
    }

    @ViewBuilder private var form: some View {
        if !loaded {
            ProgressView().controlSize(.small)
        } else {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(templates) { template in
                    Button { selected = template.id } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(template.label).font(.system(size: 13, weight: .bold))
                            Text(template.description).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected == template.id ? Color(hex: 0xF2A900) : palette.cardInk.opacity(0.12), lineWidth: selected == template.id ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            if let template = templates.first(where: { $0.id == selected }), !template.toolsets.isEmpty {
                Text("기본 도구: " + template.toolsets.map { $0.name + ($0.configured ? "" : " (연결 필요)") }.joined(separator: ", "))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            TextField("이름 (영문 프로필 이름)", text: $name).textFieldStyle(.roundedBorder)
            TextField("표시 이름 (선택)", text: $displayName).textFieldStyle(.roundedBorder)
            if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            HStack {
                Spacer()
                Button("취소") { model.overlay = nil }.keyboardShortcut(.cancelAction)
                Button("고용", action: submit).keyboardShortcut(.defaultAction)
                    .disabled(busy || selected == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func hired(_ result: HireResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(result.profile.displayName) 님을 고용했어요").font(.system(size: 14, weight: .semibold))
            if !result.needsConnection.isEmpty {
                Text("연결이 필요한 도구: " + result.needsConnection.map(\.toolset).joined(separator: ", "))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button("닫기") { model.overlay = nil }.keyboardShortcut(.defaultAction) }
        }
    }

    private func submit() {
        guard let selected else { return }
        busy = true
        failure = nil
        let display = displayName.trimmingCharacters(in: .whitespaces)
        Task {
            switch await model.hire(template: selected, name: name.trimmingCharacters(in: .whitespaces), displayName: display.isEmpty ? nil : display) {
            case .success(let hired): result = hired
            case .failure(let error): failure = error.description
            }
            busy = false
        }
    }
}
