import CryptoKit
import Foundation

/// 확정 범위 파일 한 개의 내용. 앱 → 헬퍼(seed)와 헬퍼 → 앱(반출) 모두 같은 모양이다.
/// sha256은 content의 UTF-8 바이트 SHA256(소문자 16진수)이고, 없는 파일은 빈 content다.
package struct StudioSeedFile: Codable, Sendable, Equatable {
    package let path, sha256, content: String

    package init(path: String, sha256: String, content: String) {
        self.path = path
        self.sha256 = sha256
        self.content = content
    }

    package static func digest(_ content: String) -> String {
        SHA256.hash(data: Data(content.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 경로 형식, 내용 상한, 해시 일치.
    package var isConsistent: Bool {
        StudioWorkScope.isPath(path) && content.utf8.count <= StudioWorkScope.contentLimit &&
            sha256 == Self.digest(content)
    }
}

/// 작업 하나의 배정. 게스트 실행기(`scripts/studio/isolation/guest/executor.py`)의 규칙을 그대로 따른다.
/// 배정은 `work` 하나이고 단계는 `implement`(쓰기·시험 실행 허용)다. 하위 에이전트도 같은 배정을 쓴다.
package enum StudioWorkScope {
    package static let assignment = "work"
    package static let step = "implement"
    /// 실행기 MAX_FILES_PER_ASSIGNMENT.
    package static let maxFiles = 64
    /// 실행기 MAX_CONTENT(파일 한 개, UTF-8 바이트).
    package static let contentLimit = 512 * 1024
    /// 실행기 MAX_RESPONSE_FILES(반출 내용 합계).
    package static let exportLimit = 1536 * 1024
    /// seed 내용 합계. 앱 통로 프레임 한 개에 들어가야 한다.
    package static let seedLimit = 8 << 20
    /// 실행기 MAX_DEPTH.
    static let maxDepth = 8

    /// 실행기 normalise와 같다: 240바이트 이하, `/`로 나눈 8단 이하, 각 단은 `[A-Za-z0-9_-][A-Za-z0-9_.-]{0,127}`.
    /// 고쳐 쓰지 않고 정규형이 아니면 거절한다.
    package static func isPath(_ path: String) -> Bool {
        guard (1...240).contains(path.utf8.count) else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= maxDepth else { return false }
        return parts.allSatisfy { part in
            let bytes = Array(part.utf8)
            guard (1...128).contains(bytes.count), bytes[0] != 46 else { return false }
            return bytes.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
            }
        }
    }

    /// 실행기 TEST_NAME: 시험 실행은 배정된 `test*.py` 하나만.
    package static func isTestPath(_ path: String) -> Bool {
        guard isPath(path), let name = path.split(separator: "/").last, name.hasPrefix("test"), name.hasSuffix(".py")
        else { return false }
        let middle = name.dropFirst(4).dropLast(3).utf8
        return middle.count <= 60 && middle.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
        }
    }

    /// 실행기 check_assignments와 같다: 1–64개, 대소문자 무시 중복과 파일·디렉터리 겹침(`a`와 `a/b`) 거절.
    package static func validFiles(_ files: [String]) -> Bool {
        guard (1...maxFiles).contains(files.count), files.allSatisfy(isPath) else { return false }
        // 경로는 ASCII만이므로 lowercased가 실행기의 casefold와 같다.
        let keys = files.map { $0.lowercased() }
        guard Set(keys).count == keys.count else { return false }
        for key in keys where keys.contains(where: { $0.hasPrefix(key + "/") }) { return false }
        return true
    }

    /// 범위의 각 경로마다 정확히 한 개의 seed. 해시·상한·합계를 확인한다.
    package static func validSeed(_ seed: [StudioSeedFile], files: [String]) -> Bool {
        guard validFiles(files), seed.count == files.count, Set(seed.map(\.path)) == Set(files),
              seed.allSatisfy(\.isConsistent) else { return false }
        return seed.reduce(0) { $0 + $1.content.utf8.count } <= seedLimit
    }

    /// 반출 결과 형식(범위 안인지는 받는 쪽이 따로 확인한다).
    package static func validExport(_ files: [StudioSeedFile]) -> Bool {
        guard (1...maxFiles).contains(files.count), Set(files.map(\.path)).count == files.count,
              files.allSatisfy(\.isConsistent) else { return false }
        return files.reduce(0) { $0 + $1.content.utf8.count } <= exportLimit
    }
}
