import Foundation

/// 시험 전용 UserDefaults 묶음 이름과 정리.
///
/// 예전에는 `hejo.test.<UUID>` 같은 이름을 썼는데, 한 번이라도 값을 쓴 묶음은
/// `removePersistentDomain` 뒤에도 cfprefsd가 빈 plist를 `~/Library/Preferences`에 남겼다(지워도 다시 쓴다).
/// 그래서 이름을 임시 폴더 안의 절대 경로로 만든다. CFPreferences는 '/'로 시작하는 이름을 그 경로의 plist로 다루므로
/// 파일이 사용자 환경설정 폴더가 아니라 임시 폴더에 생기고, 정리 때 폴더째 지운다.
/// 정리를 빠뜨려도 남는 곳은 임시 폴더뿐이다.
enum TestDefaults {
    /// 모든 시험 묶음이 들어가는 상위 임시 폴더. 다른 시험이 동시에 쓰므로 이 폴더 자체는 지우지 않는다.
    private static let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("hejo-test-defaults", isDirectory: true)

    /// 정리를 부르지 않는 시험(예: 끝까지 살아 있는 하네스)이 남긴 폴더를 실행마다 한 번 쓸어 낸다.
    /// 다른 시험 실행이 지금 쓰는 폴더를 건드리지 않도록 한 시간 넘은 것만 지운다.
    private static let sweep: Void = {
        let manager = FileManager.default
        let limit = Date().addingTimeInterval(-3600)
        let entries = (try? manager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < limit { try? manager.removeItem(at: entry) }
        }
    }()

    /// 새 묶음 이름(절대 경로). `label`은 알아보기 위한 꼬리표다.
    static func name(_ label: String) -> String {
        _ = sweep
        let folder = root.appendingPathComponent(label + "-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("defaults").path
    }

    /// 새 묶음과 그 정리 함수.
    static func make(_ label: String) -> (defaults: UserDefaults, name: String, cleanup: () -> Void) {
        let name = name(label)
        let defaults = UserDefaults(suiteName: name)!
        return (defaults, name, { remove(name) })
    }

    /// 묶음 내용을 지우고(`removePersistentDomain`) 그 임시 폴더도 지운다.
    static func remove(_ name: String) {
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        let folder = URL(fileURLWithPath: name).deletingLastPathComponent()
        guard folder.path.hasPrefix(root.path) else { return }
        try? FileManager.default.removeItem(at: folder)
    }
}
