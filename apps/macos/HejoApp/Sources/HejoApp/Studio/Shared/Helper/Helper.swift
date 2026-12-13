import Foundation
import StudioIsolation

@main
struct Helper {
    static func main() async {
        do {
            let limit = 1024 * 1024
            var data = Data()
            while let chunk = try FileHandle.standardInput.read(upToCount: 65536), !chunk.isEmpty {
                guard data.count + chunk.count <= limit else { exit(2) }
                data.append(chunk)
            }
            let response = try await StudioVM.run(data)
            guard response.count <= limit else { exit(2) }
            try FileHandle.standardOutput.write(contentsOf: response)
        } catch {
            exit(1)
        }
    }
}
