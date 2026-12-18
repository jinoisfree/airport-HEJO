import CommonCrypto
import CryptoKit
import Foundation

enum RecallCloudError: Error {
    case password, storage, invalid, pending, capacity, keychain, unapproved
}

/// v1 = magic | PBKDF2 salt | AES-GCM combined (nonce, ciphertext, tag).
/// 키체인에는 이 기기용 파생 키만 저장한다. 복구에는 파일과 별도 보관한 암호가 필요하다.
struct RecallArchive: Codable, Sendable {
    private static let magic = Data("HEJO-RECALL-1".utf8)
    private static let headerSize = magic.count + 16
    static let overhead = headerSize + 12 + 16
    private let salt: Data
    private let key: Data

    init(password: String, salt: Data = withUnsafeBytes(of: UUID().uuid) { Data($0) }) throws {
        guard password.count >= 12, salt.count == 16 else { throw RecallCloudError.password }
        let bytes = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let result = bytes.withUnsafeBytes { buffer in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                  buffer.baseAddress?.assumingMemoryBound(to: CChar.self), bytes.count,
                                  Array(salt), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                  600_000, &derived, 32)
        }
        guard result == kCCSuccess else { throw RecallCloudError.password }
        self.salt = salt
        key = Data(derived)
    }

    func seal(_ payload: Data) throws -> Data {
        let header = Self.magic + salt
        let box = try AES.GCM.seal(payload, using: SymmetricKey(data: key), authenticating: header)
        guard let combined = box.combined else { throw RecallCloudError.invalid }
        return header + combined
    }

    func open(_ data: Data) throws -> Data {
        let header = Self.magic + salt
        guard data.count > Self.overhead, data.starts(with: header) else { throw RecallCloudError.invalid }
        let box = try AES.GCM.SealedBox(combined: data.dropFirst(header.count))
        let payload = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: header)
        // 복구 시 읽지 못할 사본은 업로드와 보존 기간 계산에서도 제외한다.
        // 앞 32바이트의 서명 및 현재 권한 판정은 서버가 맡는다.
        guard payload.count > 32,
              let rows = try JSONSerialization.jsonObject(with: payload.dropFirst(32)) as? [[String]],
              !rows.isEmpty, rows.allSatisfy({ !$0.isEmpty }) else { throw RecallCloudError.invalid }
        return payload
    }

    static func recover(_ data: Data, password: String) throws -> Data {
        guard data.count > overhead, data.starts(with: magic) else { throw RecallCloudError.invalid }
        let salt = data.subdata(in: magic.count..<headerSize)
        return try RecallArchive(password: password, salt: salt).open(data)
    }
}

/// 자동본만 개별 UUID로 기록한다. 폴더를 열거해 이름으로 삭제하지 않는다.
struct RecallCloudCycle: Codable, Sendable {
    enum Period: String, Codable, CaseIterable {
        case week, month

        func due(_ now: Date, calendar: Calendar) -> Date? {
            let day = calendar.component(self == .week ? .weekday : .day, from: now)
            let hour = self == .week ? 3 : 4
            guard let first = calendar.date(byAdding: .day, value: 1 - day, to: calendar.startOfDay(for: now)),
                  let start = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: first)
            else { return nil }
            if start <= now { return start }
            return calendar.date(byAdding: self == .week ? .weekOfYear : .month, value: -1, to: start)
        }
    }

    struct Entry: Codable, Sendable {
        let id: UUID
        let period: Period
        let date: Date
        let digest: Data
        var name: String { id.uuidString + ".hejo" }
    }

    var completed: [Entry] = []
    var pending: Entry?
    var enabledAt: Date

    mutating func run(now: Date, calendar: Calendar, archive: RecallArchive,
                      drive: any RecallDrive, source: () throws -> Data,
                      save: (Self) throws -> Void) async throws {
        if let item = pending {
            try await verify(item, calendar: calendar, archive: archive, drive: drive, save: save)
        }
        for period in Period.allCases {
            guard let date = period.due(now, calendar: calendar) else { throw RecallCloudError.invalid }
            if date < enabledAt { continue }
            if let latest = completed.first(where: { $0.period == period }), latest.date >= date {
                // 검증 결과 저장 뒤 정리가 중단됐다면 최신 원격본부터 다시 확인한다.
                if try !expired(after: latest, calendar: calendar).isEmpty {
                    try await verify(latest, calendar: calendar, archive: archive, drive: drive, save: save)
                }
                continue
            }
            let bytes = try source()
            let encrypted = try archive.seal(bytes)
            guard try archive.open(encrypted) == bytes else { throw RecallCloudError.invalid }
            let entry = Entry(id: UUID(), period: period, date: date, digest: Data(SHA256.hash(data: encrypted)))
            try Task.checkCancellation()
            guard try source() == bytes else { throw RecallCloudError.unapproved }
            try drive.upload(entry, encrypted)
            pending = entry
            try save(self)
            try await verify(entry, calendar: calendar, archive: archive, drive: drive, save: save)
        }
    }

    private mutating func verify(_ entry: Entry, calendar: Calendar, archive: RecallArchive, drive: any RecallDrive,
                                 save: (Self) throws -> Void) async throws {
        let remote = try await drive.downloadUploaded(entry)
        guard Data(SHA256.hash(data: remote)) == entry.digest else { throw RecallCloudError.invalid }
        _ = try archive.open(remote)
        try Task.checkCancellation()
        if pending?.id == entry.id {
            var verified = self
            verified.completed.insert(entry, at: 0)
            verified.pending = nil
            try save(verified)
            self = verified
        }
        for old in try expired(after: entry, calendar: calendar) {
            try Task.checkCancellation()
            try drive.remove(old)
            completed.removeAll { $0.id == old.id }
            try save(self)
        }
    }

    private func expired(after entry: Entry, calendar: Calendar) throws -> [Entry] {
        let same = completed.filter { $0.period == entry.period }
        switch entry.period {
        case .week:
            return Array(same.dropFirst(2))
        case .month:
            guard let cutoff = calendar.date(byAdding: .month, value: -12, to: entry.date)
            else { throw RecallCloudError.invalid }
            return same.filter { $0.date <= cutoff }
        }
    }
}

protocol RecallDrive: Sendable {
    func upload(_ entry: RecallCloudCycle.Entry, _ data: Data) throws
    func downloadUploaded(_ entry: RecallCloudCycle.Entry) async throws -> Data
    func remove(_ entry: RecallCloudCycle.Entry) throws
}
