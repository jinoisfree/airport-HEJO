// HEJO v1 10단계(갈래 D). 프로젝트 '고객 채널' 카드: 연결 상태, 켜기…(직원 + 출처), 끄기.
// 글·검증은 `CustomerChannelText`·`CustomerChannelForm`(Logic)이 하고, 요청은 `TerminalAction`이 보낸다.
import HejoCore
import SwiftUI

/// 프로젝트 화면의 고객 채널 칩(`고객 채널` / `고객 채널 · 연결됨`). 누르면 카드가 열린다.
struct CustomerChannelChip: View {
    let project: Project
    let model: TerminalModel
    @Environment(\.palette) private var palette

    var body: some View {
        let connected = project.customerChannel != nil
        Button { model.submit(.showOverlay(.customerChannel(project.id))) } label: {
            HStack(spacing: 4) {
                Image(systemName: connected ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right").font(.system(size: 10))
                Text(CustomerChannelText.chipTitle(for: project)).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(connected ? palette.accent : palette.dim)
            .padding(.horizontal, 8).frame(height: 22)
            .overlay(Capsule().strokeBorder(connected ? palette.accent.opacity(0.6) : palette.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.hejo)
        .help("고객 채널 연결 상태 보기·켜기·끄기")
        .accessibilityLabel(CustomerChannelText.chipAccessibilityName(for: project))
        .accessibilityIdentifier("customer.channel.chip")
    }
}

/// 겹침 카드. 프로젝트는 id로 목록에서 그때그때 찾아 응답으로 바뀐 연결을 바로 보인다.
struct CustomerChannelCard: View {
    let model: TerminalModel
    let projectID: String
    @Environment(\.palette) private var palette
    @Local private var form = CustomerChannelForm(profile: nil, sources: [])
    @Local private var editing = false
    @Local private var seeded = false
    @Local private var failure: String?
    @Local private var busy = false
    @Local private var turnedOff = false

    private var project: Project? { model.projects.items.first { $0.id == projectID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("고객 채널").font(.system(size: 17, weight: .bold))
            if let project {
                Text(project.name).font(.system(size: 12)).foregroundStyle(.secondary)
                statusRow(project)
                if editing { formBody(project) } else { actions(project) }
                if turnedOff {
                    Text(CustomerChannelText.disconnectedNotice).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if let failure { Text(failure).font(.system(size: 12)).foregroundStyle(TerminalPalette.error) }
            } else {
                Text("프로젝트를 찾지 못했어요").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(editing ? "취소" : "닫기") {
                    if editing { editing = false; failure = nil } else { model.submit(.dismissOverlay) }
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(editing ? "고객 채널 켜기 취소" : "고객 채널 닫기")
            }
        }
        .onAppear {
            if !seeded, let project { form = CustomerChannelForm.initial(for: project); seeded = true }
        }
    }

    private func statusRow(_ project: Project) -> some View {
        HStack(spacing: 6) {
            Circle().fill(project.customerChannel == nil ? palette.cardSubtle : palette.ok).frame(width: 8, height: 8)
            Text(CustomerChannelText.status(of: project)).font(.system(size: 13, weight: .semibold))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("고객 채널 상태, " + CustomerChannelText.status(of: project).replacingOccurrences(of: " · ", with: ", "))
    }

    @ViewBuilder private func actions(_ project: Project) -> some View {
        let connected = project.customerChannel != nil
        VStack(alignment: .leading, spacing: 8) {
            Text(connected ? CustomerChannelText.disconnectHint : CustomerChannelText.connectHint)
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button(connected ? "바꾸기…" : "켜기…") {
                    form = CustomerChannelForm.initial(for: project)
                    failure = nil
                    turnedOff = false
                    editing = true
                }
                .disabled(busy || project.members.isEmpty)
                .accessibilityLabel(connected ? "고객 채널 바꾸기…" : "고객 채널 켜기…")
                if connected {
                    Button("끄기", role: .destructive) { disconnect(project) }
                        .disabled(busy)
                        .accessibilityLabel("고객 채널 끄기")
                }
            }
            if project.members.isEmpty {
                Text("먼저 프로젝트에 직원을 고용해 주세요").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func formBody(_ project: Project) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("고객 문의를 맡을 직원").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(project.members) { member in memberRow(member) }
            Text("받을 출처").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 4)
            HStack(spacing: 14) {
                ForEach(CustomerSource.all, id: \.self) { source in
                    Toggle(CustomerSource.displayName(for: source), isOn: Binding(
                        get: { form.sources.contains(source) }, set: { _ in form.toggle(source) }))
                        .toggleStyle(.checkbox)
                        .accessibilityLabel("고객 채널 출처 \(CustomerSource.displayName(for: source))")
                }
            }
            if form.sources.isEmpty {
                Text(CustomerChannelText.sourcesRequired).font(.system(size: 11)).foregroundStyle(TerminalPalette.error)
            }
            HStack {
                Spacer()
                Button(project.customerChannel == nil ? "연결" : "저장") { connect(project) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || !form.canSubmit)
                    .accessibilityLabel(project.customerChannel == nil ? "고객 채널 연결" : "고객 채널 저장")
            }
        }
    }

    private func memberRow(_ member: Member) -> some View {
        let selected = form.profile == member.profile
        return Button { form.profile = member.profile } label: {
            HStack(spacing: 8) {
                AvatarView(profile: member.profile, name: member.displayNameOrProfile, size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(member.displayNameOrProfile).font(.system(size: 13, weight: .medium))
                    Text(RoleLabel.text(for: member.role)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? palette.accent : palette.cardSubtle)
            }
            .padding(.horizontal, 8).frame(height: 34)
            .background(palette.agentBubble, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? palette.accent : palette.cardInk.opacity(0.12), lineWidth: selected ? 1.5 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.hejo(.row))
        .accessibilityLabel("고객 채널 직원 \(member.displayNameOrProfile)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func connect(_ project: Project) {
        guard !busy else { return }
        busy = true
        let snapshot = form
        Task {
            failure = await model.perform(.connectCustomerChannel(
                projectID: project.id, profile: snapshot.profile, sources: snapshot.orderedSources))
            busy = false
            if failure == nil { model.submit(.dismissOverlay) }
        }
    }

    private func disconnect(_ project: Project) {
        guard !busy else { return }
        busy = true
        Task {
            failure = await model.perform(.disconnectCustomerChannel(projectID: project.id))
            busy = false
            turnedOff = failure == nil
        }
    }
}
