import Foundation
import os

/// 논리 대상 키(tool, skill, public)를 실제 저장소 이름으로 바꾸는 유일한 조회 경계.
/// 앱 소스에는 실제 저장소 이름을 두지 않는다. 이름이 없으면(nil) 그 동작을 차단한다.
protocol StudioTargetDirectory: Sendable {
    func repositoryName(for key: String) -> String?
}

/// 논리 대상과 화면 표시 이름. 화면에는 표시 이름만 쓴다.
enum StudioTargets {
    static let keys = ["tool", "skill", "public"]
    /// 로컬 게시 검증이 다루는 비공개 패키지 대상. 정렬 순서로 둔다.
    static let packageKeys = ["skill", "tool"]

    static func label(for key: String) -> String? {
        switch key {
        case "tool": "도구 저장소"
        case "skill": "스킬 저장소"
        case "public": "공개 저장소"
        default: nil
        }
    }

    static func visibility(for key: String) -> String? {
        switch key {
        case "tool", "skill": "private"
        case "public": "public"
        default: nil
        }
    }

    static func isRepositoryName(_ value: String) -> Bool {
        value.wholeMatch(of: /[A-Za-z0-9._-]{1,100}/) != nil && value != "." && value != ".."
    }

    private static let configured = OSAllocatedUnfairLock<any StudioTargetDirectory>(
        initialState: StudioPolicyTargetDirectory(file: nil))

    /// 통합 담당이 앱 시작 시 소유자 관리 정책 파일 위치로 한 번 설정한다. 설정 전에는 모든 대상이 차단된다.
    static func configure(_ directory: any StudioTargetDirectory) {
        configured.withLock { $0 = directory }
    }

    static var directory: any StudioTargetDirectory { configured.withLock { $0 } }
}

/// 소유자 관리 정책 파일(`Targets/targets.json`, 플러그인 evidence.load_targets와 같은 모양)을 매번 다시 읽는다.
/// 형식: {"tool": {"repository": …, "visibility": "private", "checkout": …}, "skill": {…}, "public": {…, "visibility": "public"}}.
/// 파일과 그 폴더가 신뢰 소유자 소유이고 그룹·기타 쓰기 불가일 때만 읽는다. 어긋나면 전체를 무시한다(nil → 차단).
struct StudioPolicyTargetDirectory: StudioTargetDirectory {
    let file: URL?
    /// 기본은 관리자(루트) 배포 파일만 신뢰한다. 시험은 현재 사용자 uid를 넣는다.
    var trustedOwners: Set<UInt32> = [0]

    func repositoryName(for key: String) -> String? {
        guard StudioTargets.label(for: key) != nil else { return nil }
        return policy()?[key]
    }

    func policy() -> [String: String]? {
        guard let file, file.isFileURL else { return nil }
        let path = file.path, parent = file.deletingLastPathComponent().path
        func owned(_ path: String, directory: Bool) -> Bool {
            var info = stat()
            guard lstat(path, &info) == 0, trustedOwners.contains(info.st_uid),
                  info.st_mode & 0o022 == 0 else { return false }
            let type = info.st_mode & S_IFMT
            return directory ? type == S_IFDIR : (type == S_IFREG && info.st_size <= 65_536)
        }
        guard owned(parent, directory: true), owned(path, directory: false),
              let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              !object.isEmpty, Set(object.keys).isSubset(of: StudioTargets.keys) else { return nil }
        var names = [String: String]()
        for (key, entry) in object {
            guard let entry = entry as? [String: Any],
                  Set(["repository", "visibility", "checkout"]).isSubset(of: entry.keys),
                  Set(entry.keys).isSubset(of: ["repository", "visibility", "branch", "paths", "checkout"]),
                  let name = entry["repository"] as? String, StudioTargets.isRepositoryName(name),
                  entry["visibility"] as? String == StudioTargets.visibility(for: key) else { return nil }
            names[key] = name
        }
        // 한 저장소를 두 대상에 쓰면 비공개 기록이 공개 게시에 재사용될 수 있다.
        guard Set(names.values).count == names.count else { return nil }
        return names
    }
}
