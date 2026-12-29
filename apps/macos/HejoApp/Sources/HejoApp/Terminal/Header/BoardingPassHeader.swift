// HEJO v1 10단계 보완(갈래 B). 채팅 머리 탑승권(사용자 승인 시안 docs/changes/hejo-v1/boarding-mock.html).
// 표 높이 64, 바깥 여백 위·좌·우 12(아래 0), GATE 칸 64, 펀치 구멍 12. 모델(`TerminalModel`)은 모르고 값과 콜백만 받는다.
import HejoCore
import SwiftUI

// MARK: 치수

/// 탑승권 머리의 치수(시안 boarding-mock.html 값). 시험과 연결 쪽(D)이 같은 값을 본다.
enum BoardingPassMetrics {
    /// 표(둥근 사각형) 높이.
    static let ticketHeight: CGFloat = 64
    /// 머리 전체(바깥 위 여백 포함) 높이 한도.
    static let maxHeaderHeight: CGFloat = 80
    /// 오른쪽 GATE 칸 너비.
    static let gateWidth: CGFloat = 64
    /// 펀치 구멍 지름.
    static let punchDiameter: CGFloat = 12

    /// 바깥 여백: 위·좌·우 12, 아래 0(목록과의 간격은 `listSpacing`).
    static let outerInsets = EdgeInsets(top: 12, leading: 12, bottom: 0, trailing: 12)
    /// 표와 메시지 목록 사이 간격(연결 쪽이 목록 위에 둔다).
    static let listSpacing: CGFloat = 10
    /// 머리 전체 높이 = 바깥 위 여백 + 표 높이 + 바깥 아래 여백(76).
    static var headerHeight: CGFloat { outerInsets.top + ticketHeight + outerInsets.bottom }

    /// 표 본문 안쪽 여백(좌우 14, 위아래 10)과 두 줄 사이 간격 5.
    static let bodyHorizontalPadding: CGFloat = 14
    static let bodyVerticalPadding: CGFloat = 10
    static let lineSpacing: CGFloat = 5
    /// 둥근 모서리.
    static let cornerRadius: CGFloat = 12
    /// 절취선 두께와 점선 무늬.
    static let perforationWidth: CGFloat = 2
    static let perforationDash: [CGFloat] = [4, 3]

    /// 글자 크기.
    static let codeFontSize: CGFloat = 10
    static let codeTracking: CGFloat = 1.2
    static let routeFontSize: CGFloat = 14.5
    static let staffFontSize: CGFloat = 12
    static let avatarSize: CGFloat = 18
    static let gateCodeFontSize: CGFloat = 17
    static let gateLabelFontSize: CGFloat = 9
    /// 상태 글자판(작은 크기) 칸 크기·글자 크기.
    static let flapCellSize = CGSize(width: 10, height: 16)
    static let flapFontSize: CGFloat = 10
    /// '대화 복사' 버튼(H9) 한 변.
    static let copyButtonSize: CGFloat = 24

    /// 이 너비(표 너비) 미만이면 좁은 판: 직원 이름을 숨기고 아바타만 둔다. 채팅 최소 너비 448 → 표 424는 좁은 판.
    static let compactTicketWidth: CGFloat = 480

    /// 머리 전체 너비(바깥 여백 포함)에서 표 너비.
    static func ticketWidth(headerWidth: CGFloat) -> CGFloat {
        max(0, headerWidth - outerInsets.leading - outerInsets.trailing)
    }

    /// 표 너비에서 직원 이름을 보일지.
    static func showsStaffName(ticketWidth: CGFloat) -> Bool { ticketWidth >= compactTicketWidth }
}

// MARK: 문맥 메뉴

/// 보관된 주제에서는 제목 바꾸기·보관을 막고 삭제는 별도로 확인한다.
struct BoardingPassMenu {
    static let renameTitle = "제목 바꾸기…"
    static let archiveTitle = "주제 보관"

