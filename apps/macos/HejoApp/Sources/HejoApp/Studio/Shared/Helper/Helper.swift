import Darwin
import Foundation
import StudioIPC
import StudioIsolation

@main
struct Helper {
    static func main() async {
        // stdout 수신자가 먼저 닫아도 복구 요청을 받을 수 있어야 한다.
        signal(SIGPIPE, SIG_IGN)
        do {
            try await StudioRecoveryChannel.serve(
                input: .standardInput, output: .standardOutput, run: StudioVM.run
            )
        } catch {
            exit(1)
        }
    }
}
