import SwiftUI
import HejoCore

enum HubMonitorLayout {
    static let gap: CGFloat = 14

    static func columns(width: CGFloat, scale: CGFloat) -> Int {
        let minimum = 168 * max(1, scale)
        if width >= 3 * minimum + 2 * gap { return 3 }
        if width >= 2 * minimum + gap { return 2 }
        return 1
    }
}

struct HubMonitorMarks {
    let selected: Bool
    let waiting: Bool

    var symbol: String? { selected ? "checkmark.circle.fill" : nil }
    var notice: String? { waiting ? "응답 필요" : nil }
}

struct HubTowerHeader: View {
    let hub: DevHub
    let paired: [HubPairedMonitor]
    let active: Bool
    var openHead: (() -> Void)? = nil
    var onWaiting: (() -> Void)? = nil
    @EffectiveReduceMotion private var reduced

    var body: some View {
        let counts = hub.counts(including: paired)
        let motion: OfficeMotion = counts["waiting", default: 0] > 0 ? .glasses
            : counts["running", default: 0] > 0 ? .work : .phone
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) {
                tower(motion).frame(width: TerminalColumnLayout.gatesWidth, height: ControlRoomBox.height)
                summary(counts).fixedSize(horizontal: true, vertical: false)
            }
            HStack(spacing: 10) {
                tower(motion).frame(width: 96, height: 76)
                summary(counts)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func tower(_ motion: OfficeMotion) -> some View {
        let art = DevHubLayer(motion: motion, reduced: reduced || !active)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: ControlRoomBox.cornerRadius))
            .overlay(alignment: .topLeading) {
                Text("TWR").font(.body.monospaced().bold()).padding(5)
                    .background(.black.opacity(0.72), in: Capsule())
                    .foregroundStyle(.white).padding(6)
            }
        if let openHead {
            Button(action: openHead) { art.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel("관제실로 돌아가기")
        } else {
            art.accessibilityLabel("관제탑, \(motion.statusText)")
        }
    }

    private func summary(_ counts: [String: Int]) -> some View {
        let waiting = counts["waiting", default: 0]
        return VStack(alignment: .leading, spacing: 7) {
            Text(hub.complete ? "표시 중인 개발 \(hub.items.count + paired.count)건" : "개발 모니터")
                .font(.title3.bold()).accessibilityAddTraits(.isHeader)
            if hub.complete {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        count(.running, in: counts)
                        count(.finished, in: counts)
                        count(.disconnected, in: counts)
                        count(.error, in: counts)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack { count(.running, in: counts); count(.finished, in: counts) }
                        HStack { count(.disconnected, in: counts); count(.error, in: counts) }
                    }
                }
                .foregroundStyle(.secondary)
            } else {
                Text(hub.notice).foregroundStyle(.secondary)
            }
            if waiting > 0 {
                let label = hub.complete ? "응답 필요 \(waiting)건" : "응답 필요"
                if let onWaiting {
                    Button(label, systemImage: "bell", action: onWaiting)
                        .buttonStyle(.borderedProminent).tint(.orange)
                } else {
                    Label(label, systemImage: "bell").foregroundStyle(.orange)
                }
            }
        }
    }

    private func count(_ state: HubMonitorState, in counts: [String: Int]) -> some View {
        Text("\(state.label) \(counts[state.rawValue, default: 0])")
            .font(.body.monospacedDigit())
    }
}