    /// '제목 바꾸기…'를 누를 수 있는지(보관된 주제는 머리가 따로 막는다).
    var canRename: Bool
    /// '주제 보관'을 누를 수 있는지(보관된 주제는 머리가 따로 막는다).
    var canArchive: Bool
    var onRename: () -> Void
    var onArchive: () -> Void
    let deletionTarget: TopicDeletionTarget?

    init(canRename: Bool = true, canArchive: Bool = true, onRename: @escaping () -> Void, onArchive: @escaping () -> Void,
         deletionTarget: TopicDeletionTarget? = nil) {
        self.canRename = canRename
        self.canArchive = canArchive
        self.onRename = onRename
        self.onArchive = onArchive
        self.deletionTarget = deletionTarget
    }

    /// 메뉴 한 항목.
    struct Item {
        let title: String
        let enabled: Bool
        let action: () -> Void
    }

    /// 제목 변경과 보관 항목. `archived`면 둘 다 눌리지 않는다.
    func items(archived: Bool) -> [Item] {
        [
            Item(title: Self.renameTitle, enabled: canRename && !archived, action: onRename),
            Item(title: Self.archiveTitle, enabled: canArchive && !archived, action: onArchive),
        ]
    }
}

// MARK: 표시 값

/// 탑승권 머리가 그리는 글·선택(순수 값). 뷰와 시험이 같은 값을 본다.
struct BoardingPassContent: Equatable {
    /// `BOARDING PASS · HJ001`.
    let codeLine: String
    let originBadge: String?
    let projectName: String
    let title: String
    let gateCode: String
    /// 아바타에 쓰는 직원 프로필·이름(직원이 없으면 `nil`).
    let staffProfile: String?
    let staffName: String?
    /// 좁은 판이면 `false`(아바타만).
    let showsStaffName: Bool
    let statusCells: [Character]
    let status: TopicStatus
    let accessibilityLabel: String

    init(topic: Topic, project: Project?, gateCode: String, recipient: Member?, status: TopicStatus, originBadge: String?, ticketWidth: CGFloat) {
        codeLine = "BOARDING PASS · \(topic.flightCode)"
        self.originBadge = originBadge
        projectName = project?.name ?? ""
        title = topic.title
        self.gateCode = gateCode
        staffProfile = recipient?.profile
        staffName = recipient?.displayNameOrProfile
        showsStaffName = BoardingPassMetrics.showsStaffName(ticketWidth: ticketWidth)
        statusCells = Array(status.rawValue)
        self.status = status
        accessibilityLabel = Self.accessibilityLabel(flightCode: topic.flightCode, title: topic.title, status: status, originBadge: originBadge)
    }

    /// `탑승권 HJ001, 제목, DEPARTED`, 뱃지가 있으면 뒤에 `, 인스타`·`, 시크릿`(`CustomerOriginText.accessibilityLabel`과 같은 형식).
    static func accessibilityLabel(flightCode: String, title: String, status: TopicStatus, originBadge: String?) -> String {
        let base = "탑승권 \(flightCode), \(title), \(status.rawValue)"
        guard let originBadge else { return base }
        return base + ", " + originBadge
    }
}

// MARK: 머리

/// 채팅 머리 탑승권. 메시지 목록 위에 따로 놓이고(겹쳐 그리지 않음) 세로 크기가 고정이다(바깥 여백 포함 76pt).
/// 안내 부분은 한 접근성 요소(`탑승권 <편명>, <제목>, <상태>`)이고 '대화 복사' 버튼(H9, id `chat.copyConversation`)은 따로 읽힌다.
struct BoardingPassHeader: View {
    static let copyTitle = "대화 복사"
    static let copyIdentifier = "chat.copyConversation"

    let topic: Topic
    let project: Project?
    let gateCode: String
    let recipient: Member?
    let status: TopicStatus
    let originBadge: String?
    let onCopy: () -> Void
    let menu: BoardingPassMenu
    @Local private var pendingDeletion: TopicDeleteConfirmation? = nil
    /// 대화 복사 진행 중이면 버튼을 막고 모래시계를 보인다.
    let isCopying: Bool
    @Environment(\.palette) private var palette

