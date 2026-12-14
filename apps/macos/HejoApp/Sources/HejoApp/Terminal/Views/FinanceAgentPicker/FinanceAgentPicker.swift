import SwiftUI

struct FinanceAgentChoice: Identifiable {
    let id: String
    let name: String

    init?(_ row: [String: String]) {
        guard let profile = row["profile"], !profile.isEmpty else { return nil }
        id = profile
        let display = row["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        name = display.isEmpty ? profile : display
    }
}

struct FinanceAgentPicker: View {
    let chat: FinanceChatModel
    let hire: AgentHireModel?
    @Local private var showingChoices = false
    @Local private var requestedHire = false
    @Local private var pendingProfile: String?

    var body: some View {
        Button {
            pendingProfile = nil
            showingChoices = true
        } label: {
            HStack(spacing: 4) {
                Text(chat.profile.isEmpty ? "담당자 지정" : chat.name).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
        }
        .controlSize(.small)
        .disabled(chat.busy)
        .accessibilityIdentifier("finance.agent.picker")
        .popover(isPresented: $showingChoices) {
            if let pendingProfile {
                VStack(alignment: .leading, spacing: 12) {
                    Text("현재 금융 대화와 작성 중인 질문이 지워집니다.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("취소") { self.pendingProfile = nil }
                        Button(pendingProfile.isEmpty ? "담당자 해제" : "담당자 변경", role: .destructive) {
                            assign(pendingProfile)
                        }.disabled(chat.busy)
                    }
                }.padding().frame(width: 240)
            } else {
                choices
            }
        }
        .background {
            if let hire {
                HireSheetPresenter(hire: hire, requested: $requestedHire) {
                    Task {
                        await chat.refresh()
                        showingChoices = true
                    }
                }
            }
        }
    }

    private var choices: some View {
        let agents = chat.agents.compactMap(FinanceAgentChoice.init)
        return VStack(alignment: .leading, spacing: 10) {
            Text("금융 담당자").font(.headline)
            if agents.isEmpty {
                Text("지정할 직원이 없어요.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(agents) { agent in
                            Button { select(agent.id) } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(agent.name)
                                        if agent.name != agent.id {
                                            Text(agent.id).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if chat.profile == agent.id { Image(systemName: "checkmark") }
                                }
                                .padding(6).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(chat.profile == agent.id)
                        }
                    }
                }.frame(maxHeight: 230)
            }
            Divider()
            if !chat.profile.isEmpty {
                Button("담당자 해제") { select("") }
            }
            if let hire {
                Button(HireText.button) {
                    Task {
                        guard !hire.isPresented, !hire.busy else { return }
                        showingChoices = false
                        requestedHire = true
                        await hire.begin()
                    }
                }
            }
        }
        .disabled(chat.busy)
        .padding(14).frame(width: 240)
    }

    private func select(_ profile: String) {
        if !chat.messages.isEmpty || !chat.draft.isEmpty {
            pendingProfile = profile
        } else {
            assign(profile)
        }
    }

    private func assign(_ profile: String) {
        showingChoices = false
        Task { await chat.assign(profile) }
    }
}
