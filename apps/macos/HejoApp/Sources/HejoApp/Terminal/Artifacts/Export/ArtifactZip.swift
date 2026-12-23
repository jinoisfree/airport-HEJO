import Foundation

/// 압축하지 않고 담기만 하는 ZIP 작성기. 큰 파일을 모두 메모리에 모으지 않도록 만드는 대로 `write`에 넘긴다.
struct ArtifactZip {
    private let write: (Data) throws -> Void
    private let time: UInt16
    private let date: UInt16
    private var directory = Data()
    private var offset = 0
    private var count = 0

    init(date now: Date = Date(), write: @escaping (Data) throws -> Void) {
        self.write = write
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        // ZIP의 시각은 1980년부터 2초 단위다.
        time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        date = UInt16(min(max((parts.year ?? 1980) - 1980, 0), 127) << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
    }

    mutating func add(_ name: String, _ data: Data) throws {
        // 맥 밖에서도 한글이 풀어 쓰이지 않게 합친 글자로 적는다.
        let path = Data(name.precomposedStringWithCanonicalMapping.utf8)
        // 4GB나 65,535개부터는 다른 형식(ZIP64)이 필요하다.
        guard count < 0xFFFE, offset + data.count + directory.count + 2 * path.count + 98 < 0xFFFF_FFFF else {
            throw ArtifactExportError.tooLarge
        }
        var common = Data()
        common.append(little: UInt16(20))
        common.append(little: UInt16(0x0800)) // 이름이 UTF-8
        common.append(little: UInt16(0)) // 압축하지 않음
        common.append(little: time)
        common.append(little: date)
        common.append(little: Self.crc32(data))
        common.append(little: UInt32(data.count))
        common.append(little: UInt32(data.count))
        common.append(little: UInt16(path.count))
        common.append(little: UInt16(0))

        var header = Data()
        header.append(little: UInt32(0x0403_4B50))
        header.append(common)
        header.append(path)
        try write(header)
        try write(data)

        directory.append(little: UInt32(0x0201_4B50))
        directory.append(little: UInt16(0x0314)) // 유닉스 권한을 적는다
        directory.append(common)
        directory.append(Data(count: 6)) // 설명 길이, 디스크 번호, 내부 속성
        directory.append(little: UInt32(0o100644) << 16)
        directory.append(little: UInt32(offset))
        directory.append(path)
        offset += header.count + data.count
        count += 1
    }

    func finish() throws {
        var end = directory
        end.append(little: UInt32(0x0605_4B50))
        end.append(Data(count: 4))
        end.append(little: UInt16(count))
        end.append(little: UInt16(count))
        end.append(little: UInt32(directory.count))
        end.append(little: UInt32(offset))
        end.append(little: UInt16(0))
        try write(end)
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        table.withUnsafeBufferPointer { table in
            data.withUnsafeBytes { bytes in
                for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
            }
        }
        return ~crc
    }

    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }
}

private extension Data {
    mutating func append(little value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