    init(
        topic: Topic, project: Project?, gateCode: String, recipient: Member?, status: TopicStatus,
        originBadge: String?, onCopy: @escaping () -> Void, menu: BoardingPassMenu, isCopying: Bool = false
    ) {
        self.topic = topic
        self.project = project
        self.gateCode = gateCode
        self.recipient = recipient
        self.status = status
        self.originBadge = originBadge
        self.onCopy = onCopy
        self.menu = menu
        self.isCopying = isCopying
    }

    /// 표 너비에서 그릴 값.
    func content(ticketWidth: CGFloat) -> BoardingPassContent {
        BoardingPassContent(
            topic: topic, project: project, gateCode: gateCode, recipient: recipient, status: status,
            originBadge: originBadge, ticketWidth: ticketWidth)
    }

    var body: some View {
        GeometryReader { geometry in
            ticket(content(ticketWidth: geometry.size.width))
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(height: BoardingPassMetrics.ticketHeight)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) { punch.offset(x: -punchInset, y: -BoardingPassMetrics.punchDiameter / 2) }
        .overlay(alignment: .bottomTrailing) { punch.offset(x: -punchInset, y: BoardingPassMetrics.punchDiameter / 2) }
        .padding(BoardingPassMetrics.outerInsets)
        .fixedSize(horizontal: false, vertical: true)
        .contextMenu {
            ForEach(Array(menu.items(archived: topic.archived).enumerated()), id: \.offset) { _, item in
                Button(item.title, action: item.action).disabled(!item.enabled)
            }
            if let target = menu.deletionTarget {
                Divider()
                TopicDeleteMenuItem(target: target, pending: $pendingDeletion)
            }
        }
        .topicDeleteAlert($pendingDeletion)
    }

    /// 펀치 구멍 중심이 절취선(GATE 칸 왼쪽 경계) 위에 오도록 오른쪽에서 들인 거리.
    private var punchInset: CGFloat { BoardingPassMetrics.gateWidth - BoardingPassMetrics.punchDiameter / 2 }

