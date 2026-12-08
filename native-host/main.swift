import Foundation
import GuardCore

let input = FileHandle.standardInput
let output = FileHandle.standardOutput

do {
    let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
    let originFile = executable.deletingLastPathComponent().appendingPathComponent("allowed-origin")
    guard CommandLine.arguments.count >= 2,
          let origin = try? String(contentsOf: originFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
          origin.range(of: #"^chrome-extension://[a-p]{32}/$"#, options: .regularExpression) != nil,
          CommandLine.arguments[1] == origin || CommandLine.arguments[1] + "/" == origin else { throw NativeError.invalidOrigin }
    let repository: JSONAttendanceRepository
    #if DEBUG
    if let path = ProcessInfo.processInfo.environment["CLOCKOUT_TEST_SUPPORT"] {
        repository = JSONAttendanceRepository(directory: URL(fileURLWithPath: path, isDirectory: true))
    } else {
        repository = try JSONAttendanceRepository.local()
    }
    #else
    repository = try JSONAttendanceRepository.local()
    #endif
    while let frame = try NativeFrame.read(from: input) {
        let reply = NativeBridge.reply(to: frame, repository: repository, now: Date())
        try NativeFrame.write(reply, to: output)
    }
} catch {
    try? NativeFrame.write(NativeReply(error: error as? NativeError ?? .storageFailure), to: output)
}
