import Foundation
import IMsgCore

/// 문자 DB(chat.db) 열기. 읽기 전용이다.
/// 권한을 보려고 파일을 직접 열었다 닫지 않는다. 같은 프로세스의 SQLite 잠금이 풀린다. 파일 정보만 읽는다.
enum Database {
    /// `status`의 `database` 값.
    static func state(path: String) throws -> String {
        do {
            _ = try open(path: path)
            return "ok"
        } catch let error as HelperError where error.code == .noPermission {
            return "no_permission"
        } catch where generation(path: path) == nil && errno == ENOENT {
            return "missing"
        }
    }

    /// 파일이 없으면 `failed`다. 권한 문제와 섞이지 않게 하고, 까닭은 `status`가 `missing`으로 알려 준다.
    static func open(path: String) throws -> (store: MessageStore, generation: String) {
        for _ in 0..<2 {
            guard let before = generation(path: path) else {
                throw HelperError(code: errno == ENOENT ? .failed : .noPermission)
            }
            let store: MessageStore
            do {
                store = try MessageStore(path: path)
            } catch IMsgError.permissionDenied {
                throw HelperError(code: .noPermission)
            }
            // 여는 사이에 파일이 바뀌었으면 식별값과 내용이 어긋나므로 한 번 더 연다.
            if generation(path: path) == before { return (store, before) }
        }
        throw HelperError(code: .failed)
    }

    /// 파일의 식별값: 장치, inode, 만든 시각. 읽지 못하면 `nil`이고 까닭은 `errno`에 있다.
    static func generation(path: String) -> String? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return "\(info.st_dev)-\(info.st_ino)-\(info.st_birthtimespec.tv_sec).\(info.st_birthtimespec.tv_nsec)"
    }
}