    /// 안내 부분(접근성 한 요소)은 안쪽 여백까지 포함해 표 높이 64 전체를 덮는다. 그래서 그 AX 프레임 위쪽 = 표 위쪽(머리 위쪽 + 12).
    private func ticket(_ content: BoardingPassContent) -> some View {
        HStack(spacing: 0) {
            BoardingPassInfo(content: content)
                .padding(.leading, BoardingPassMetrics.bodyHorizontalPadding)
                .padding(.vertical, BoardingPassMetrics.bodyVerticalPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .accessibilityLabel(content.accessibilityLabel)
            BoardingPassCopyButton(isCopying: isCopying, action: onCopy)
                .padding(.leading, 8)
                .padding(.trailing, BoardingPassMetrics.bodyHorizontalPadding)
                .padding(.bottom, BoardingPassMetrics.bodyVerticalPadding)   // 2줄(높이 24)과 같은 줄에 맞춘다
                .frame(maxHeight: .infinity, alignment: .bottom)
            BoardingPassStub(gateCode: content.gateCode)
        }
        .background(palette.ticket)
        .clipShape(RoundedRectangle(cornerRadius: BoardingPassMetrics.cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: BoardingPassMetrics.cornerRadius)
                .strokeBorder(palette.cardInk.opacity(0.1), lineWidth: 1))
    }

    private var punch: some View { BoardingPassPunch() }
}

// MARK: 부품

/// 표 본문(1줄 편명·출처, 2줄 경로·직원·상태). 복사 버튼은 따로 둔다(접근성에서 한 요소로 묶이지 않게).
struct BoardingPassInfo: View {
    let content: BoardingPassContent
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: BoardingPassMetrics.lineSpacing) {
            HStack(spacing: 8) {
                Text(content.codeLine)
                    .font(.mono(BoardingPassMetrics.codeFontSize, .medium))
                    .tracking(BoardingPassMetrics.codeTracking)
                    .foregroundStyle(palette.cardSubtle)
                    .lineLimit(1)
                if let badge = content.originBadge { OriginBadge(text: badge) }
            }
            HStack(spacing: 10) {
                routeText
                    .font(.system(size: BoardingPassMetrics.routeFontSize, weight: .bold))
                    .foregroundStyle(palette.ticketInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                staff
            }
            .frame(height: BoardingPassMetrics.copyButtonSize)   // 복사 버튼과 같은 높이라 아래 맞춤이면 가운데가 맞는다
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `프로젝트 → 주제`(화살표는 호박색).
    private var routeText: Text {
        Text(content.projectName) + Text(" → ").foregroundColor(palette.accent).fontWeight(.regular) + Text(content.title)
    }

    /// 직원 아바타(18)·이름(12, 좁으면 숨김)·상태 글자판.
    private var staff: some View {
        HStack(spacing: 6) {
            if let profile = content.staffProfile, let name = content.staffName {
                AvatarView(profile: profile, name: name, size: BoardingPassMetrics.avatarSize)
                if content.showsStaffName {
                    Text(name).font(.system(size: BoardingPassMetrics.staffFontSize)).lineLimit(1)
                        .frame(maxWidth: 120, alignment: .leading)
                }
            }
            FlapTiles(
                cells: content.statusCells, ink: TerminalPalette.tileInk(StatusTone(content.status)),
                size: BoardingPassMetrics.flapCellSize, fontSize: BoardingPassMetrics.flapFontSize)
        }
        .foregroundStyle(palette.cardSubtle)
        .fixedSize()
    }
}

/// '대화 복사'(H9) 24×24 테두리 버튼. 복사하는 동안은 눌리지 않는다.
struct BoardingPassCopyButton: View {
    let isCopying: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            Image(systemName: isCopying ? "hourglass" : "doc.on.doc")
                .font(.system(size: 12, weight: .medium))
                .frame(width: BoardingPassMetrics.copyButtonSize, height: BoardingPassMetrics.copyButtonSize)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(palette.cardInk.opacity(0.18), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.hejo)
        .foregroundStyle(palette.cardSubtle)
        .opacity(isCopying ? 0.6 : 1)
        .disabled(isCopying)
        .help(BoardingPassHeader.copyTitle)
        .accessibilityLabel(BoardingPassHeader.copyTitle)
        .accessibilityIdentifier(BoardingPassHeader.copyIdentifier)
    }
}

/// 오른쪽 GATE 칸(호박 바탕, `G1`·`GATE`, 왼쪽 경계 점선 절취선).
struct BoardingPassStub: View {
    let gateCode: String
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 2) {
            Text(gateCode)
                .font(.mono(BoardingPassMetrics.gateCodeFontSize, .bold))
                .foregroundStyle(palette.ticketNumber)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text("GATE")
                .font(.mono(BoardingPassMetrics.gateLabelFontSize, .medium)).tracking(0.9)
                .foregroundStyle(palette.cardSubtle)
        }
        .frame(width: BoardingPassMetrics.gateWidth)
        .frame(maxHeight: .infinity)
        .background(palette.ticketStub)
        .overlay(alignment: .leading) {
            BoardingPassPerforation()
                .stroke(
                    palette.cardInk.opacity(0.15),
                    style: StrokeStyle(lineWidth: BoardingPassMetrics.perforationWidth, dash: BoardingPassMetrics.perforationDash))
                .frame(width: BoardingPassMetrics.perforationWidth)
        }
        .accessibilityHidden(true)
    }
}

/// 세로 절취선(칸 가운데를 위에서 아래로).
struct BoardingPassPerforation: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}

/// 표 위·아래 가장자리에 반쯤 걸친 펀치 구멍(채팅 카드 바탕색).
struct BoardingPassPunch: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Circle().fill(palette.cardBackground)
            .frame(width: BoardingPassMetrics.punchDiameter, height: BoardingPassMetrics.punchDiameter)
            .overlay(Circle().strokeBorder(palette.cardInk.opacity(0.1), lineWidth: 1))
            .accessibilityHidden(true)
    }
}
