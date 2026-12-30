import Foundation
import ScreenPreview

@main
enum Command {
    static func pipe(_ descriptor: Int32) -> Bool {
        var attributes = stat()
        return fstat(descriptor, &attributes) == 0 && attributes.st_mode & S_IFMT == S_IFIFO
    }

    static func main() async {
        // 터미널이나 파일로 그림을 직접 내보내지 않는다.
        var limit = rlimit(rlim_cur: 0, rlim_max: 0)
        guard setrlimit(RLIMIT_CORE, &limit) == 0, pipe(STDIN_FILENO), pipe(STDOUT_FILENO),
              let request = try? FileHandle.standardInput.read(upToCount: 1025), request.count <= 1024,
              let response = await capturePreview(request) else { return }
        try? FileHandle.standardOutput.write(contentsOf: response)
    }
}
