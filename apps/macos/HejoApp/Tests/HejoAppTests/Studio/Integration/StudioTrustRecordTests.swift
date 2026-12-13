import Darwin
import Foundation
import Testing
@testable import HejoApp

struct StudioTrustRecordTests {
    private let base = URL(fileURLWithPath: "/fixture", isDirectory: true)

    private var fixture: Data {
        var bytes = Data("HEJOTR01".utf8)
        bytes.append(contentsOf: [0, 0, 0, 1, 0, 0, 0, 0])
        for (byte, size) in [(1, 32), (2, 32), (0xab, 20), (4, 32), (0x0e, 20), (0xff, 20)] {
            bytes.append(Data(repeating: UInt8(byte), count: size))
        }
        return bytes
    }

    @Test func layoutAndLifetime() throws {
        let expiry: UInt64 = 1 << 32
        let record = try StudioTrustRecord(bytes: fixture, base: base, now: expiry - 300)
        #expect(!StudioRuntimeTrust.acceptsSelf(record))
        #expect(record.directory.path == "/fixture/session")
        #expect(record.expires == expiry)
        #expect(record.serverID == Data(repeating: 1, count: 32).base64EncodedString())
        #expect(record.appToken == Data(repeating: 2, count: 32))
        #expect(record.appHash == String(repeating: "ab", count: 20))
        #expect(record.pythonToken == Data(repeating: 4, count: 32))
        #expect(record.pythonHash == String(repeating: "0e", count: 20))
        #expect(record.leafHash == String(repeating: "ff", count: 20))
        #expect(try StudioTrustRecord(bytes: fixture, base: base, now: expiry - 1) == record)
        for now in [expiry - 301, expiry, expiry + 1, UInt64.max] {
            #expect(throws: (any Error).self) {
                try StudioTrustRecord(bytes: fixture, base: base, now: now)
            }
        }
    }

    @Test func rejectsDamagedRecords() {
        var invalid = [fixture.dropLast(), fixture + Data([0])]
        for range in [0..<8, 8..<16, 16..<48, 48..<80, 80..<100, 100..<132, 132..<152, 152..<172] {
            var bytes = fixture
            bytes.resetBytes(in: range)
            invalid.append(bytes)
        }
        for bytes in invalid {
            #expect(throws: (any Error).self) {
                try StudioTrustRecord(bytes: bytes, base: base, now: 0xffff_ffff)
            }
        }
    }

    @Test func requiresProtectedAncestors() {
        var info = stat()
        info.st_mode = S_IFDIR | 0o755
        #expect(StudioTrustRecord.trustedDirectory(info))
        for mode in [S_IFLNK | 0o755, S_IFDIR | 0o775, S_IFDIR | 0o757] {
            info.st_mode = mode
            #expect(!StudioTrustRecord.trustedDirectory(info))
        }
        info.st_mode = S_IFDIR | 0o755
        info.st_uid = 1
        #expect(!StudioTrustRecord.trustedDirectory(info))
    }

    @Test func requiresSingleRootOwnedReadOnlyFile() {
        var info = stat()
        info.st_gid = getegid()
        info.st_nlink = 1
        info.st_mode = S_IFREG | 0o440
        info.st_size = 172
        #expect(StudioTrustRecord.trustedFile(info))
        let faults: [(inout stat) -> Void] = [
            { $0.st_uid = 1 }, { $0.st_gid ^= 1 }, { $0.st_nlink = 2 },
            { $0.st_mode = S_IFLNK | 0o440 }, { $0.st_mode = S_IFIFO | 0o440 },
            { $0.st_mode |= 0o200 }, { $0.st_mode |= 0o004 }, { $0.st_mode |= 0o4000 },
            { $0.st_size = 171 }, { $0.st_size = 173 },
        ]
        for fault in faults {
            var invalid = info
            fault(&invalid)
            #expect(!StudioTrustRecord.trustedFile(invalid))
        }
    }
}
