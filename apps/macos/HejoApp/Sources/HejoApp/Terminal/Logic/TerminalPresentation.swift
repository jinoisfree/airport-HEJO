import Foundation
import Observation
import SwiftUI

enum TerminalMode: String, Sendable { case full, light }

private struct LightTerminalKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isLightTerminal: Bool {
        get { self[LightTerminalKey.self] }
        set { self[LightTerminalKey.self] = newValue }
    }
}

/// 패널 한 개의 표시 상태. 창 설정을 저장하는 곳은 PetSettings뿐이다.
@MainActor @Observable
final class TerminalPresentation {
    var mode: TerminalMode = .full
    var pinned = false
    /// 일반 창은 nil. 전체 화면에서 신호등 위에 남길 공간(pt).
    var fullScreenTopInset: CGFloat?
    private(set) var switching = false
    var pendingFocusTopicID: String?
    @ObservationIgnored var onSwitch: ((TerminalMode) -> Bool)?
    @ObservationIgnored var onRollback: (() -> Void)?
    @ObservationIgnored var onPin: ((Bool) -> Void)?
    @ObservationIgnored var onWillShow: (() -> Void)?
    @ObservationIgnored var onHide: (() -> Void)?
    /// 사용자가 지금 창을 보고 있는가(맨 앞). 읽을 때마다 새로 계산한다. 창 컨트롤러가 잇는다.
    @ObservationIgnored var windowSeen: () -> Bool = { true }
    @ObservationIgnored var onModeChanged: (() -> Void)?
    @ObservationIgnored var settings: PetSettings?
    @ObservationIgnored private(set) var generation = UUID()
    @ObservationIgnored var returnSelection: GeneralSelection?
    @ObservationIgnored var lastHeadTopic: String?
    @ObservationIgnored var headLoad: Task<Void, Never>?
    var loading = false
    var failure: String?
    var validated = false
    var unassigned = false

    func invalidateLoad() {
        generation = UUID()
        headLoad?.cancel()
        headLoad = nil
        loading = false
        validated = false
        unassigned = false
        pendingFocusTopicID = nil
        failure = nil
    }

    func cancelSwitch() {
        if switching { generation = UUID() }
    }

    func resetSession() {
        invalidateLoad()
        lastHeadTopic = nil
        returnSelection = nil
    }

    /// 화면 배치가 실패하면 이전 모드를 복구하고 사용자 선호는 건드리지 않는다.
    func apply(_ target: TerminalMode, remember: Bool) -> Bool {
        guard !switching, let onSwitch else { return false }
        guard mode != target else { return true }
        let previous = mode
        let token = generation
        switching = true
        defer { switching = false; onRollback = nil }
        mode = target
        guard onSwitch(target), token == generation else {
            mode = previous
            onRollback?()
            return false
        }
        invalidateLoad()
        if remember { settings?.lastTerminalMode = target }
        return true
    }
}
