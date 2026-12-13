import CryptoKit
import Foundation

package enum StudioRecoveryChannel {
    private static let limit = 1 << 20
    private struct Identity: Decodable { let id: UUID }
    private enum Failure: Error { case truncated, invalidLength, mismatchedResponse, invalidControl }

    package static func serve(
        input: FileHandle, output: FileHandle,
        run: @MainActor (Data) async throws -> Data
    ) async throws {
        defer { try? input.close() }
        let frame: Data
        let id: UUID
        let digest: Data
        do {
            defer { try? output.close() }
            let header = try readExactly(4, from: input)
            let length = header.reduce(0) { ($0 << 8) | Int($1) }
            guard (1...limit).contains(length) else { throw Failure.invalidLength }
            let request = try readExactly(length, from: input)
            id = try JSONDecoder().decode(Identity.self, from: request).id
            digest = Data(SHA256.hash(data: request))

            let response = try await run(request)
            guard (1...limit).contains(response.count) else { throw Failure.invalidLength }
            guard try JSONDecoder().decode(Identity.self, from: response).id == id else {
                throw Failure.mismatchedResponse
            }
            var bytes = digest
            bytes.append(contentsOf: SHA256.hash(data: response))
            withUnsafeBytes(of: UInt32(response.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(response)
            frame = bytes
            // 전송이 도중에 끊겨도 앱이 EOF를 확인한 뒤 같은 프레임을 요청할 수 있다.
            try? output.write(contentsOf: frame)
        }

        switch try readExactly(1, from: input).first {
        case 0: return
        case 1:
            let expected = withUnsafeBytes(of: id.uuid) { Data($0) } + digest
            guard try readExactly(expected.count, from: input) == expected else {
                throw Failure.invalidControl
            }
            try input.write(contentsOf: frame)
        default: throw Failure.invalidControl
        }
    }

    private static func readExactly(_ count: Int, from handle: FileHandle) throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            guard let chunk = try handle.read(upToCount: count - bytes.count), !chunk.isEmpty else {
                throw Failure.truncated
            }
            bytes.append(chunk)
        }
        return bytes
    }
}
