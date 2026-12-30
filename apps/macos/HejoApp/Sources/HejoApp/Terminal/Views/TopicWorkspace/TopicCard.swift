import SwiftUI

struct TopicCard: View {
    let row: TopicRowData
    let selected: Bool
    let compact: Bool
    let narrow: Bool
    @EffectiveReduceMotion private var reduceMotion
    @Local private var hover = false

    /// 진행 표시(맥박)를 그리는지. 완료·보관된 주제는 busy여도 그리지 않는다.
    var working: Bool { row.busy && !row.completed && !row.archived }
    /// 완료·보관 행은 흐린 색으로 그린다.
    private var dimmed: Bool { row.completed || row.archived }

    /// 상태 글자.
    var statusText: String { row.archived ? "보관" : row.completed ? "완료" : "진행 중" }
    /// 상태의 접근성 이름.
    var statusAccessibilityLabel: String {
        row.archived ? "보관" : row.completed ? "완료" : working ? "작업 중" : "진행 중"
    }

    var body: some View {
        if working && !reduceMotion {
            TimelineView(.animation) { tick in
                card(time: tick.date.timeIntervalSinceReferenceDate)
            }
        } else {
            card(time: nil)
        }
    }

    private func card(time: Double?) -> some View {
        let working = self.working
        let shape = RoundedRectangle(cornerRadius: 8, style: .circular)
        let titleColor: UInt32 = selected ? 0xffcf76 : (dimmed ? 0x8a97aa : 0xe1e7f0)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                if row.pinned { TopicPinMark() }
                Text(row.title).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Color(hex: titleColor))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !narrow { status(working: working, time: time) }
            }
            Text(row.preview).font(.system(size: 12)).foregroundStyle(Color(hex: 0x92a0b3))
            if narrow { status(working: working, time: time) }
        }
        .lineLimit(1)
        .padding(.horizontal, compact ? 7 : 11).padding(.vertical, compact ? 9 : 12)
        .background(selected ? Color(hex: 0xffb833, opacity: 0.08) : Color.white.opacity(hover ? 0.04 : 0))
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(Color(hex: 0xf4b434)).frame(width: 3) }
        }
        .clipShape(shape)
        .overlay {
            if working {
                shape.strokeBorder(Color(hex: 0x45d694, opacity: reduceMotion ? 0.85 : 0.35), lineWidth: 1.5)
                if let time {
                    Canvas { context, size in
                        let path = shape.inset(by: 0.75).path(in: CGRect(origin: .zero, size: size))
                        for offset in [0.0, 0.5] {
                            let phase = TopicActivity.phase(at: time, offset: offset)
                            let point = path.trimmedPath(from: 0, to: phase).currentPoint ?? path.currentPoint ?? .zero
                            context.opacity = offset == 0 ? 1 : 0.48
                            context.stroke(path, with: .radialGradient(
                                Gradient(colors: [Color(hex: 0xabffdf), Color(hex: 0x60f7b9), Color(hex: 0x33dc93, opacity: 0)]),
                                center: point, startRadius: 0, endRadius: size.width * 0.38), lineWidth: 1.5)
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private func status(working: Bool, time: Double?) -> some View {
        HStack(spacing: 5) {
            if row.archived { Image(systemName: "archivebox") }
            else if row.completed { Image(systemName: "checkmark") }
            else { Circle().frame(width: 5, height: 5) }
            Text(statusText)
        }
        .fixedSize()
        .font(.system(size: 11, weight: working ? .semibold : .regular))
        .foregroundStyle(Color(hex: dimmed ? 0x8a97aa : working ? 0x74fab5 : 0x74d9b0))
        .opacity(time.map { TopicActivity.opacity(at: $0) } ?? 1)
        .accessibilityLabel(statusAccessibilityLabel)
    }
}
