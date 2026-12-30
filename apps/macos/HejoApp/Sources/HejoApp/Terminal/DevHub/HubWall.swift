import SwiftUI
import HejoCore

struct HubWall: View {
    let hub: DevHub
    let client: PluginClient
    let active: Bool
    let selected: String?
    let close: () -> Void
    let choose: (HubItem) -> Void
    @EffectiveReduceMotion private var reduced
    private var running: Int { hub.items.filter { $0.state == "running" }.count }
    private var motion: OfficeMotion { !hub.waiting.isEmpty ? .glasses : running > 0 ? .work : .phone }

    var body: some View {
        ScrollViewReader { scroll in
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Button("관제실", systemImage: "chevron.left", action: close)
                    Text("개발실").font(.headline)
                    Spacer()
                    Text(hub.notice).foregroundStyle(.secondary)
                }
                HStack(spacing: 18) {
                    if active {
                        DevHubLayer(motion: motion, reduced: reduced)
                            .frame(width: 196, height: 128)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(alignment: .topLeading) {
                                Text("TWR  " + (motion == .glasses ? "답 기다리는 중" : motion == .work ? "작업 중" : "쉬는 중"))
                                    .font(.caption.bold()).padding(5).background(.black.opacity(0.72), in: Capsule())
                                    .foregroundStyle(.white).padding(6)
                            }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("개발 \(hub.items.count)편").font(.title2.bold())
                        let done = hub.counts["finished", default: 0]
                        let offline = hub.counts["disconnected", default: 0]
                        let errors = hub.counts["error", default: 0]
                        Text("진행 \(running)   완료 \(done)   끊김 \(offline)   오류 \(errors)").foregroundStyle(.secondary)
                        HStack {
                            Label("내 답 \(hub.waiting.count)", systemImage: "bell")
                            ForEach(hub.waiting.prefix(3)) { item in
                                Button(hub.gate(item)) { reveal(item, scroll) }
                            }
                        }.foregroundStyle(.orange)
                    }
                }.frame(height: 128)
                HStack {
                    Text("개발 모니터").bold()
                    Spacer()
                    if let next = hub.waiting.first(where: { hub.fresh.contains($0.id) }) {
                        Button("새로 답할 것 · " + hub.gate(next)) { reveal(next, scroll) }
                            .buttonStyle(.borderedProminent).tint(.orange)
                    }
                }
                GeometryReader { geo in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 16) {
                            ForEach(hub.items) { item in
                                monitor(item).frame(height: max(160, (geo.size.height-16)/2)).id(item.id)
                            }
                        }
                    }.padding(.horizontal, -6).contentMargins(.horizontal, 6, for: .scrollContent)
                }
            }
        }
    }

    private func reveal(_ item: HubItem, _ scroll: ScrollViewProxy) {
        scroll.scrollTo(item.id, anchor: .top)
        hub.fresh.remove(item.id)
    }

    private func monitor(_ item: HubItem) -> some View {
        let waiting = item.state == "waiting", picked = item.id == selected
        let amber = Color(red: 1, green: 0.77, blue: 0.24)
        return Button {
            hub.fresh.remove(item.id)
            choose(item)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Paseo").font(.caption.monospaced().bold())
                    Divider()
                    Text(hub.lastUpdate(item)).font(.caption).lineLimit(5)
                        .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                    if let page = hub.details.page(item), !page.questions.isEmpty, let line = page.timeline.last {
                        Text(line.text).font(.caption).lineLimit(3).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text("최근 갱신").font(.caption2).foregroundStyle(.secondary)
                    Text(item.localTime).font(.caption2.monospaced()).lineLimit(1).minimumScaleFactor(0.6)
                }
                .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(Color(white: 0.12))
                VStack(alignment: .leading, spacing: 6) {
                    Text(hub.gate(item) + "  " + item.name).lineLimit(1).bold()
                    if let request = hub.details.page(item)?.questions.first {
                        let lines = request.preview.split(separator: "\n")
                        Text(String(lines.dropFirst(request.kind == "question" ? 0 : 1).first ?? lines.first ?? ""))
                            .lineLimit(1)
                    } else { Text(item.statusLine).lineLimit(1) }
                }.padding(10).foregroundStyle(waiting ? amber : .white)
            }
            .foregroundStyle(.white)
            .background(waiting ? Color(red: 0.19, green: 0.17, blue: 0.13) : Color(red: 0.08, green: 0.13, blue: 0.21))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(picked || waiting ? amber : .gray.opacity(0.45),
                        style: StrokeStyle(lineWidth: picked ? 2 : 1, dash: item.state == "disconnected" && !picked ? [4,4] : []))
                if active && item.state == "running" {
                    DevHubLayer(reduced: reduced, selected: picked).padding(picked ? -5 : -1).allowsHitTesting(false)
                }
            }
        }.buttonStyle(.plain)
        .modifier(HubDetailReader(item: item, active: active, details: hub.details, client: client))
    }
}
