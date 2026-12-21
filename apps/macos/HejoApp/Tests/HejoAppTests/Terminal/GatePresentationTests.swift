import HejoCore
import SwiftUI
import Testing
@testable import HejoApp

@Suite struct GatePresentationTests {
    @Test func withoutUnreadEveryStatusShowsItsServerWord() {
        for status in ProjectStatus.allCases {
            let gate = GatePresentation(status: status, hasUnread: false)
            #expect(gate.word == status.rawValue)
            #expect(!gate.isArrived)
            #expect(!gate.showsUnreadDot)
            #expect(!gate.hasUnread)
        }
        #expect(ProjectStatus.allCases.count == 6)
    }

    @Test(arguments: [ProjectStatus.departed, .open])
    func restingStatusBecomesArrivedWithoutADot(_ status: ProjectStatus) {
        let gate = GatePresentation(status: status, hasUnread: true)
        #expect(gate.word == "ARRIVED")
        #expect(gate.isArrived)
        #expect(!gate.showsUnreadDot)
        #expect(gate.hasUnread)
    }

    @Test(arguments: [ProjectStatus.holding, .paging, .boarding, .delayed])
    func urgentStatusKeepsItsWordAndAddsADot(_ status: ProjectStatus) {
        let gate = GatePresentation(status: status, hasUnread: true)
        #expect(gate.word == status.rawValue)
        #expect(!gate.isArrived)
        #expect(gate.showsUnreadDot)
        #expect(gate.hasUnread)
    }

    @Test func arrivedAndDotUseTheBoardBlueWhileOtherInksStay() {
        let blue = Color(hex: 0x75BAFF, opacity: 1)
        #expect(GatePresentation(status: .departed, hasUnread: true).ink == blue)
        #expect(GatePresentation(status: .open, hasUnread: true).ink == blue)
        #expect(GatePresentation.unreadInk == blue)
        #expect(GatePresentation(status: .boarding, hasUnread: false).ink == Color(hex: 0x5FE0A0, opacity: 1))
        // 점이 붙는 상태의 글자판 색은 서버 상태 색 그대로다.
        #expect(GatePresentation(status: .boarding, hasUnread: true).ink == Color(hex: 0x5FE0A0, opacity: 1))
        #expect(GatePresentation(status: .departed, hasUnread: false).ink == Color(hex: 0x5D6470, opacity: 1))
    }
}