struct HubWall: View {
    @Bindable var hub: DevHub
    let client: PluginClient
    let active: Bool
    var paired: [HubPairedMonitor] = []
    let selected: String?
    var selectedPaired: HubPairedMonitor.ID? = nil
    let close: () -> Void
    var choosePaired: (HubPairedMonitor) -> Void = { _ in }
    let choose: (HubItem) -> Void
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HubTowerHeader(hub: hub, paired: paired, active: active, openHead: close, onWaiting: nextWaiting)
            GeometryReader { geo in
                let columns = HubMonitorLayout.columns(width: geo.size.width, scale: textScale)
                let independentHeight = max(160, (geo.size.height - 16) / 2)
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: HubMonitorLayout.gap),
                                             count: columns), spacing: 16) {
                        if !paired.isEmpty {
                            Section {
                                ForEach(paired) { item in
                                    monitor(item).id(HubMonitorAnchor.paired(item.id))
                                }
                            } header: {
                                heading("이 주제의 개발")
                            }
                        }
                        if !hub.items.isEmpty {
                            Section {
                                ForEach(hub.items) { item in
                                    monitor(item).frame(minHeight: independentHeight)
                                        .id(HubMonitorAnchor.independent(item.id))
                                }
                            } header: {
                                heading("다른 개발")
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollPosition(id: $hub.wallPosition, anchor: .top)
                .padding(.horizontal, -6).contentMargins(.horizontal, 6, for: .scrollContent)
            }
        }
    }

    private var nextWaiting: (() -> Void)? {
        if let item = paired.first(where: { $0.state == .waiting && $0.canOpen }) {
            return {
                hub.wallPosition = .paired(item.id)
                choosePaired(item)
            }
        }
        if let item = hub.waiting.first(where: { hub.fresh.contains($0.id) && hub.details.canAddress($0) })
            ?? hub.waiting.first(where: hub.details.canAddress) {
            return {
                hub.wallPosition = .independent(item.id)
                hub.fresh.remove(item.id)
                choose(item)
            }
        }
        return nil
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.headline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private func monitor(_ item: HubPairedMonitor) -> some View {
        Button { choosePaired(item) } label: {
            HubMonitorCard(source: item.id.tabID == nil ? "팀장" : "Paseo", state: item.state,
                           selected: item.id == selectedPaired, active: active) {
                if !item.title.isEmpty {
                    Text(item.title).font(.body).fixedSize(horizontal: false, vertical: true)
                }
                if let note = item.note {
                    Text(note).font(.body).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                Text(item.name).font(.headline).fixedSize(horizontal: false, vertical: true)
            }
        }
        .studioChoice(selected: item.id == selectedPaired, focusColor: .white, hoverColor: .white.opacity(0.75))
        .disabled(!item.canOpen)
    }

    private func monitor(_ item: HubItem) -> some View {
        let picked = item.id == selected
        return Button {
            hub.fresh.remove(item.id)
            choose(item)
        } label: {
            HubMonitorCard(source: "Paseo", state: item.monitorState,
                           selected: picked, active: active) {
                Text(hub.lastUpdate(item)).font(.body).lineLimit(5)
                    .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                if let page = hub.details.page(item), !page.questions.isEmpty, let line = page.timeline.last {
                    Text(line.text).font(.body).lineLimit(3).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("최근 갱신").font(.subheadline).foregroundStyle(.secondary)
                Text(item.localTime).font(.body.monospacedDigit())
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Text(hub.gate(item) + "  " + item.name).font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .studioChoice(selected: picked, focusColor: .white, hoverColor: .white.opacity(0.75))
        .modifier(HubDetailReader(item: item, active: active, details: hub.details, client: client))
    }
}

private struct HubMonitorCard<Feed: View, Footer: View>: View {
    let source: String
    let state: HubMonitorState
    let selected: Bool
    let active: Bool
    @ViewBuilder let feed: Feed
    @ViewBuilder let footer: Footer
    @EffectiveReduceMotion private var reduced

    var body: some View {
        let waiting = state == .waiting
        let marks = HubMonitorMarks(selected: selected, waiting: waiting)
        let amber = Color(red: 1, green: 0.77, blue: 0.24)
        let shape = RoundedRectangle(cornerRadius: 12)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(source).font(.body.monospaced().bold())
                    Spacer(minLength: 0)
                    if let symbol = marks.symbol {
                        Image(systemName: symbol).foregroundStyle(amber).accessibilityHidden(true)
                    }
                }
                Divider()
                feed
            }
            .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Color(white: 0.12))
            VStack(alignment: .leading, spacing: 4) {
                footer
                Text(marks.notice ?? state.label).font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(waiting ? amber : .white)
        }
        .multilineTextAlignment(.leading)
        .foregroundStyle(.white)
        .background(waiting ? Color(red: 0.19, green: 0.17, blue: 0.13) : Color(red: 0.08, green: 0.13, blue: 0.21))
        .clipShape(shape)
        .contentShape(shape)
        .overlay {
            shape.strokeBorder(selected || waiting ? amber : .gray.opacity(0.45),
                style: StrokeStyle(lineWidth: selected ? 2 : 1,
                                   dash: state == .disconnected && !selected ? [4, 4] : []))
            if active && state == .running {
                DevHubLayer(reduced: reduced, selected: selected).padding(selected ? -5 : -1).allowsHitTesting(false)
            }
        }
    }
}
