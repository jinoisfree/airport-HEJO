// 상세와 견본의 머리에 놓이는 탑승권: 왼쪽에 예약과 맡은 직원, 오른쪽 꼬리표에 시각이나 상태.
import SwiftUI

struct SchedulePass: View {
    struct Stub {
        var label: String?
        let word: String
        var trouble = false
        let spoken: String
        let id: String
    }
    let caption: String
    let title: String
    let staff: String
    let id: String
    let stub: Stub
    @Environment(\.palette) private var palette

    private static let height: CGFloat = 64

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(caption).font(.mono(10.5, .medium)).foregroundStyle(palette.cardSubtle).lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Text(title).lineLimit(1)
                    Image(systemName: "airplane").font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.accent)
                    // 예약 이름이 길어도 맡은 직원은 보여야 한다.
                    Text(staff).lineLimit(1).frame(maxWidth: 110, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                }
                .font(.system(size: 14.5, weight: .bold)).foregroundStyle(palette.ticketInk)
            }
            .padding(.vertical, 10).padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(staff), \(caption)")
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(id)

            VStack(spacing: 1) {
                if let label = stub.label { Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.cardSubtle) }
                Text(stub.word).font(.mono(16, .bold)).foregroundStyle(stub.trouble ? palette.skillRed : palette.ticketNumber)
            }
            .lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal, 4)
            .frame(width: 76).frame(maxHeight: .infinity)
            .background(palette.ticketStub)
            .overlay(alignment: .leading) {
                Path { path in
                    path.move(to: .zero)
                    path.addLine(to: CGPoint(x: 0, y: Self.height))
                }
                .stroke(palette.cardInk.opacity(0.2), style: StrokeStyle(lineWidth: 2, dash: [5, 4])).frame(width: 1)
            }
            .help(stub.spoken)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stub.spoken)
            .accessibilityIdentifier(stub.id)
        }
        .frame(height: Self.height)
        .background(palette.ticket)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(palette.cardInk.opacity(0.12)))
    }
}
